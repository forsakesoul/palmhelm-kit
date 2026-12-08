import Testing
import Foundation
@testable import PalmhelmKit

// #135 Kit 契约：请求形状、应答解码（未知值兜底）、固定错误映射、纯规则与文案。
// 用 URLProtocol 桩走真实 BridgeClient 的请求路径，记录最近一次请求并回放指定状态与正文。
final class LaunchStubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        Self.lastBody = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }
}

@Suite(.serialized) struct SessionLaunchTests {
    private func client() -> BridgeClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LaunchStubProtocol.self]
        return BridgeClient(endpoint: BridgeEndpoint(host: "127.0.0.1", port: 47821, transport: .http), token: "tok", session: URLSession(configuration: config))
    }

    private func respond(_ status: Int, _ json: String) {
        LaunchStubProtocol.status = status
        LaunchStubProtocol.body = Data(json.utf8)
    }

    private func bodyObject() throws -> [String: Any] {
        let data = try #require(LaunchStubProtocol.lastBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: 请求形状

    @Test func launchOptionsIsGetWithBearerAndNoBody() async throws {
        respond(200, #"{"agents":[{"kind":"claude","available":true,"fullSupport":true,"models":[{"id":"opus","efforts":["low","max"]}]}],"dirs":[{"path":"/w/a","workspace":"main"}]}"#)
        let opts = try await client().launchOptions()
        let req = try #require(LaunchStubProtocol.lastRequest)
        #expect(req.httpMethod == "GET")
        #expect(req.url?.path == SessionLaunchPath.launchOptions)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(opts.agents.first?.models.first == LaunchModel(id: "opus", efforts: ["low", "max"]))
        #expect(opts.dirs == [LaunchDir(path: "/w/a", workspace: "main")])
    }

    @Test func launchSessionOmitsNilModelAndEffort() async throws {
        respond(200, #"{"state":"starting"}"#)
        _ = try await client().launchSession(SessionLaunchRequest(kind: "claude", dir: "/w/a", clientRequestId: "rid-1"))
        let req = try #require(LaunchStubProtocol.lastRequest)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path == SessionLaunchPath.sessions)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let obj = try bodyObject()
        #expect(Set(obj.keys) == Set(["kind", "dir", "clientRequestId"]))
        #expect(obj["clientRequestId"] as? String == "rid-1")
    }

    @Test func launchSessionSendsModelAndEffortWhenSet() async throws {
        respond(200, #"{"state":"starting"}"#)
        _ = try await client().launchSession(SessionLaunchRequest(kind: "codex", dir: "/w/a", model: "gpt-6-luna", effort: "xhigh", clientRequestId: "rid-2"))
        let obj = try bodyObject()
        #expect(obj["model"] as? String == "gpt-6-luna")
        #expect(obj["effort"] as? String == "xhigh")
    }

    // MARK: 应答解码

    @Test func decodesReadyWithTargetAndKnownReason() throws {
        let ready = try JSONDecoder().decode(SessionLaunchStatus.self, from: Data(#"{"state":"ready","targetId":"target:x"}"#.utf8))
        #expect(ready == SessionLaunchStatus(state: .ready, reason: nil, targetId: "target:x"))
        let failed = try JSONDecoder().decode(SessionLaunchStatus.self, from: Data(#"{"state":"failed","reason":"agent_not_found"}"#.utf8))
        #expect(failed.reason == .agentNotFound)
    }

    @Test func unknownStateAndReasonFallBackToUnknown() throws {
        let s = try JSONDecoder().decode(SessionLaunchStatus.self, from: Data(#"{"state":"queued_forever","reason":"brand_new_reason"}"#.utf8))
        #expect(s.state == .unknown)
        #expect(s.reason == .unknown)
        #expect(s.targetId == nil)
    }

    // MARK: 错误映射

    @Test func httpStatusesMapToTypedErrors() async throws {
        let cases: [(Int, String, SessionLaunchError)] = [
            (401, #"{"error":"unauthorized"}"#, .unauthorized),
            (403, #"{"error":"read_only"}"#, .readOnlyDevice),
            (409, #"{"error":"read_only"}"#, .readOnlyBridge),
            (409, #"{"error":"device_paused"}"#, .devicePaused),
            (400, #"{"error":"bad_request"}"#, .badRequest),
            (400, #"{"error":"dir_missing"}"#, .dirMissing),
            (400, #"{}"#, .badRequest),
            (404, #"{"error":"not_found"}"#, .unsupportedBridge),
            (500, #"{"error":"internal"}"#, .http(status: 500, code: "internal")),
        ]
        for (status, body, expected) in cases {
            respond(status, body)
            do {
                _ = try await client().launchSession(SessionLaunchRequest(kind: "claude", dir: "/w/a", clientRequestId: "rid"))
                Issue.record("status \(status) did not throw")
            } catch let e as SessionLaunchError {
                #expect(e == expected, "status \(status)")
            }
        }
    }

    @Test func optionsRouteNotFoundIsUnsupportedBridge() async throws {
        respond(404, #"{"error":"not_found"}"#)
        do {
            _ = try await client().launchOptions()
            Issue.record("404 did not throw")
        } catch let e as SessionLaunchError {
            #expect(e == .unsupportedBridge)
        }
    }

    // MARK: 纯规则与文案

    @Test func rulesMatchTheAgreedValues() {
        #expect(SessionLaunchRules.pollDeadline == 75)
        #expect(SessionLaunchRules.registerGrace == 20)
        // Bridge 的 Discover 周期为 15 秒，宽限必须更长。
        #expect(SessionLaunchRules.registerGrace > 15)
    }

    @Test func everyReasonHasNonEmptyCopyInBothLanguages() {
        for reason in SessionLaunchReason.allCases {
            let en = KitL10n.$locale.withValue(Locale(identifier: "en")) { SessionLaunchCopy.message(for: reason) }
            let zh = KitL10n.$locale.withValue(Locale(identifier: "zh-Hans")) { SessionLaunchCopy.message(for: reason) }
            #expect(!en.isEmpty && !zh.isEmpty, "reason \(reason.rawValue)")
            #expect(en != zh, "reason \(reason.rawValue) has no English translation")
        }
    }

    @Test func everyErrorHasCopy() {
        let errors: [SessionLaunchError] = [.unauthorized, .readOnlyDevice, .readOnlyBridge, .devicePaused, .badRequest, .dirMissing, .unsupportedBridge, .http(status: 500, code: nil)]
        for e in errors {
            #expect(!SessionLaunchCopy.message(for: e).isEmpty)
        }
        #expect(SessionLaunchCopy.message(for: .dirMissing) == LaunchDirGrouping.missingText)
    }
}
