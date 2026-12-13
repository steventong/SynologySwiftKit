import Foundation
import SwiftHttpClient

// MARK: - ApiRequestExecutor

/// API 请求执行器
/// API request executor
///
/// 负责执行实际的 HTTP 请求，并按顺序执行所有注册的拦截器。
/// Responsible for executing actual HTTP requests and running all registered interceptors in order.
///
/// 拦截器执行顺序 / Interceptor execution order:
/// - 请求阶段（adapt）：正向执行（注册顺序）/ Request phase (adapt): forward order (registration order)
/// - 响应阶段（process）：逆向执行（注册逆序）/ Response phase (process): reverse order
final class ApiRequestExecutor {
    private let httpClientFactory: SynologyHTTPClientFactory
    /// 拦截器快照提供者（通过闭包延迟获取，避免强引用）
    /// Interceptor snapshot provider (lazily fetched via closure to avoid strong reference)
    private let interceptorsProvider: () -> [RequestInterceptor]
    private let sessionSummaryProvider: () -> String
    private let connectionSummaryProvider: () -> String
    private let responseDecoder: ApiResponseDecoder
    private let errorMapper: SynologyErrorMapper

    /// 初始化执行器
    /// Initialize executor
    /// - Parameters:
    ///   - httpClientFactory: HTTP 客户端工厂 / HTTP client factory
    ///   - interceptorsProvider: 拦截器列表提供者（快照，避免并发竞争）/ Interceptor list provider (snapshot)
    ///   - responseDecoder: 响应解码器 / Response decoder
    ///   - errorMapper: URL 错误映射器 / URL error mapper
    init(
        httpClientFactory: @escaping SynologyHTTPClientFactory,
        interceptorsProvider: @escaping () -> [RequestInterceptor],
        sessionSummaryProvider: @escaping () -> String,
        connectionSummaryProvider: @escaping () -> String,
        responseDecoder: ApiResponseDecoder = ApiResponseDecoder(),
        errorMapper: SynologyErrorMapper = SynologyErrorMapper()
    ) {
        self.httpClientFactory = httpClientFactory
        self.interceptorsProvider = interceptorsProvider
        self.sessionSummaryProvider = sessionSummaryProvider
        self.connectionSummaryProvider = connectionSummaryProvider
        self.responseDecoder = responseDecoder
        self.errorMapper = errorMapper
    }

    /// 执行 HTTP 请求（含拦截器链处理）
    /// Execute HTTP request (with interceptor chain processing)
    ///
    /// 执行流程：
    /// Execution flow:
    /// 1. 执行所有请求拦截器（adapt）
    /// 2. 发送 HTTP 请求
    /// 3. 执行所有响应拦截器（process）
    /// 4. 解码响应
    ///
    /// - Parameters:
    ///   - type: 期望的解码类型 / Expected decode type
    ///   - request: 已构建的 URLRequest / Built URLRequest
    ///   - endpoint: 原始端点（传递给拦截器）/ Original endpoint (passed to interceptors)
    ///   - timeout: 超时时间（秒）/ Timeout in seconds
    ///   - serverTrustPolicy: HTTPS 服务器证书信任策略 / HTTPS server certificate trust policy
    /// - Returns: 解码后的结果 / Decoded result
    /// - Throws: `SynologyError` 各类业务或网络错误 / Various business or network errors
    func execute<Value: Decodable>(
        _ type: Value.Type,
        request: URLRequest,
        endpoint: ApiEndpoint,
        timeout: TimeInterval,
        serverTrustPolicy: ServerTrustPolicy,
        validateState: () throws -> Void = {}
    ) async throws -> Value {
        let (data, response) = try await executeRaw(
            request: request,
            endpoint: endpoint,
            timeout: timeout,
            serverTrustPolicy: serverTrustPolicy,
            validateState: validateState
        )
        return try await responseDecoder.decode(Value.self, from: data, response: response)
    }

