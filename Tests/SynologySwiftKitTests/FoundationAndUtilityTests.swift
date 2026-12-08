import XCTest
@testable import SynologySwiftKit

final class FoundationAndUtilityTests: XCTestCase {
    func testVersionInParametersIsRejectedBeforeResolution() async {
        let resolver = ApiEndpointResolver(apiInfoProvider: { nil })
        let endpoints = [
            ApiEndpoint.get(api: SynologyApi.AudioStation.FOLDER, method: "list", parameters: ["version": 3]),
            ApiEndpoint.post(api: SynologyApi.AudioStation.FOLDER, method: "list", version: 3, parameters: ["version": 3]),
            ApiEndpoint(api: SynologyApi.Core.INFO, fullPath: "/webapi/query.cgi") { ("version", 1) }
        ]
        for endpoint in endpoints {
            do {
                _ = try await resolver.resolve(endpoint)
                XCTFail("Version parameters must not be silently overwritten")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("ApiEndpoint.version"))
            }
        }
    }

    func testDeclaredVersionSurvivesGetPostAndPublicURLConstruction() async throws {
        let api = SynologyApi.AudioStation.FOLDER
        let provider = TestApiInfoProvider(nodes: [api.name: ApiInfoNode(path: "AudioStation/folder.cgi", minVersion: 1, maxVersion: 3, requestFormat: nil)])
        let resolver = ApiEndpointResolver(apiInfoProvider: { provider })
        let factory = ApiRequestFactory(connectionProvider: { (.lan, "https://nas.invalid") }, sessionProvider: { nil })
        for requestedVersion in [1, 2, 3] {
            let expected = String(requestedVersion)
            for endpoint in [ApiEndpoint.get(api: api, method: "list", version: requestedVersion), ApiEndpoint.post(api: api, method: "list", version: requestedVersion)] {
                let resolved = try await resolver.resolve(endpoint)
                let request = try await factory.makeRequest(endpoint: endpoint, resolved: resolved)
                let encoded = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? request.url?.query ?? ""
                XCTAssertTrue(encoded.split(separator: "&").contains(Substring("version=\(expected)")))
                let publicURL = try await factory.makeURL(endpoint: endpoint, resolved: resolved)
                XCTAssertEqual(URLComponents(url: publicURL, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "version" }?.value, expected)
            }
        }
    }

    func testUnsupportedDeclaredVersionsAreRejected() async throws {
        let api = SynologyApi.AudioStation.FOLDER
        let provider = TestApiInfoProvider(nodes: [api.name: ApiInfoNode(path: "AudioStation/folder.cgi", minVersion: 2, maxVersion: 3, requestFormat: nil)])
        let resolver = ApiEndpointResolver(apiInfoProvider: { provider })
        for version in [1, 4] {
            for endpoint in [ApiEndpoint.get(api: api, method: "list", version: version), ApiEndpoint.post(api: api, method: "list", version: version)] {
                do {
                    _ = try await resolver.resolve(endpoint)
                    XCTFail("Unsupported version must fail resolution")
                } catch let SynologyError.api(code, message) {
                    XCTAssertEqual(code, 104)
                    XCTAssertTrue(message.contains("version \(version)"))
                    XCTAssertTrue(message.contains("2...3"))
                }
            }
        }
    }

    func testDiscoveryDeclaresVersionAndWorksWithoutDiscoveryProvider() async throws {
        let client = MockApiClient()
        client.connection = (.lan, "https://nas.invalid")
        client.mockResponse = ["SYNO.DSM.Info": ApiInfoNode(path: "entry.cgi", minVersion: 1, maxVersion: 2, requestFormat: nil)]
        let discovery = ApiInfoApi(apiClient: client, keyValueStorage: MockKeyValueStorage())
        discovery.selectServer("nas.invalid")
        try await discovery.refresh()
        let endpoint = try XCTUnwrap(client.requestedEndpoints.first)
        XCTAssertEqual(endpoint.version, 1)
        XCTAssertEqual(endpoint.method, "query")
        XCTAssertNil(endpoint.parameters["version"])
        let resolved = try await ApiEndpointResolver(apiInfoProvider: { nil }).resolve(endpoint)
        let factory = ApiRequestFactory(connectionProvider: { (.lan, "https://nas.invalid") }, sessionProvider: { nil })
        let request = try await factory.makeRequest(endpoint: endpoint, resolved: resolved)
        let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let params = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(components.path, "/webapi/query.cgi")
        XCTAssertEqual(params["version"], "1")
        XCTAssertEqual(params["method"], "query")
        XCTAssertEqual(params["api"], "SYNO.API.Info")
        XCTAssertEqual(params["query"], "all")
    }

    func testApiRequestFactoryEncodesFormSeparatorsInsideLyrics() async throws {
        let endpoint = ApiEndpoint.custom(
            api: SynologyApi.AudioStation.TAG_EDITOR_UI,
            path: "/webman/tag_editor.cgi",
            httpMethod: .post,
            parameters: ["data": .string(#"{"lyrics":"[ar:伍佰 &amp; China Blue]"}"#)]
        )
        let resolved = ResolvedApiEndpoint(
            name: endpoint.apiName,
            method: endpoint.method,
            version: endpoint.version,
            parameters: endpoint.parameters,
            apiPath: "/webman/tag_editor.cgi",
            requireAuthCookie: false,
            requireAuthQuery: false
        )
        let factory = ApiRequestFactory(
            connectionProvider: { (.lan, "https://nas.local") },
            sessionProvider: { nil }
        )

        let request = try await factory.makeRequest(endpoint: endpoint, resolved: resolved)
        let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })

        XCTAssertTrue(body.contains("%26amp%3B"))
        XCTAssertFalse(body.contains("&amp;"))
        XCTAssertEqual(body.split(separator: "&").count, 2)
    }

    func testJsonUtilsAndLyricsResultDecoding() throws {
        let update = TagEditorUpdate(
            files: [],
            title: "Track",
            artist: "Artist",
            album: "Album",
            albumArtist: "Artist",
            composer: "Composer",
            genre: "Pop",
            lyrics: "lyric",
            track: 1,
            disc: 1,
            year: 2024
        )
        XCTAssertNotNil(JsonUtils.toJson(codable: [TagEditorRequest(update: update)]))

        let stringData = try makeJSONData(["lyrics": "plain lyrics"])
        let objectData = try makeJSONData(["lyrics": ["lyrics": "nested lyrics"]])
        let emptyData = try makeJSONData(["lyrics": NSNull()])

        XCTAssertEqual(try JSONDecoder().decode(LyricsResult.self, from: stringData).lyrics?.lyrics, "plain lyrics")
        XCTAssertEqual(try JSONDecoder().decode(LyricsResult.self, from: objectData).lyrics?.lyrics, "nested lyrics")
        XCTAssertNil(try JSONDecoder().decode(LyricsResult.self, from: emptyData).lyrics)
    }

    func testTagEditorResultDecodesWriteFailFiles() throws {
        let data = try makeJSONData([
            "success": true,
            "files": [],
            "write_fail_files": [["error_reason": "error_noprivilege"]]
        ])

        let result = try JSONDecoder().decode(TagEditorResult.self, from: data)

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.writeFailFiles.map(\.errorReason), ["error_noprivilege"])
    }

    func testConnectionTypeHelpersAndHttpTypeScheme() {
        XCTAssertEqual(ConnectionType.getByName(name: "lan"), .lan)
        XCTAssertNil(ConnectionType.getByName(name: "missing"))
        XCTAssertEqual(ConnectionType.lan.name, "lan")
        XCTAssertEqual(ConnectionType.ordered.first, .lan)
        XCTAssertEqual(ConnectionType.ordered.last, .custom_domain)
        XCTAssertEqual(HttpType.HTTPS.httpScheme, "https://")
        XCTAssertEqual(HttpType.HTTP.httpScheme, "http://")
    }

    func testKeyValueStorageSupportsPrimitiveAndCodableValues() {
        let storage = MockKeyValueStorage()
        storage.setString("value", forKey: "string")
        storage.setInteger(3, forKey: "int")
        storage.setBool(true, forKey: "bool")
        storage.setDate(Date(timeIntervalSince1970: 10), forKey: "date")
        storage.setCodable(makeAudioStationInfo(), forKey: "info")

        XCTAssertEqual(storage.string(forKey: "string"), "value")
        XCTAssertEqual(storage.integer(forKey: "int"), 3)
        XCTAssertEqual(storage.bool(forKey: "bool"), true)
        XCTAssertNotNil(storage.date(forKey: "date"))
        let storedInfo: AudioStationInfo? = storage.codable(forKey: "info")
        XCTAssertEqual(storedInfo?.version, makeAudioStationInfo().version)
    }

    func testSynologyErrorsAndApiResponseMapping() throws {
        XCTAssertEqual(SynologyError.authMessage(forCode: 403), Localization.text("AUTHENTICATION_CODE_REQUIRED"))

        let expired = SynologyApiError(code: 106)
        let apiNotFound = SynologyApiError(code: 102)
        let unknown = SynologyApiError.unknown

        guard case .sessionExpired(106, _) = expired.toSynologyError() else {
            return XCTFail("Expected sessionExpired")
        }
        guard case .api(102, _) = apiNotFound.toSynologyError() else {
            return XCTFail("Expected api error")
        }
        XCTAssertEqual(unknown.code, -1)

        let success = SynologyResponse(success: true, error: nil, data: "ok")
        XCTAssertEqual(try success.unwrap(), "ok")

        do {
            _ = try SynologyResponse<String>(success: false, error: SynologyApiError(code: 105), data: nil).unwrap()
            XCTFail("Expected unwrap to throw")
        } catch let SynologyError.api(code, _) {
            XCTAssertEqual(code, 105)
        }
        guard case .auth(411, _) = SynologyApiError(code: 411).toSynologyError() else {
            return XCTFail("Expected account locked auth error")
        }
    }

    func testSynologyApiErrorDecodesBothErrorsShapes() throws {
        // 常规错误：errors 为子错误码数组 / Regular error: errors is an array of sub-codes
        let arrayForm = Data(#"{"success":false,"error":{"code":1002,"errors":[1006]}}"#.utf8)
        let arrayResponse = try JSONDecoder().decode(SynologyResponse<EmptyData>.self, from: arrayForm)
        XCTAssertEqual(arrayResponse.error?.code, 1002)
        XCTAssertEqual(arrayResponse.error?.errors, [1006])

        // 2FA 错误：errors 为字典 {token, types} / 2FA error: errors is a dictionary {token, types}
        let dictForm = Data(#"{"success":false,"error":{"code":403,"errors":{"token":"jwt","types":[{"type":"otp"}]}}}"#.utf8)
        let dictResponse = try JSONDecoder().decode(SynologyResponse<EmptyData>.self, from: dictForm)
        XCTAssertEqual(dictResponse.error?.code, 403)
        XCTAssertEqual(dictResponse.error?.errors, [])
        guard case .auth(403, _)? = dictResponse.error?.toSynologyError() else {
            return XCTFail("Expected auth error for code 403")
        }
    }

    func testApiEndpointAndParametersBuilder() {
        let endpoint = ApiEndpoint(api: SynologyApi.AudioStation.SONG, method: "list", version: 3, httpMethod: .post) {
            ("limit", 10)
            ("keyword", "hello")
            if true {
                ("offset", 0)
            }
            for pair in [("library", "shared"), ("additional", "song_tag")] {
                pair
            }
        }

        XCTAssertEqual(endpoint.apiName, SynologyApi.AudioStation.SONG.name)
        XCTAssertEqual(endpoint.parameters["limit"]?.stringValue, "10")
        XCTAssertEqual(endpoint.parameters["library"]?.stringValue, "shared")
        XCTAssertEqual(ApiEndpoint.post(api: SynologyApi.AudioStation.SEARCH, method: "list").httpMethod, .post)
        XCTAssertTrue(ApiEndpoint.custom(api: SynologyApi.AudioStation.TAG_EDITOR_UI, path: "/tag").isCustomPath)
        let floatLiteralValue: ApiParameterValue = 1.5
        XCTAssertEqual(floatLiteralValue.stringValue, "1.5")

        let arrayValue: ApiParameterValue = ["music_1", "music_2"]
        XCTAssertEqual(arrayValue.stringValue, "music_1,music_2")

        struct Payload: Encodable {
            let id: String
        }
        let jsonValue = try? ApiParameterValue.jsonEncoded(Payload(id: "music_1"))
        XCTAssertEqual(jsonValue?.stringValue, #"{"id":"music_1"}"#)
    }

    func testAuthInterceptorInjectsSidAndCookieAndClearsExpiredSession() async throws {
        var didExpire = false
        let interceptor = AuthInterceptor(
            sessionProvider: { ("sid-123", "did-123") },
            onSessionExpired: { didExpire = true }
        )

        var getRequest = URLRequest(url: URL(string: "https://nas.local/path?foo=bar")!)
        getRequest.httpMethod = "GET"
        let getEndpoint = ApiEndpoint(api: SynologyApi.AudioStation.COVER, method: "cover", sidOnQuery: true)
        let adaptedGet = try await interceptor.adapt(getRequest, for: getEndpoint)
        XCTAssertTrue(adaptedGet.url?.absoluteString.contains("_sid=sid-123") == true)

        var postRequest = URLRequest(url: URL(string: "https://nas.local/path")!)
        postRequest.httpMethod = "POST"
        postRequest.httpBody = "foo=bar".data(using: .utf8)
        let postEndpoint = ApiEndpoint(api: SynologyApi.AudioStation.INFO, method: "getinfo", httpMethod: .post, sidOnCookie: true)
        let adaptedPost = try await interceptor.adapt(postRequest, for: postEndpoint)
        XCTAssertEqual(adaptedPost.value(forHTTPHeaderField: "Cookie"), "id=sid-123; did=did-123")

        _ = try await interceptor.process(.failure(SynologyError.sessionExpired(code: 106, message: "expired")), for: postEndpoint)
        XCTAssertTrue(didExpire)
    }

    func testRequestInterceptorDefaultsAndRequestContext() async throws {
        struct DummyInterceptor: RequestInterceptorWithContext {}

        let request = URLRequest(url: URL(string: "https://example.com")!)
        let endpoint = ApiEndpoint(api: SynologyApi.Core.INFO, method: "query")
        var context = RequestContext(metadata: ["trace": "1"])
        let interceptor = DummyInterceptor()

        let adapted = try await interceptor.adapt(request, for: endpoint, context: &context)
        let processed = try await interceptor.process(.success((Data(), URLResponse())), for: endpoint, context: &context)

        XCTAssertEqual(adapted.url, request.url)
        XCTAssertEqual(context.metadata["trace"], "1")
        guard case .success = processed else {
            return XCTFail("Expected default process success passthrough")
        }
    }
}
