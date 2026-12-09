import Foundation

// MARK: - ApiEndpointResolver

/// API 端点解析器
/// API endpoint resolver
///
/// 负责将 `ApiEndpoint`（逻辑描述）解析为 `ResolvedApiEndpoint`（含路径 + 版本 + 参数的可执行描述）。
/// Resolves `ApiEndpoint` (logical description) into `ResolvedApiEndpoint` (executable description with path, version, and parameters).
///
/// 解析流程：
/// Resolution flow:
/// 1. 自定义路径端点直接返回，不查询 API 信息。
///    Custom path endpoints are returned directly without querying API info.
/// 2. 标准端点通过 `ApiInfoProviding` 获取路径和服务器支持的版本范围，把声明版本限制到该范围内，再合并公共参数。
///    Standard endpoints fetch the path and supported version range, clamp the declared version into it, and merge common parameters.
final class ApiEndpointResolver {
    /// 通过闭包延迟获取 API 信息提供者，避免循环依赖。
    /// API info provider (lazily resolved via closure to avoid circular dependency)
    private let apiInfoProvider: () -> ApiInfoProviding?

    /// 初始化解析器
    /// Initialize resolver
    /// - Parameter apiInfoProvider: 延迟获取 API 信息提供者的闭包 / Closure to lazily retrieve API info provider
    init(apiInfoProvider: @escaping () -> ApiInfoProviding?) {
        self.apiInfoProvider = apiInfoProvider
    }

    /// 解析端点（异步）
    /// Resolve endpoint (async)
    /// - Parameter endpoint: 待解析的 API 端点 / API endpoint to resolve
    /// - Returns: 可执行的解析端点（含路径、版本、参数）/ Executable resolved endpoint (path, version, parameters)
    /// - Throws: API 信息查询错误。
    func resolve(_ endpoint: ApiEndpoint) async throws -> ResolvedApiEndpoint {
        guard endpoint.parameters["version"] == nil else {
            throw SynologyError.api(code: -1, message: "Declare the API version using ApiEndpoint.version, not parameters[\"version\"].")
        }
        if endpoint.isCustomPath {
            return ResolvedApiEndpoint(
                name: endpoint.apiName,
                method: endpoint.method,
                version: endpoint.version,
                parameters: endpoint.parameters,
                apiPath: endpoint.fullPath ?? "",
                requireAuthCookie: endpoint.sidOnCookie ?? endpoint.requireAuthCookie,
                requireAuthQuery: endpoint.sidOnQuery ?? endpoint.requireQuerySid
            )
        }

        guard let apiInfoProvider = apiInfoProvider() else {
            throw SynologyError.network(message: "Host not configured")
        }

        let apiName = endpoint.apiName
        let fetchedApiInfo = try await apiInfoProvider.getApiInfoByApiName(apiName: apiName)
        // 版本选择规则：声明版本是上限，再限制到服务器支持的范围内。不要改成下面两种做法：
        //
        // 1. 严格校验（超出范围直接报错）：曾在 2026-10 这样改过，结果旧版 Audio Station 的 Info 最高只到 4，
        //    而 SDK 声明 6，所有请求都报 104，DS Music 1.0.26 在旧 NAS 上完全无法播放，只好撤回重新提审。
        // 2. 直接用服务器最高版本：声明版本是代码按它写参数、解析字段并测试过的版本。NAS 升级后最高版本变高，
        //    返回格式可能变化，App 没改一行代码就会解析失败。群晖自己的 DS Audio 新网络层也是
        //    min(服务器最高版本, 声明版本) 的写法（如 Info 为 coerceAtMost(maxVersion, 6)）。
        //
        // 往下调到旧版本通常可用，因为旧版本接口一般是新版本的子集；旧 NAS 真的没有某个方法时，服务器会返回 103。
        let apiVersion = min(max(endpoint.version, fetchedApiInfo.minVersion), fetchedApiInfo.maxVersion)

        // 合并调用方参数与公共参数（api / version / method）
        // Merge caller parameters with common parameters (api / version / method)
        let mergedParameters = endpoint.parameters.merging([
            "api": .string(apiName),
            "version": .int(apiVersion),
            "method": .string(endpoint.method),
        ]) { current, _ in current }

        let apiPath: String
        if let pathSuffix = endpoint.pathSuffix {
            apiPath = "/webapi/\(fetchedApiInfo.path)\(pathSuffix)"
        } else {
            apiPath = "/webapi/\(fetchedApiInfo.path)"
        }

        return ResolvedApiEndpoint(
            name: apiName,
            method: endpoint.method,
            version: apiVersion,
            parameters: mergedParameters,
            apiPath: apiPath,
            requireAuthCookie: endpoint.sidOnCookie ?? endpoint.requireAuthCookie,
            requireAuthQuery: endpoint.sidOnQuery ?? endpoint.requireQuerySid
        )
    }
}
