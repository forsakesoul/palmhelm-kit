import Foundation
import Testing
@testable import PalmhelmKit

@Suite(.serialized) struct RelayCapabilityTests {
    private static let pin = Data(repeating: 1, count: 32).base64EncodedString()
    private static let key = Data(repeating: 2, count: 32).base64EncodedString()

    final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var body = Data()
        nonisolated(unsafe) static var nonHTTPResponse = false
        nonisolated(unsafe) static var failWith: URLError.Code?
        nonisolated(unsafe) static var requests = 0
        nonisolated(unsafe) static var method: String?
        nonisolated(unsafe) static var path: String?
        nonisolated(unsafe) static var authorization: String?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Stub.requests += 1
            Stub.method = request.httpMethod
            Stub.path = request.url?.path
            Stub.authorization = request.value(forHTTPHeaderField: "Authorization")
            if let code = Stub.failWith {
                client?.urlProtocol(self, didFailWithError: URLError(code))
                return
            }
            let response: URLResponse = Stub.nonHTTPResponse
                ? URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
                : HTTPURLResponse(url: request.url!, statusCode: Stub.status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func client(host: String = "bridge.example", transport: Transport = .https,
                        pin: String? = Self.pin, token: String? = "device.secret") -> BridgeClient {
        Stub.requests = 0; Stub.method = nil; Stub.path = nil; Stub.authorization = nil; Stub.failWith = nil; Stub.nonHTTPResponse = false
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return BridgeClient(endpoint: BridgeEndpoint(host: host, port: 47821, transport: transport, spkiSha256: pin),
                            token: token, session: URLSession(configuration: config))
    }

    private func reply(_ json: String) { reply(200, json) }

    private func reply(_ status: Int, _ json: String) {
        Stub.status = status
        Stub.body = Data(json.utf8)
    }

    @Test func fetchesStrictDevelopmentCapabilityWithBearer() async {
        reply(#"{"relayPublicKey":"\#(Self.key)","environment":"development","supportedActions":["create"]}"#)
        let outcome = await client().relayCapability()
        #expect(outcome == .available(RelayCapability(relayPublicKey: Self.key, environment: "development", supportedActions: ["create"])))
        #expect(Stub.requests == 1)
        #expect(Stub.method == "GET")
        #expect(Stub.path == "/v1/devices/self/relay")
        #expect(Stub.authorization == "Bearer device.secret")
    }

    @Test func classifiesUnsupportedUnauthorizedAndOtherStatusesSeparately() async {
        reply(404, #"{"error":"not_found"}"#)
        #expect(await client().relayCapability() == .unsupported)
        reply(401, #"{"error":"unauthorized"}"#)
        #expect(await client().relayCapability() == .unauthorized)
        reply(503, #"{"error":"unavailable"}"#)
        #expect(await client().relayCapability() == .failure(.httpStatus(503)))
    }

    @Test func rejectsMalformedCapabilityWithoutDowngrading() async {
        let invalid = [
            #"[]"#,
            #"{"relayPublicKey":"\#(Self.key)","environment":"development"}"#,
            #"{"relayPublicKey":"\#(Self.key)","environment":"development","supportedActions":["create"],"extra":true}"#,
            #"{"relayPublicKey":"\#(Self.key)","environment":"production","supportedActions":["create"]}"#,
            #"{"relayPublicKey":"\#(Self.key)","environment":"development","supportedActions":["create","read"]}"#,
            #"{"relayPublicKey":"\#(Data(repeating: 2, count: 31).base64EncodedString())","environment":"development","supportedActions":["create"]}"#,
            #"{"relayPublicKey":"\#(Self.key.replacingOccurrences(of: "=", with: ""))","environment":"development","supportedActions":["create"]}"#,
        ]
        let c = client()
        for json in invalid {
            reply(200, json)
            #expect(await c.relayCapability() == .invalidResponse)
        }
    }

    @Test func insecureEndpointsAndCredentialsSendNoRequest() async {
        let cases: [(BridgeClient, RelayCapabilityRequestError)] = [
            (client(transport: .http), .insecureTransport),
            (client(host: "127.0.0.1", transport: .http), .insecureTransport),
            (client(pin: nil), .missingSPKI),
            (client(pin: "not-base64"), .invalidSPKI),
            (client(pin: Data(repeating: 1, count: 31).base64EncodedString()), .invalidSPKI),
            (client(token: nil), .missingBearer),
            (client(token: "bad\ntoken"), .invalidBearer),
            (client(token: "bad:token"), .invalidBearer),
        ]
        for (c, expected) in cases {
            #expect(await c.relayCapability() == .invalidRequest(expected))
        }
        #expect(Stub.requests == 0)
    }

    @Test func networkAndCancellationAreFailures() async {
        let c = client()
        Stub.failWith = .notConnectedToInternet
        #expect(await c.relayCapability() == .failure(.network))
        Stub.failWith = .timedOut
        #expect(await c.relayCapability() == .failure(.timeout))
        Stub.failWith = .serverCertificateUntrusted
        #expect(await c.relayCapability() == .failure(.tls))
        Stub.failWith = .cancelled
        #expect(await c.relayCapability() == .failure(.cancelled))
    }

    @Test func nonHTTPResponseIsInvalidResponse() async {
        let c = client()
        Stub.nonHTTPResponse = true
        #expect(await c.relayCapability() == .invalidResponse)
        #expect(Stub.requests == 1)
    }

    @Test func productionEnvironmentDecodingIsStrictAndDoesNotAutoUpgradeOrDowngrade() async {
        let c = client()
        Stub.nonHTTPResponse = false
        Stub.failWith = nil
        Stub.status = 200
        Stub.body = Data(#"{"relayPublicKey":"\#(Self.key)","environment":"production","supportedActions":["create"]}"#.utf8)

        // Default development call rejects production capability.
        #expect(await c.relayCapability() == .invalidResponse)

        // Explicit production call accepts matching production capability.
        #expect(await c.relayCapability(expectedEnvironment: .production) == .available(
            RelayCapability(relayPublicKey: Self.key, environment: "production", supportedActions: ["create"])
        ))

        // Production call rejects development or unknown environment.
        Stub.body = Data(#"{"relayPublicKey":"\#(Self.key)","environment":"development","supportedActions":["create"]}"#.utf8)
        #expect(await c.relayCapability(expectedEnvironment: .production) == .invalidResponse)

        Stub.body = Data(#"{"relayPublicKey":"\#(Self.key)","environment":"staging","supportedActions":["create"]}"#.utf8)
        #expect(await c.relayCapability(expectedEnvironment: .production) == .invalidResponse)
    }
}