    /// 执行 HTTP 请求并返回经过拦截器处理的原始响应。
    /// Execute an HTTP request and return the interceptor-processed raw response.
    func executeRaw(
        request: URLRequest,
        endpoint: ApiEndpoint,
        timeout: TimeInterval,
        serverTrustPolicy: ServerTrustPolicy,
        validateState: () throws -> Void = {}
    ) async throws -> (Data, URLResponse) {
        var context = RequestContext()
        let currentRequest = try await applyRequestInterceptors(request, endpoint: endpoint, context: &context)
        let requestID = String(UUID().uuidString.prefix(8))
        let httpClient = httpClientFactory(timeout, serverTrustPolicy)
        logRequestStart(requestID: requestID, request: currentRequest, endpoint: endpoint)

        do {
            try validateState()
            let (data, response) = try await httpClient.send(currentRequest)
            try validateState()

            context.duration = Date().timeIntervalSince(context.startTime)

            let processed = try await applyResponseInterceptors(.success((data, response)), endpoint: endpoint, context: &context)
            let processedData: Data
            let processedResponse: URLResponse

            switch processed {
            case let .success(value):
                processedData = value.0
                processedResponse = value.1
            case let .failure(error):
                throw error
            }

            try validateHTTPResponse(processedResponse)
            logRequestSuccess(requestID: requestID, request: currentRequest, response: processedResponse, duration: context.duration)
            return (processedData, processedResponse)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SynologyError {
            try validateState()
            context.duration = Date().timeIntervalSince(context.startTime)
            _ = try await applyResponseInterceptors(.failure(error), endpoint: endpoint, context: &context)
            logRequestFailure(requestID: requestID, request: currentRequest, error: error, duration: context.duration)
            throw error
        } catch let HTTPClientError.serverCertificateUntrusted(certificate) {
            try validateState()
            context.duration = Date().timeIntervalSince(context.startTime)
            let mappedError = errorMapper.map(certificate)
            _ = try await applyResponseInterceptors(.failure(mappedError), endpoint: endpoint, context: &context)
            logRequestFailure(requestID: requestID, request: currentRequest, error: mappedError, duration: context.duration)
            throw mappedError
        } catch let urlError as URLError {
            try validateState()
            context.duration = Date().timeIntervalSince(context.startTime)
            _ = try await applyResponseInterceptors(.failure(urlError), endpoint: endpoint, context: &context)
            let mappedError: SynologyError
            if urlError.code == .timedOut, !endpoint.method.isEmpty || endpoint.isCustomPath {
                // 只从 API 定义中提取诊断字段。原始 HTTP 请求没有 API 名称。
                mappedError = .requestTimeout(
                    api: endpoint.method.isEmpty ? endpoint.apiName : endpoint.apiName + "/" + endpoint.method,
                    timeout: timeout, elapsed: context.duration ?? 0,
                    limit: endpoint.parameters["limit"].flatMap { Int($0.stringValue) },
                    offset: endpoint.parameters["offset"].flatMap { Int($0.stringValue) }
                )
            } else {
                mappedError = errorMapper.map(urlError)
            }
            logRequestFailure(requestID: requestID, request: currentRequest, error: mappedError, duration: context.duration)
            throw mappedError
        } catch {
            try validateState()
            context.duration = Date().timeIntervalSince(context.startTime)
            _ = try await applyResponseInterceptors(.failure(error), endpoint: endpoint, context: &context)
            let wrappedError = SynologyError.network(message: error.localizedDescription)
            logRequestFailure(requestID: requestID, request: currentRequest, error: wrappedError, duration: context.duration)
            throw wrappedError
        }
    }

    /// 将响应体直接下载到临时文件，避免大媒体完整进入内存。
    /// Download a response body directly to a temporary file.
    func download(
        request: URLRequest,
        endpoint: ApiEndpoint,
        timeout: TimeInterval,
        serverTrustPolicy: ServerTrustPolicy,
        validateState: () throws -> Void = {}
    ) async throws -> URL {
        var context = RequestContext()
        let currentRequest = try await applyRequestInterceptors(
            request,
            endpoint: endpoint,
            context: &context
        )
        let httpClient = httpClientFactory(timeout, serverTrustPolicy)

        do {
            try validateState()
            let (fileURL, response) = try await httpClient.download(currentRequest)
            do {
                try validateState()
                try validateHTTPResponse(response)
                return fileURL
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SynologyError {
            try validateState()
            throw error
        } catch let HTTPClientError.serverCertificateUntrusted(certificate) {
            try validateState()
            throw errorMapper.map(certificate)
        } catch let urlError as URLError {
            try validateState()
            throw errorMapper.map(urlError)
        } catch {
            try validateState()
            throw SynologyError.network(message: error.localizedDescription)
        }
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SynologyError.network(message: "Invalid response")
        }
        guard (200 ... 299).contains(httpResponse.statusCode) else {
            throw SynologyError.network(message: "Invalid HTTP status: \(httpResponse.statusCode)")
        }
    }

    /// 按正向顺序执行所有请求拦截器（adapt 阶段）
    /// Apply all request interceptors in forward order (adapt phase)
    private func applyRequestInterceptors(_ request: URLRequest, endpoint: ApiEndpoint, context: inout RequestContext) async throws -> URLRequest {
        var current = request
        for interceptor in interceptorsProvider() {
            if let contextAware = interceptor as? RequestInterceptorWithContext {
                current = try await contextAware.adapt(current, for: endpoint, context: &context)
            } else {
                current = try await interceptor.adapt(current, for: endpoint)
            }
        }
        return current
    }

    /// 按逆向顺序执行所有响应拦截器（process 阶段）
    /// Apply all response interceptors in reverse order (process phase)
    private func applyResponseInterceptors(_ result: Result<(Data, URLResponse), Error>, endpoint: ApiEndpoint, context: inout RequestContext) async throws -> Result<(Data, URLResponse), Error> {
        var current = result
        for interceptor in interceptorsProvider().reversed() {
            if let contextAware = interceptor as? RequestInterceptorWithContext {
                current = try await contextAware.process(current, for: endpoint, context: &context)
            } else {
                current = try await interceptor.process(current, for: endpoint)
            }
        }
        return current
    }

    private func logRequestStart(requestID: String, request: URLRequest, endpoint: ApiEndpoint) {
        Logger.debug(
            "ApiRequestExecutor#execute start, requestId=\(requestID), api=\(endpoint.apiName), method=\(endpoint.method), httpMethod=\(request.httpMethod ?? endpoint.httpMethod.rawValue), url=\(Logger.sanitizedURLString(request.url)), headers=\(Logger.sanitizedHeaders(request.allHTTPHeaderFields)), body=\(Logger.sanitizedBodyString(request.httpBody)), \(connectionSummaryProvider()), \(sessionSummaryProvider())"
        )
    }

    private func logRequestSuccess(requestID: String, request: URLRequest, response: URLResponse, duration: TimeInterval?) {
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        let durationMillis = Int((duration ?? 0) * 1000)
        Logger.debug(
            "ApiRequestExecutor#execute success, requestId=\(requestID), statusCode=\(statusCode), durationMs=\(durationMillis), url=\(Logger.sanitizedURLString(request.url)), \(connectionSummaryProvider()), \(sessionSummaryProvider())"
        )
    }

    private func logRequestFailure(requestID: String, request: URLRequest, error: Error, duration: TimeInterval?) {
        let durationMillis = Int((duration ?? 0) * 1000)
        Logger.warn(
            "ApiRequestExecutor#execute failure, requestId=\(requestID), durationMs=\(durationMillis), error=\(error), url=\(Logger.sanitizedURLString(request.url)), headers=\(Logger.sanitizedHeaders(request.allHTTPHeaderFields)), \(connectionSummaryProvider()), \(sessionSummaryProvider())"
        )
    }
}
