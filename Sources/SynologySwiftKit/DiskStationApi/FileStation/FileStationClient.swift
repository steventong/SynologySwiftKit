//
//  FileStationClient.swift
//  SynologySwiftKit
//
//  Created by Steven on 2024/10/4.
//

import Foundation

/// FileStation API 入口（依赖注入）
/// FileStation API entry (dependency injection)
public final class FileStationClient {
    /// API 客户端（internal 以便 extension 使用）
    /// API client (internal for extension access)
    let apiClient: ApiEndpointClient

    /// 初始化 FileStation API
    /// Initialize FileStation API
    /// - Parameter apiClient: API 客户端
    init(apiClient: ApiEndpointClient) {
        self.apiClient = apiClient
    }

    /// Authenticated original-file URL for streaming. Contains a session token; do not log or persist it.
    public func playbackURL(path: String) async throws -> URL {
        let paths = try ApiParameterValue.jsonEncoded([path])
        return try await apiClient.buildUrl(ApiEndpoint(
            api: ApiDefinition(name: "SYNO.FileStation.Download"),
            method: "download", version: 2, sidOnQuery: true, sidOnCookie: false
        ) {
            ("path", paths)
            ("mode", "open")
        })
    }

    /// Gets SYNO.FileStation.Info (v2).
    /// Requires File Station access; a permission failure alone does not indicate an invalid SID.
    /// Returns the API envelope without invalidating the session. An explicit SID excludes ambient cookies.
    public func info(sid: String? = nil) async throws -> DSMReadResponse {
        try await apiClient.requestEnvelope(ApiEndpoint(
            api: SynologyApi.FileStation.INFO, method: "get", version: 2,
            httpMethod: .get, sidOnQuery: sid == nil, sidOnCookie: false
        ) {
            if let sid { ("_sid", sid) }
        })
    }

    /// 用 delete 等服务器完成删除。成功时响应没有数据，失败时抛出服务器错误。
    public func delete(path: String) async throws {
        let paths = try ApiParameterValue.jsonEncoded([path])
        let _: EmptyData = try await apiClient.request(
            ApiEndpoint(api: SynologyApi.FileStation.DELETE, method: "delete", version: 2, httpMethod: .post) {
                ("path", paths)
            }
        )
    }
}
