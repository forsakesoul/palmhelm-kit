import CryptoKit
import Foundation
import Security
import Testing
@testable import PalmhelmKit

@Suite(.serialized) struct RelayBindingTests {
    private static let pin = Data(repeating: 1, count: 32).base64EncodedString()
    private static let keyID = Data(repeating: 2, count: 32).base64EncodedString()
    private static let bridgePublicKey = Data(repeating: 3, count: 32).base64EncodedString()
    private static let otherBridgePublicKey = Data(repeating: 4, count: 32).base64EncodedString()
    private static let bridgeProof = Data(repeating: 5, count: 64).base64EncodedString()
    private static let challenge = RelayBindingWire.encodeRawURLBase64(Data(repeating: 6, count: 32))
    private static let bindingID = RelayBindingWire.encodeRawURLBase64(Data(repeating: 7, count: 16))
    private static let otherBindingID = RelayBindingWire.encodeRawURLBase64(Data(repeating: 8, count: 16))
    private static let tokenHex = String(repeating: "ab", count: 32)
    private static let attestation = Data([0x01, 0x02, 0x03, 0x04])
    private static let assertion = Data([0x05, 0x06, 0x07, 0x08])

    final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest, Data?) -> (Int, Data))?
        nonisolated(unsafe) static var failWith: URLError.Code?
        nonisolated(unsafe) static var requests: [(method: String?, url: URL?, auth: String?, contentType: String?, body: Data?)] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let bodyData = Self.readBody(from: request)
            Stub.requests.append((
                method: request.httpMethod,
                url: request.url,
                auth: request.value(forHTTPHeaderField: "Authorization"),
                contentType: request.value(forHTTPHeaderField: "Content-Type"),
                body: bodyData
            ))
            if let code = Stub.failWith {
                client?.urlProtocol(self, didFailWithError: URLError(code))
                return
            }
            let (status, data) = Stub.handler?(request, bodyData) ?? (500, Data())
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static func readBody(from request: URLRequest) -> Data? {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }
    }

    private func resetStub() {
        Stub.handler = nil
        Stub.failWith = nil
        Stub.requests = []
    }

    private func bridgeClient(transport: Transport = .https, pin: String? = Self.pin, token: String? = "device.secret") -> BridgeClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return BridgeClient(
            endpoint: BridgeEndpoint(host: "127.0.0.1", port: 47821, transport: transport, spkiSha256: pin),
            token: token,
            session: URLSession(configuration: config)
        )
    }

    private func relayDevClient(url: String = "http://127.0.0.1:47899", optIn: Bool = true) -> RelayDevClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return RelayDevClient(
            endpoint: RelayDevEndpoint(baseURL: URL(string: url)!, developmentOptIn: optIn),
            session: URLSession(configuration: config)
        )
    }

    @Test func relayDevDisabledByDefaultAndRejectsNonLoopbackOrDirtyURLs() async {
        resetStub()
        let disabledDefault = RelayDevEndpoint(baseURL: URL(string: "http://127.0.0.1:47899")!)
        #expect(disabledDefault.developmentOptIn == false)
        #expect(await RelayDevClient(endpoint: disabledDefault).registrationChallenge() == .invalidRequest(.developmentOptInDisabled))

        let invalidURLs = [
            "http://localhost:47899",
            "http://relay.example:47899",
            "http://127.1:47899",
            "http://2130706433:47899",
            "http://0x7f000001:47899",
            "http://[::1]:47899",
            "https://127.0.0.1:47899",
            "http://user@127.0.0.1:47899",
            "http://user:pass@127.0.0.1:47899",
            "http://127.0.0.1:47899?foo=bar",
            "http://127.0.0.1:47899#frag",
            "http://127.0.0.1:47899/sub",
            "http://127.0.0.1"
        ]
        for raw in invalidURLs {
            let client = relayDevClient(url: raw, optIn: true)
            #expect(await client.registrationChallenge() == .invalidRequest(.nonLoopbackOrInvalidURL))
        }
        #expect(Stub.requests.isEmpty)
    }

    @Test func relayDevDelegateRefusesRedirects() async {
        let session = RelayDevClient.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let delegate = session.delegate as? URLSessionTaskDelegate
        #expect(delegate != nil)

        let dummyTask = session.dataTask(with: URL(string: "http://127.0.0.1:1/v1/registration/challenge")!)
        let redirectResponse = HTTPURLResponse(url: URL(string: "http://127.0.0.1:1")!, statusCode: 307, httpVersion: nil, headerFields: ["Location": "http://127.0.0.1:2"])!
        let nextRequest = URLRequest(url: URL(string: "http://127.0.0.1:2")!)

        let allowedRedirect = await withCheckedContinuation { continuation in
            delegate?.urlSession?(session, task: dummyTask, willPerformHTTPRedirection: redirectResponse, newRequest: nextRequest) { req in
                continuation.resume(returning: req)
            }
        }
        #expect(allowedRedirect == nil)
    }

    @Test func relayDevNeverSendsBearerAndValidatesStrictWirePayloads() async {
        resetStub()
        Stub.handler = { req, _ in
            switch req.url?.path {
            case "/v1/registration/challenge":
                return (201, Data(#"{"challenge":"\#(Self.challenge)"}"#.utf8))
            case "/v1/registration":
                return (201, Data(#"{"registered":true}"#.utf8))
            case "/v1/binding/challenge":
                return (201, Data(#"{"challenge":"\#(Self.challenge)","bindingId":"\#(Self.bindingID)"}"#.utf8))
            case "/v1/binding":
                return (201, Data(#"{"bindingId":"\#(Self.bindingID)","created":true}"#.utf8))
            default:
                return (404, Data())
            }
        }

        let client = relayDevClient()
        #expect(await client.registrationChallenge() == .challenge(Self.challenge))
        #expect(await client.register(challenge: Self.challenge, keyId: Self.keyID, attestation: Self.attestation) == .registered)
        #expect(await client.bindingChallenge(keyId: Self.keyID) == .issued(challenge: Self.challenge, bindingId: Self.bindingID))
        #expect(await client.createBinding(
            keyId: Self.keyID,
            challenge: Self.challenge,
            bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey,
            token: Self.tokenHex,
            assertion: Self.assertion,
            bridgeProof: Self.bridgeProof
        ) == .created(bindingId: Self.bindingID))

        #expect(Stub.requests.count == 4)
        #expect(Stub.requests.allSatisfy { $0.auth == nil })
        #expect(Stub.requests[0].body == nil || Stub.requests[0].body?.isEmpty == true)
    }

    @Test func relayDevClassifiesDefiniteVsAmbiguousCreateBindingFailures() async {
        resetStub()
        let client = relayDevClient()

        Stub.handler = { _, _ in (400, Data(#"{"error":"request_invalid"}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .definiteFailure(.badRequest("request_invalid")))

        Stub.handler = { _, _ in (401, Data(#"{"error":"proof_rejected"}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .definiteFailure(.unauthorized("proof_rejected")))

        Stub.handler = { _, _ in (409, Data(#"{"error":"binding_already_exists"}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .definiteFailure(.conflict("binding_already_exists")))

        Stub.handler = { _, _ in (415, Data(#"{"error":"unsupported_media_type"}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .definiteFailure(.unsupportedMediaType("unsupported_media_type")))

        Stub.handler = { _, _ in (503, Data(#"{"error":"service_unavailable"}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .ambiguousFailure(.httpStatus(503, "service_unavailable")))

        Stub.handler = { _, _ in (201, Data(#"{"bindingId":"\#(Self.otherBindingID)","created":true}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .ambiguousFailure(.invalidResponse))

        Stub.handler = { _, _ in (201, Data(#"{"bindingId":"\#(Self.bindingID)","created":false}"#.utf8)) }
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .ambiguousFailure(.invalidResponse))

        Stub.failWith = .timedOut
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex, assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .ambiguousFailure(.network(.timeout)))
    }

    @Test func bridgeBindingProofValidatesPinBearerPublicKeyMatchAndStatus() async {
        resetStub()
        let req = RelayBindingProofRequest(
            keyId: Self.keyID,
            challenge: Self.challenge,
            bindingId: Self.bindingID,
            token: Self.tokenHex,
            expectedBridgePublicKey: Self.bridgePublicKey
        )

        #expect(await bridgeClient(transport: .http).relayBindingProof(req) == .invalidRequest(.insecureTransport))
        #expect(await bridgeClient(pin: nil).relayBindingProof(req) == .invalidRequest(.missingSPKI))
        #expect(await bridgeClient(token: nil).relayBindingProof(req) == .invalidRequest(.missingBearer))
        #expect(Stub.requests.isEmpty)

        Stub.handler = { _, _ in (200, Data(#"{"bridgePublicKey":"\#(Self.bridgePublicKey)","bridgeProof":"\#(Self.bridgeProof)"}"#.utf8)) }
        #expect(await bridgeClient().relayBindingProof(req) == .available(RelayBindingProof(bridgePublicKey: Self.bridgePublicKey, bridgeProof: Self.bridgeProof)))

        Stub.handler = { _, _ in (200, Data(#"{"bridgePublicKey":"\#(Self.otherBridgePublicKey)","bridgeProof":"\#(Self.bridgeProof)"}"#.utf8)) }
        #expect(await bridgeClient().relayBindingProof(req) == .publicKeyMismatch)

        Stub.handler = { _, _ in (401, Data(#"{"error":"unauthorized"}"#.utf8)) }
        #expect(await bridgeClient().relayBindingProof(req) == .unauthorized)

        Stub.handler = { _, _ in (409, Data(#"{"error":"binding_conflict"}"#.utf8)) }
        #expect(await bridgeClient().relayBindingProof(req) == .bindingConflict)

        Stub.handler = { _, _ in (404, Data(#"{"error":"not_found"}"#.utf8)) }
        #expect(await bridgeClient().relayBindingProof(req) == .unsupported)
    }

    @Test func domainSeparatedMessagesAndHashesMatchServerSpec() {
        let rawChallenge = Data(repeating: 0x11, count: 32)
        let regHash = RelayBindingCrypto.registrationClientDataHash(rawChallenge: rawChallenge)
        #expect(regHash == Data(SHA256.hash(data: rawChallenge)))

        let keyID = Data(repeating: 0x22, count: 32)
        let bindingID = Data(repeating: 0x33, count: 16)
        let bridgeKey = Data(repeating: 0x44, count: 32)
        let token = Data(repeating: 0x55, count: 32)

        let attestMsg = RelayBindingCrypto.bindingMessage(
            profile: RelayBindingCrypto.bindingAttestationProfile,
            appID: "TEAM123.com.example.app",
            keyID: keyID,
            challenge: rawChallenge,
            bindingID: bindingID,
            bridgePublicKey: bridgeKey,
            token: token
        )
        let bridgeMsg = RelayBindingCrypto.bridgeBindingMessage(
            appID: "TEAM123.com.example.app",
            keyID: keyID,
            challenge: rawChallenge,
            bindingID: bindingID,
            bridgePublicKey: bridgeKey,
            token: token
        )
        #expect(attestMsg != nil)
        #expect(bridgeMsg != nil)
        #expect(attestMsg != bridgeMsg)
        #expect(attestMsg!.starts(with: Data("palmhelm-appattest-dev-binding-v1\nTEAM123.com.example.app\ndevelopment\ncreate\n".utf8)))
        #expect(bridgeMsg!.starts(with: Data("palmhelm-bridge-dev-binding-v1\nTEAM123.com.example.app\ndevelopment\ncreate\n".utf8)))
        #expect(RelayBindingCrypto.appAttestBindingClientDataHash(
            appID: "TEAM123.com.example.app",
            keyID: keyID,
            challenge: rawChallenge,
            bindingID: bindingID,
            bridgePublicKey: bridgeKey,
            token: token
        ) == Data(SHA256.hash(data: attestMsg!)))

        let expectedEnrollmentPreimage = Data("palmhelm-relay-dev-permit-v1\n".utf8) + keyID + bridgeKey + token
        let expectedEnrollmentHex = Data(SHA256.hash(data: expectedEnrollmentPreimage)).map { String(format: "%02x", $0) }.joined()
        #expect(RelayBindingWire.enrollmentFingerprint(
            keyId: keyID.base64EncodedString(),
            bridgePublicKey: bridgeKey.base64EncodedString(),
            token: token.map { String(format: "%02x", $0) }.joined()
        ) == expectedEnrollmentHex)
        #expect(RelayBindingWire.enrollmentFingerprint(keyId: "bad", bridgePublicKey: bridgeKey.base64EncodedString(), token: Self.tokenHex) == nil)
    }

    @Test func preconfiguredHTTPSOriginValidationRejectsDirtyInputs() {
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: "http://relay-dev.example") == nil)
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://user:pass@relay-dev.example") == nil)
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://relay-dev.example/v1") == nil)
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://relay-dev.example?x=1") == nil)
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://relay-dev.example#frag") == nil)
        #expect(RelayDevEndpoint(preconfiguredHTTPSOrigin: " https://relay-dev.example") == nil)

        let disabled = RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://relay-dev.example:8443/", developmentOptIn: false)
        #expect(disabled != nil)
        #expect(disabled?.baseURL.absoluteString == "https://relay-dev.example:8443")
        if case .failure(.developmentOptInDisabled) = RelayDevClient.validatedBaseURL(disabled!) {} else {
            Issue.record("expected developmentOptInDisabled")
        }

        let enabled = RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://relay-dev.example", developmentOptIn: true)!
        if case .success(let url) = RelayDevClient.validatedBaseURL(enabled) {
            #expect(url.absoluteString == "https://relay-dev.example")
        } else {
            Issue.record("expected valid preconfigured HTTPS URL")
        }
    }

    @Test func preconfiguredHTTPSRealURLSessionRejectsUntrustedWrongHostAndRedirectsWithoutSendingBearer() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kit-https-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let certPath = tempDir.appendingPathComponent("cert.pem").path
        let keyPath = tempDir.appendingPathComponent("key.pem").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        gen.arguments = [
            "req", "-x509", "-newkey", "rsa:2048",
            "-keyout", keyPath, "-out", certPath, "-days", "1", "-nodes",
            "-subj", "/CN=127.0.0.1",
            "-addext", "subjectAltName=IP:127.0.0.1",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "extendedKeyUsage=serverAuth"
        ]
        try gen.run()
        gen.waitUntilExit()
        #expect(gen.terminationStatus == 0)

        let portFile = tempDir.appendingPathComponent("port.txt").path
        let authLogFile = tempDir.appendingPathComponent("auth.txt").path
        let pyScript = """
        import http.server, ssl, sys, pathlib
        port_file, auth_file, cert_file, key_file = sys.argv[1:5]
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                auth = self.headers.get("Authorization", "")
                with open(auth_file, "a") as f:
                    f.write(auth + "\\n")
                if self.path == "/v1/binding/challenge":
                    self.send_response(302)
                    self.send_header("Location", "https://evil.example/steal")
                    self.end_headers()
                    return
                body = b'{"challenge":"\(Self.challenge)"}'
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def log_message(self, *args): pass
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
        pathlib.Path(port_file).write_text(str(srv.server_address[1]))
        srv.serve_forever()
        """
        let srv = Process()
        srv.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        srv.arguments = ["-c", pyScript, portFile, authLogFile, certPath, keyPath]
        try srv.run()
        defer { srv.terminate(); srv.waitUntilExit() }

        var port: Int?
        for _ in 0..<50 {
            if let text = try? String(contentsOfFile: portFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let p = Int(text) {
                port = p
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let serverPort = try #require(port)

        // 1. Default system SecTrustEvaluateWithError must reject untrusted self-signed cert
        let untrustedEndpoint = RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://127.0.0.1:\(serverPort)", developmentOptIn: true)!
        let untrustedClient = RelayDevClient(endpoint: untrustedEndpoint)
        if case .failure(.network) = await untrustedClient.registrationChallenge() {} else {
            Issue.record("expected untrusted self-signed HTTPS cert to be rejected by system trust")
        }

        // 2. Controlled trust evaluator: trusts only this test's leaf cert for 127.0.0.1 (no system trust store mutation),
        //    refuses redirect, and never sends Authorization
        nonisolated(unsafe) var evalCalls = 0
        let controlledSession = RelayDevClient.makeSession(endpoint: untrustedEndpoint) { trust, host in
            evalCalls += 1
            guard host == "127.0.0.1",
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first else { return false }
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess else {
                return false
            }
            var cfErr: CFError?
            let ok = SecTrustEvaluateWithError(trust, &cfErr)
            if !ok {
                Issue.record("controlledSecTrust error: \(String(describing: cfErr))")
            }
            return ok
        }
        let controlledClient = RelayDevClient(endpoint: untrustedEndpoint, session: controlledSession)
        let regOut = await controlledClient.registrationChallenge()
        #expect(evalCalls > 0)
        #expect(regOut == .challenge(Self.challenge), "got \(regOut)")
        let redirOut = await controlledClient.bindingChallenge(keyId: Self.keyID)
        if case .failure(.httpStatus(302, nil)) = redirOut {} else {
            Issue.record("expected redirect to be refused and surfaced as 302, got \(redirOut)")
        }

        // 3. Mismatched host in delegate must cancel even if evaluator would return true
        let wrongHostEndpoint = RelayDevEndpoint(preconfiguredHTTPSOrigin: "https://wrong.example:\(serverPort)", developmentOptIn: true)!
        let wrongHostSession = RelayDevClient.makeSession(endpoint: wrongHostEndpoint) { _, _ in true }
        let wrongHostReq = URLRequest(url: URL(string: "https://127.0.0.1:\(serverPort)/v1/registration/challenge")!)
        do {
            _ = try await wrongHostSession.data(for: wrongHostReq)
            Issue.record("expected mismatched host challenge to be cancelled")
        } catch {
            // Expected cancellation of auth challenge
        }

        let authLines = (try? String(contentsOfFile: authLogFile, encoding: .utf8)) ?? ""
        #expect(authLines.split(separator: "\n", omittingEmptySubsequences: false).allSatisfy { $0.isEmpty })
    }

    @Test func productionCryptoVectorsMatchH12AndBridgeH15AuthoritativeTranscripts() {
        let appID = "A1B2C3D4E5.com.example.app"
        let keyIDData = Data(repeating: 0x11, count: 32)
        let challengeData = Data(repeating: 0x22, count: 32)
        let bindingIDData = Data(repeating: 0x33, count: 16)
        let bridgePubData = Data(repeating: 0x44, count: 32)
        let tokenData = Data(repeating: 0xab, count: 32)

        // Enrollment fingerprint differs between Dev and Prod and matches h12 palmhelm-relay-prod-permit-v1\n.
        let devEnroll = RelayBindingCrypto.enrollmentFingerprintHex(environment: .development, keyID: keyIDData, bridgePublicKey: bridgePubData, token: tokenData)
        let prodEnroll = RelayBindingCrypto.enrollmentFingerprintHex(environment: .production, keyID: keyIDData, bridgePublicKey: bridgePubData, token: tokenData)
        #expect(devEnroll != nil && prodEnroll != nil && devEnroll != prodEnroll)
        var expectedPreimage = Data("palmhelm-relay-prod-permit-v1\n".utf8)
        expectedPreimage.append(keyIDData)
        expectedPreimage.append(bridgePubData)
        expectedPreimage.append(tokenData)
        let expectedEnrollHex = SHA256.hash(data: expectedPreimage).map { String(format: "%02x", $0) }.joined()
        #expect(prodEnroll == expectedEnrollHex)
        #expect(RelayBindingWire.enrollmentFingerprint(
            environment: .production,
            keyId: keyIDData.base64EncodedString(),
            bridgePublicKey: bridgePubData.base64EncodedString(),
            token: String(repeating: "ab", count: 32)
        ) == expectedEnrollHex)

        // Bridge binding proof transcript matches Bridge internal/relayproof/relayproof.go:234-253.
        let prodBridgeMsg = RelayBindingCrypto.bridgeBindingMessage(
            appID: appID, environment: .production, keyID: keyIDData, challenge: challengeData,
            bindingID: bindingIDData, bridgePublicKey: bridgePubData, token: tokenData
        )
        var expectedBridgeMsg = Data("palmhelm-bridge-prod-binding-v1\n\(appID)\nproduction\ncreate\n".utf8)
        expectedBridgeMsg.append(keyIDData)
        expectedBridgeMsg.append(challengeData)
        expectedBridgeMsg.append(bindingIDData)
        expectedBridgeMsg.append(bridgePubData)
        expectedBridgeMsg.append(tokenData)
        #expect(prodBridgeMsg == expectedBridgeMsg)
        #expect(prodBridgeMsg != RelayBindingCrypto.bridgeBindingMessage(
            appID: appID, environment: .development, keyID: keyIDData, challenge: challengeData,
            bindingID: bindingIDData, bridgePublicKey: bridgePubData, token: tokenData
        ))

        // App Attest binding clientDataHash matches h12 palmhelm-appattest-prod-binding-v1\n.
        let prodAttestHash = RelayBindingCrypto.appAttestBindingClientDataHash(
            appID: appID, environment: .production, keyID: keyIDData, challenge: challengeData,
            bindingID: bindingIDData, bridgePublicKey: bridgePubData, token: tokenData
        )
        var expectedAttestMsg = Data("palmhelm-appattest-prod-binding-v1\n\(appID)\nproduction\ncreate\n".utf8)
        expectedAttestMsg.append(keyIDData)
        expectedAttestMsg.append(challengeData)
        expectedAttestMsg.append(bindingIDData)
        expectedAttestMsg.append(bridgePubData)
        expectedAttestMsg.append(tokenData)
        #expect(prodAttestHash == Data(SHA256.hash(data: expectedAttestMsg)))
    }

    @Test func productionEndpointValidationAndClientWireFlow() async {
        // Canonical DNS hosts (including :8443) accepted.
        let ep1 = RelayProductionEndpoint(preconfiguredHTTPSOrigin: "https://relay.example.com")
        #expect(ep1?.expectedOrigin == "https://relay.example.com")
        let ep2 = RelayProductionEndpoint(preconfiguredHTTPSOrigin: "https://relay.example.com:8443/")
        #expect(ep2?.expectedOrigin == "https://relay.example.com:8443")

        // IP literals, localhost, plaintext, userinfo, query, fragment, extra path rejected.
        for bad in [
            "http://relay.example.com",
            "https://127.0.0.1:8443",
            "https://[::1]:8443",
            "https://localhost:8443",
            "https://sub.localhost",
            "https://user@relay.example.com",
            "https://relay.example.com?x=1",
            "https://relay.example.com#frag",
            "https://relay.example.com/v1/relay"
        ] {
            #expect(RelayProductionEndpoint(preconfiguredHTTPSOrigin: bad) == nil, "accepted invalid prod origin \(bad)")
        }

        // Stubbed full registration/binding flow via RelayProductionClient.
        let endpoint = try! #require(ep2)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let session = URLSession(configuration: config)
        let client = RelayProductionClient(endpoint: endpoint, session: session)

        Stub.requests = []
        Stub.failWith = nil
        Stub.handler = { req, _ in
            switch req.url?.path {
            case "/v1/registration/challenge":
                return (201, Data(#"{"challenge":"\#(Self.challenge)"}"#.utf8))
            case "/v1/registration":
                return (201, Data(#"{"registered":true}"#.utf8))
            case "/v1/binding/challenge":
                return (201, Data(#"{"challenge":"\#(Self.challenge)","bindingId":"\#(Self.bindingID)"}"#.utf8))
            case "/v1/binding":
                return (201, Data(#"{"bindingId":"\#(Self.bindingID)","created":true}"#.utf8))
            default:
                return (404, Data())
            }
        }

        #expect(await client.registrationChallenge() == .challenge(Self.challenge))
        #expect(await client.register(challenge: Self.challenge, keyId: Self.keyID, attestation: Self.attestation) == .registered)
        #expect(await client.bindingChallenge(keyId: Self.keyID) == .issued(challenge: Self.challenge, bindingId: Self.bindingID))
        #expect(await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex,
            assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) == .created(bindingId: Self.bindingID))

        // Definite failure (409) vs ambiguous failure (503).
        Stub.handler = { _, _ in (409, Data(#"{"error":"binding_conflict"}"#.utf8)) }
        if case .definiteFailure(.conflict("binding_conflict")) = await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex,
            assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) {} else {
            Issue.record("expected definiteFailure(.conflict)")
        }

        Stub.handler = { _, _ in (503, Data()) }
        if case .ambiguousFailure(.httpStatus(503, nil)) = await client.createBinding(
            keyId: Self.keyID, challenge: Self.challenge, bindingId: Self.bindingID,
            bridgePublicKey: Self.bridgePublicKey, token: Self.tokenHex,
            assertion: Self.assertion, bridgeProof: Self.bridgeProof
        ) {} else {
            Issue.record("expected ambiguousFailure(.httpStatus(503))")
        }

        // Verify RelayProductionClient.makeSession uses directConfiguration (no cache, no proxies).
        let prodSession = RelayProductionClient.makeSession(endpoint: endpoint) { _, _ in true }
        #expect(prodSession.configuration.urlCache == nil)
        #expect(prodSession.configuration.proxyConfigurations.isEmpty)
        #expect(prodSession.configuration.connectionProxyDictionary?.isEmpty == true)
    }

    @Test func productionRealURLSessionTLSVerificationAndRedirectRefusal() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kit-prod-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let certPath = tempDir.appendingPathComponent("cert.pem").path
        let derPath = tempDir.appendingPathComponent("cert.der").path
        let keyPath = tempDir.appendingPathComponent("key.pem").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        gen.arguments = [
            "req", "-x509", "-newkey", "rsa:2048",
            "-keyout", keyPath, "-out", certPath, "-days", "1", "-nodes",
            "-subj", "/CN=relay-prod.test",
            "-addext", "subjectAltName=DNS:relay-prod.test",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "extendedKeyUsage=serverAuth"
        ]
        try gen.run()
        gen.waitUntilExit()
        #expect(gen.terminationStatus == 0)

        let toDER = Process()
        toDER.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        toDER.arguments = ["x509", "-in", certPath, "-outform", "DER", "-out", derPath]
        try toDER.run()
        toDER.waitUntilExit()
        #expect(toDER.terminationStatus == 0)

        let leafDER = try Data(contentsOf: URL(fileURLWithPath: derPath))
        let leafCert = try #require(SecCertificateCreateWithData(nil, leafDER as CFData))

        let portsFile = tempDir.appendingPathComponent("ports.txt").path
        let reqLogFile = tempDir.appendingPathComponent("requests.log").path
        let pyScript = """
        import http.server, socket, ssl, sys, threading, pathlib, select
        ports_file, req_file, cert_file, key_file = sys.argv[1:5]

        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                auth = self.headers.get("Authorization", "")
                with open(req_file, "a") as f:
                    f.write(f"{self.path}|{auth}\\n")
                if self.path == "/v1/binding/challenge":
                    self.send_response(302)
                    self.send_header("Location", "https://evil.example/steal")
                    self.end_headers()
                    return
                body = b'{"challenge":"\(Self.challenge)"}'
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def log_message(self, *args): pass

        tls_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
        tls_srv.socket = ctx.wrap_socket(tls_srv.socket, server_side=True)
        tls_port = tls_srv.server_address[1]

        # Test-only loopback CONNECT tunnel fixed exclusively to relay-prod.test:<tls_port> -> 127.0.0.1:<tls_port>
        expected_target = f"relay-prod.test:{tls_port}"
        tunnel_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        tunnel_sock.bind(("127.0.0.1", 0))
        tunnel_sock.listen(16)
        tunnel_port = tunnel_sock.getsockname()[1]

        def pipe(a, b):
            try:
                while True:
                    r, _, _ = select.select([a, b], [], [], 10)
                    if not r:
                        break
                    for s in r:
                        data = s.recv(4096)
                        if not data:
                            return
                        (b if s is a else a).sendall(data)
            except Exception:
                pass
            finally:
                for s in (a, b):
                    try: s.close()
                    except Exception: pass

        def handle_tunnel(conn):
            try:
                buf = b""
                while b"\\r\\n\\r\\n" not in buf and len(buf) < 4096:
                    chunk = conn.recv(1024)
                    if not chunk:
                        conn.close()
                        return
                    buf += chunk
                first_line = buf.split(b"\\r\\n", 1)[0].decode("ascii", "ignore")
                parts = first_line.split()
                if len(parts) < 2 or parts[0] != "CONNECT" or parts[1].lower() != expected_target:
                    conn.sendall(b"HTTP/1.1 403 Forbidden\\r\\n\\r\\n")
                    conn.close()
                    return
                upstream = socket.create_connection(("127.0.0.1", tls_port), timeout=5)
                conn.sendall(b"HTTP/1.1 200 Connection Established\\r\\n\\r\\n")
                pipe(conn, upstream)
            except Exception:
                try: conn.close()
                except Exception: pass

        def serve_tunnel():
            while True:
                c, _ = tunnel_sock.accept()
                threading.Thread(target=handle_tunnel, args=(c,), daemon=True).start()

        threading.Thread(target=tls_srv.serve_forever, daemon=True).start()
        threading.Thread(target=serve_tunnel, daemon=True).start()
        pathlib.Path(ports_file).write_text(f"{tls_port},{tunnel_port}")
        threading.Event().wait()
        """

        let srv = Process()
        srv.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        srv.arguments = ["-c", pyScript, portsFile, reqLogFile, certPath, keyPath]
        try srv.run()
        defer { srv.terminate(); srv.waitUntilExit() }

        var ports: (Int, Int)?
        for _ in 0..<50 {
            if let text = try? String(contentsOfFile: portsFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
                let parts = text.split(separator: ",").compactMap { Int($0) }
                if parts.count == 2 {
                    ports = (parts[0], parts[1])
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let (tlsPort, tunnelPort) = try #require(ports)
        let endpoint = try #require(RelayProductionEndpoint(preconfiguredHTTPSOrigin: "https://relay-prod.test:\(tlsPort)"))

        // 1. Public initializer verification: direct no-proxy configuration & system trust rejects the actual self-signed leaf.
        let publicClient = RelayProductionClient(endpoint: endpoint)
        #expect(publicClient.endpoint.expectedOrigin == "https://relay-prod.test:\(tlsPort)")
        let publicSession = RelayProductionClient.makeSession(endpoint: endpoint)
        #expect(publicSession.configuration.proxyConfigurations.isEmpty)
        #expect(publicSession.configuration.connectionProxyDictionary?.isEmpty == true)
        var rawTrust: SecTrust?
        #expect(SecTrustCreateWithCertificates([leafCert] as CFArray, SecPolicyCreateSSL(true, "relay-prod.test" as CFString), &rawTrust) == errSecSuccess)
        if let rawTrust {
            #expect(SecTrustEvaluateWithError(rawTrust, nil) == false)
        }

        // Helper to build a test-only URLSession routed exclusively through the local loopback CONNECT tunnel,
        // reusing RelayProductionClient.makeSession(...).delegate so the exact production delegate is exercised.
        func makeTunneledSession(endpoint: RelayProductionEndpoint, evaluateTrust: (@Sendable (SecTrust, String) -> Bool)? = nil) -> URLSession {
            let cfg = BridgeClient.directConfiguration()
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: true,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: tunnelPort,
                "HTTPSEnable": true,
                "HTTPSProxy": "127.0.0.1",
                "HTTPSPort": tunnelPort
            ]
            let prodSession = evaluateTrust.map { RelayProductionClient.makeSession(endpoint: endpoint, evaluateTrust: $0) }
                ?? RelayProductionClient.makeSession(endpoint: endpoint)
            return URLSession(configuration: cfg, delegate: prodSession.delegate, delegateQueue: nil)
        }

        // 2. Real TLS handshake with system trust must invoke SecTrust evaluation, return false, cancel the challenge, and hit 0 HTTP requests.
        nonisolated(unsafe) var untrustedEvalCalls = 0
        nonisolated(unsafe) var untrustedEvalResult = true
        let untrustedSession = makeTunneledSession(endpoint: endpoint) { trust, host in
            untrustedEvalCalls += 1
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(trust, policy) == errSecSuccess else {
                untrustedEvalResult = false
                return false
            }
            untrustedEvalResult = SecTrustEvaluateWithError(trust, nil)
            return untrustedEvalResult
        }
        let untrustedClient = RelayProductionClient(endpoint: endpoint, session: untrustedSession)
        let untrustedOut = await untrustedClient.registrationChallenge()
        #expect(untrustedEvalCalls > 0)
        #expect(untrustedEvalResult == false)
        #expect(untrustedOut == .failure(.network(.cancelled)), "expected .failure(.network(.cancelled)) from cancelled challenge, got \(untrustedOut)")
        let logAfterUntrusted = (try? String(contentsOfFile: reqLogFile, encoding: .utf8)) ?? ""
        #expect(logAfterUntrusted.isEmpty, "untrusted TLS reached HTTP handler: \(logAfterUntrusted)")

        // 3. Controlled leaf-anchor trust succeeds for registrationChallenge (201) and refuses 302 redirect.
        nonisolated(unsafe) var evalCalls = 0
        let controlledSession = makeTunneledSession(endpoint: endpoint) { trust, host in
            evalCalls += 1
            guard host == "relay-prod.test",
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first else { return false }
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess else {
                return false
            }
            return SecTrustEvaluateWithError(trust, nil)
        }
        let controlledClient = RelayProductionClient(endpoint: endpoint, session: controlledSession)
        let regOut = await controlledClient.registrationChallenge()
        #expect(evalCalls > 0)
        #expect(regOut == .challenge(Self.challenge), "got \(regOut)")

        let redirOut = await controlledClient.bindingChallenge(keyId: Self.keyID)
        #expect(redirOut == .failure(.httpStatus(302, nil)), "expected 302 refusal, got \(redirOut)")

        // 4. Wrong expectedHost and wrong expectedPort on production delegate reject TLS challenge even with permissive evaluator, with 0 extra HTTP hits.
        let wrongHostEndpoint = try #require(RelayProductionEndpoint(preconfiguredHTTPSOrigin: "https://wrong-host.test:\(tlsPort)"))
        let wrongHostSession = makeTunneledSession(endpoint: wrongHostEndpoint) { _, _ in true }
        let wrongHostClient = RelayProductionClient(endpoint: endpoint, session: wrongHostSession)
        let wrongHostOut = await wrongHostClient.registrationChallenge()
        if case .failure(.network) = wrongHostOut {} else {
            Issue.record("expected wrongHost TLS cancellation, got \(wrongHostOut)")
        }

        let wrongPortEndpoint = try #require(RelayProductionEndpoint(preconfiguredHTTPSOrigin: "https://relay-prod.test:\(tlsPort + 1)"))
        let wrongPortSession = makeTunneledSession(endpoint: wrongPortEndpoint) { _, _ in true }
        let wrongPortClient = RelayProductionClient(endpoint: endpoint, session: wrongPortSession)
        let wrongPortOut = await wrongPortClient.registrationChallenge()
        if case .failure(.network) = wrongPortOut {} else {
            Issue.record("expected wrongPort TLS cancellation, got \(wrongPortOut)")
        }

        // Verify server saw only the 2 controlled requests and 0 Authorization headers.
        let reqLines = ((try? String(contentsOfFile: reqLogFile, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .map(String.init)
        #expect(reqLines == [
            "/v1/registration/challenge|",
            "/v1/binding/challenge|"
        ], "unexpected server request log: \(reqLines)")
    }
}
