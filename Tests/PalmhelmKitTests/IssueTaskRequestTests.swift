import Foundation
import Testing
@testable import PalmhelmKit

// #160 Kit 第一部分（K1）：BridgeClient 发出的 Issue 读取与来源请求，用 URLProtocol 桩逐条断言 URL、方法与请求体。
// 另含来源增删与 options 查询的固定文案（S2）。
@Suite(.serialized) struct IssueTaskRequestTests {
    static let sid = "0123456789abcdef"
    static let zh = Locale(identifier: "zh-Hans")
    static let en = Locale(identifier: "en")
    static let optionsJSON = #"{"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":false},"sources":[],"targets":[],"maxPromptUnits":8000}"#

    final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var body = Data()
        nonisolated(unsafe) static var last: URLRequest?
        nonisolated(unsafe) static var lastBody: Data?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Stub.last = request
            Stub.lastBody = request.httpBody ?? Stub.readStream(request.httpBodyStream)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
        static func readStream(_ stream: InputStream?) -> Data? {
            guard let stream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            return data
        }
    }

    static func client() -> BridgeClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Stub.self]
        return BridgeClient(endpoint: BridgeEndpoint(host: "127.0.0.1", port: 9), token: "tok", session: URLSession(configuration: cfg))
    }

    static func query(_ r: URLRequest?) -> [URLQueryItem] {
        URLComponents(url: r?.url ?? URL(string: "http://invalid")!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    }

    @Test func optionsWithoutQueryIsUnchanged() async throws {
        Stub.body = Data(Self.optionsJSON.utf8)
        _ = try await Self.client().issueTaskOptions()
        #expect(Stub.last?.httpMethod == "GET")
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/options")
        #expect(Stub.last?.url?.query == nil)
    }

    @Test func optionsQueryCarriesRecheckSourceIdAndDiscover() async throws {
        Stub.body = Data(Self.optionsJSON.utf8)
        _ = try await Self.client().issueTaskOptions(IssueTaskOptionsQuery(recheck: true, sourceId: Self.sid, discover: true))
        #expect(Self.query(Stub.last) == [
            URLQueryItem(name: "recheck", value: "1"),
            URLQueryItem(name: "sourceId", value: Self.sid),
            URLQueryItem(name: "discover", value: "1"),
        ])
    }

    @Test func listOpenMatchesLegacyRequestAndClosedAddsState() async throws {
        Stub.body = Data(#"{"items":[],"page":2}"#.utf8)
        let c = Self.client()
        _ = try await c.issueTaskList(sourceId: Self.sid, page: 2)
        let legacy = Stub.last?.url?.absoluteString
        #expect(Self.query(Stub.last).map(\.name) == ["sourceId", "page"], "旧请求不带 state")
        _ = try await c.issueTaskList(sourceId: Self.sid, state: .open, page: 2)
        #expect(Stub.last?.url?.absoluteString == legacy, ".open 与旧方法的 URL 逐字相同")
        _ = try await c.issueTaskList(sourceId: Self.sid, state: .closed, page: 2)
        #expect(Self.query(Stub.last) == [
            URLQueryItem(name: "sourceId", value: Self.sid),
            URLQueryItem(name: "page", value: "2"),
            URLQueryItem(name: "state", value: "closed"),
        ])
    }

    @Test func commentsCursorNilOmittedAndValueRoundTrips() async throws {
        Stub.body = Data(#"{"items":[],"hasMore":false,"nextCursor":null}"#.utf8)
        let c = Self.client()
        _ = try await c.issueTaskComments(sourceId: Self.sid, number: 7, cursor: nil)
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/github/issues/\(Self.sid)/7/comments")
        #expect(Stub.last?.url?.query == nil)
        let raw = "a b+c/=?&#é"
        _ = try await c.issueTaskComments(sourceId: Self.sid, number: 7, cursor: raw)
        #expect(Self.query(Stub.last) == [URLQueryItem(name: "cursor", value: raw)])
    }

    @Test func addSourceIsPostWithRepoBody() async throws {
        Stub.body = Data(#"{"source":{"sourceId":"0123456789abcdef","repo":"octo/handoff","generation":"7"},"sourceGeneration":"7"}"#.utf8)
        let result = try await Self.client().issueTaskAddSource(repo: "octo/handoff")
        #expect(Stub.last?.httpMethod == "POST")
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/github/sources")
        let body = try JSONSerialization.jsonObject(with: Stub.lastBody ?? Data()) as? [String: String]
        #expect(body == ["repo": "octo/handoff"])
        #expect(result.source?.generation == "7")
    }

    @Test func removeSourceIsDeleteWithGeneration() async throws {
        Stub.body = Data(#"{"removed":true,"sourceGeneration":"8"}"#.utf8)
        _ = try await Self.client().issueTaskRemoveSource(sourceId: Self.sid, generation: "7")
        #expect(Stub.last?.httpMethod == "DELETE")
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/github/sources/\(Self.sid)")
        #expect(Self.query(Stub.last) == [URLQueryItem(name: "generation", value: "7")])
    }

    // Kit O1-018：经 IssueTaskTransport 协议调用时，addSource/removeSource 转调到同一条 POST/DELETE 请求。
    @Test func transportSourceWritesForwardToBridgeRequests() async throws {
        let t: IssueTaskTransport = Self.client()
        Stub.last = nil
        Stub.body = Data(#"{"source":{"sourceId":"0123456789abcdef","repo":"octo/handoff","generation":"7"},"sourceGeneration":"7"}"#.utf8)
        _ = try await t.addSource(repo: "octo/handoff")
        #expect(Stub.last?.httpMethod == "POST")
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/github/sources")
        let body = try JSONSerialization.jsonObject(with: Stub.lastBody ?? Data()) as? [String: String]
        #expect(body == ["repo": "octo/handoff"])

        Stub.last = nil
        Stub.body = Data(#"{"removed":true,"sourceGeneration":"8"}"#.utf8)
        _ = try await t.removeSource(sourceId: Self.sid, generation: "7")
        #expect(Stub.last?.httpMethod == "DELETE")
        #expect(Stub.last?.url?.path == "/v1/issue-tasks/github/sources/\(Self.sid)")
        #expect(Self.query(Stub.last) == [URLQueryItem(name: "generation", value: "7")])
    }

    @Test func sourceRemovalAndManagementCopy() {
        KitL10n.$locale.withValue(Self.zh) {
            #expect(IssueTaskRules.copy(forCode: "github_source_management_required") == "这台设备还不能管理 GitHub 来源。")
            #expect(IssueTaskRules.sourceRemovalCopy(forCode: "source_changed") == "来源清单已变化，请刷新后重试。")
        }
        KitL10n.$locale.withValue(Self.en) {
            #expect(IssueTaskRules.copy(forCode: "github_source_management_required") == "This device can't manage GitHub sources yet.")
            #expect(IssueTaskRules.sourceRemovalCopy(forCode: "source_changed") == "The source list changed. Refresh and try again.")
        }
    }

    // K2a：removeSource 的 generation 原样透传；非规范十进制在发请求前拒绝（与 Stub 共享状态，故放在本串行 suite 内）。
    // 16. removeSource：generation 原样透传；非规范十进制在发请求前拒绝。
    @Test func removeSourceSendsGenerationAndRejectsNonCanonicalBeforeRequest() async throws {
        Stub.last = nil
        Stub.body = Data(#"{"removed":true,"sourceGeneration":"8"}"#.utf8)
        _ = try await Self.client().issueTaskRemoveSource(sourceId: "0123456789abcdef", generation: "42")
        #expect(Stub.last?.url?.query == "generation=42")
        for bad in ["007", "+1", "0", "-3", "4x", ""] {
            Stub.last = nil
            await #expect(throws: BridgeError.badURL) {
                _ = try await Self.client().issueTaskRemoveSource(sourceId: "0123456789abcdef", generation: bad)
            }
            #expect(Stub.last == nil, "非法代次不发请求：\(bad)")
        }
    }

}
