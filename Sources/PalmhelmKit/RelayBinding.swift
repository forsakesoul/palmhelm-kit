import CryptoKit
import Darwin
import Foundation
import Security

public struct RelayBindingProof: Sendable, Equatable {
    public let bridgePublicKey: String
    public let bridgeProof: String

    public init(bridgePublicKey: String, bridgeProof: String) {
        self.bridgePublicKey = bridgePublicKey
        self.bridgeProof = bridgeProof
    }
}

public struct RelayBindingProofRequest: Sendable, Equatable {
    public let keyId: String
    public let challenge: String
    public let bindingId: String
    public let token: String
    public let expectedBridgePublicKey: String

    public init(keyId: String, challenge: String, bindingId: String, token: String, expectedBridgePublicKey: String) {
        self.keyId = keyId
        self.challenge = challenge
        self.bindingId = bindingId
        self.token = token
        self.expectedBridgePublicKey = expectedBridgePublicKey
    }
}

public enum RelayBindingProofOutcome: Sendable, Equatable {
    case available(RelayBindingProof)
    case unsupported
    case unauthorized
    case bindingConflict
    case publicKeyMismatch
    case invalidResponse
    case invalidRequest(RelayCapabilityRequestError)
    case invalidInput
    case failure(RelayCapabilityFailure)
}

public enum RelayBindingCrypto {
    public static let enrollmentProfile = "palmhelm-relay-dev-permit-v1\n"
    public static let bindingAttestationProfile = "palmhelm-appattest-dev-binding-v1\n"
    public static let bindingProofProfile = "palmhelm-bridge-dev-binding-v1\n"
    public static let productionEnrollmentProfile = "palmhelm-relay-prod-permit-v1\n"
    public static let productionBindingAttestationProfile = "palmhelm-appattest-prod-binding-v1\n"
    public static let productionBindingProofProfile = "palmhelm-bridge-prod-binding-v1\n"

    public static func registrationClientDataHash(rawChallenge: Data) -> Data? {
        guard rawChallenge.count == 32 else { return nil }
        return Data(SHA256.hash(data: rawChallenge))
    }

    public static func bindingMessage(
        profile: String,
        appID: String,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        bindingMessage(
            profile: profile,
            appID: appID,
            environment: .development,
            keyID: keyID,
            challenge: challenge,
            bindingID: bindingID,
            bridgePublicKey: bridgePublicKey,
            token: token
        )
    }

    public static func bindingMessage(
        profile: String,
        appID: String,
        environment: RelayEnvironment,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        guard !profile.isEmpty,
              !appID.isEmpty,
              keyID.count == 32,
              challenge.count == 32,
              bindingID.count == 16,
              bridgePublicKey.count == 32,
              token.count == 32 else { return nil }
        var message = Data()
        message.append(contentsOf: profile.utf8)
        message.append(contentsOf: appID.utf8)
        message.append(0x0a)
        message.append(contentsOf: "\(environment.rawValue)\ncreate\n".utf8)
        message.append(keyID)
        message.append(challenge)
        message.append(bindingID)
        message.append(bridgePublicKey)
        message.append(token)
        return message
    }

    public static func appAttestBindingClientDataHash(
        appID: String,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        appAttestBindingClientDataHash(
            appID: appID,
            environment: .development,
            keyID: keyID,
            challenge: challenge,
            bindingID: bindingID,
            bridgePublicKey: bridgePublicKey,
            token: token
        )
    }

    public static func appAttestBindingClientDataHash(
        appID: String,
        environment: RelayEnvironment,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        let profile = environment == .production ? productionBindingAttestationProfile : bindingAttestationProfile
        guard let message = bindingMessage(
            profile: profile,
            appID: appID,
            environment: environment,
            keyID: keyID,
            challenge: challenge,
            bindingID: bindingID,
            bridgePublicKey: bridgePublicKey,
            token: token
        ) else { return nil }
        return Data(SHA256.hash(data: message))
    }

    public static func bridgeBindingMessage(
        appID: String,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        bridgeBindingMessage(
            appID: appID,
            environment: .development,
            keyID: keyID,
            challenge: challenge,
            bindingID: bindingID,
            bridgePublicKey: bridgePublicKey,
            token: token
        )
    }

    public static func bridgeBindingMessage(
        appID: String,
        environment: RelayEnvironment,
        keyID: Data,
        challenge: Data,
        bindingID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> Data? {
        let profile = environment == .production ? productionBindingProofProfile : bindingProofProfile
        return bindingMessage(
            profile: profile,
            appID: appID,
            environment: environment,
            keyID: keyID,
            challenge: challenge,
            bindingID: bindingID,
            bridgePublicKey: bridgePublicKey,
            token: token
        )
    }

    public static func enrollmentFingerprintHex(keyID: Data, bridgePublicKey: Data, token: Data) -> String? {
        enrollmentFingerprintHex(environment: .development, keyID: keyID, bridgePublicKey: bridgePublicKey, token: token)
    }

    public static func enrollmentFingerprintHex(
        environment: RelayEnvironment,
        keyID: Data,
        bridgePublicKey: Data,
        token: Data
    ) -> String? {
        guard keyID.count == 32, bridgePublicKey.count == 32, token.count == 32 else { return nil }
        let profile = environment == .production ? productionEnrollmentProfile : enrollmentProfile
        var preimage = Data(profile.utf8)
        preimage.append(keyID)
        preimage.append(bridgePublicKey)
        preimage.append(token)
        return SHA256.hash(data: preimage).map { String(format: "%02x", $0) }.joined()
    }
}

public enum RelayBindingWire {
    static let proofPath = BridgeAPI.Path.devicesSelf + "/relay/binding-proof"
    static let maxAttestationBytes = 64 * 1024
    static let maxAssertionBytes = 8 * 1024

    public static func encodeRawURLBase64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decodeRawURLBase64(_ value: String, byteCount: Int) -> Data? {
        guard !value.isEmpty, !value.contains("="), !value.contains("+"), !value.contains("/") else { return nil }
        var standard = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: standard),
              data.count == byteCount,
              encodeRawURLBase64(data) == value else { return nil }
        return data
    }

    public static func decodeCanonicalStandardBase64(_ value: String, byteCount: Int) -> Data? {
        guard let data = Data(base64Encoded: value),
              data.count == byteCount,
              data.base64EncodedString() == value else { return nil }
        return data
    }

    public static func decodeCanonicalStandardBase64(_ value: String, maxBytes: Int) -> Data? {
        guard let data = Data(base64Encoded: value),
              !data.isEmpty,
              data.count <= maxBytes,
              data.base64EncodedString() == value else { return nil }
        return data
    }

    public static func decodeCanonicalHexToken(_ value: String) -> Data? {
        guard value.count == 64 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            let pair = value[index..<next]
            guard pair.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
                  let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    public static func enrollmentFingerprint(keyId: String, bridgePublicKey: String, token: String) -> String? {
        enrollmentFingerprint(environment: .development, keyId: keyId, bridgePublicKey: bridgePublicKey, token: token)
    }

    public static func enrollmentFingerprint(
        environment: RelayEnvironment,
        keyId: String,
        bridgePublicKey: String,
        token: String
    ) -> String? {
        guard let keyIdData = decodeCanonicalStandardBase64(keyId, byteCount: 32),
              let bridgeKeyData = decodeCanonicalStandardBase64(bridgePublicKey, byteCount: 32),
              let tokenData = decodeCanonicalHexToken(token) else {
            return nil
        }
        return RelayBindingCrypto.enrollmentFingerprintHex(
            environment: environment,
            keyID: keyIdData,
            bridgePublicKey: bridgeKeyData,
            token: tokenData
        )
    }

    static func decodeErrorCode(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["error"],
              let code = object["error"] as? String,
              !code.isEmpty else { return nil }
        return code
    }

    static func encodeProofRequest(_ request: RelayBindingProofRequest) -> Data? {
        guard decodeCanonicalStandardBase64(request.keyId, byteCount: 32) != nil,
              decodeRawURLBase64(request.challenge, byteCount: 32) != nil,
              decodeRawURLBase64(request.bindingId, byteCount: 16) != nil,
              decodeCanonicalHexToken(request.token) != nil,
              decodeCanonicalStandardBase64(request.expectedBridgePublicKey, byteCount: 32) != nil else { return nil }
        let payload: [String: String] = [
            "keyId": request.keyId,
            "challenge": request.challenge,
            "bindingId": request.bindingId,
            "token": request.token
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    static func decodeProofResponse(_ data: Data) -> RelayBindingProof? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["bridgePublicKey", "bridgeProof"],
              let publicKey = object["bridgePublicKey"] as? String,
              RelayCapabilityWire.isCanonicalBase64(publicKey, byteCount: 32),
              let proof = object["bridgeProof"] as? String,
              RelayCapabilityWire.isCanonicalBase64(proof, byteCount: 64) else { return nil }
        return RelayBindingProof(bridgePublicKey: publicKey, bridgeProof: proof)
    }
}

public struct RelayDevEndpoint: Sendable, Equatable {
    public enum TransportMode: Sendable, Equatable {
        case loopbackHTTP
        case preconfiguredHTTPS(expectedOrigin: String)
    }

    public let baseURL: URL
    public let developmentOptIn: Bool
    public let mode: TransportMode

    public init(baseURL: URL, developmentOptIn: Bool = false) {
        self.baseURL = baseURL
        self.developmentOptIn = developmentOptIn
        self.mode = .loopbackHTTP
    }

    public init?(preconfiguredHTTPSOrigin origin: String, developmentOptIn: Bool = false) {
        guard let parsed = Self.canonicalHTTPSOrigin(origin) else { return nil }
        self.baseURL = parsed.url
        self.developmentOptIn = developmentOptIn
        self.mode = .preconfiguredHTTPS(expectedOrigin: parsed.origin)
    }

    public static func canonicalHTTPSOrigin(_ raw: String) -> (url: URL, origin: String, host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw,
              !raw.isEmpty,
              let components = URLComponents(string: raw),
              components.scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              components.query == nil,
              components.percentEncodedQuery == nil,
              components.fragment == nil,
              components.percentEncodedFragment == nil,
              components.path.isEmpty || components.path == "/" else {
            return nil
        }
        let port = components.port ?? 443
        guard (1...65535).contains(port) else { return nil }
        var canonical = URLComponents()
        canonical.scheme = "https"
        canonical.host = host
        if let explicitPort = components.port, explicitPort != 443 {
            canonical.port = explicitPort
        }
        guard let url = canonical.url else { return nil }
        let origin = url.absoluteString
        guard raw == origin || raw == origin + "/" else { return nil }
        return (url, origin, host, port)
    }
}

public enum RelayDevValidationError: Error, Sendable, Equatable {
    case developmentOptInDisabled
    case nonLoopbackOrInvalidURL
    case invalidPreconfiguredHTTPSOrigin
}

public enum RelayDevResponseError: Error, Sendable, Equatable {
    case badRequest(String?)
    case unauthorized(String?)
    case conflict(String?)
    case payloadTooLarge(String?)
    case unsupportedMediaType(String?)
    case httpStatus(Int, String?)
    case invalidResponse
    case network(RelayCapabilityFailure)
}

public enum RelayDevChallengeOutcome: Sendable, Equatable {
    case challenge(String)
    case invalidRequest(RelayDevValidationError)
    case failure(RelayDevResponseError)
}

public enum RelayDevRegisterOutcome: Sendable, Equatable {
    case registered
    case invalidRequest(RelayDevValidationError)
    case invalidInput
    case failure(RelayDevResponseError)
}

public enum RelayDevBindingChallengeOutcome: Sendable, Equatable {
    case issued(challenge: String, bindingId: String)
    case invalidRequest(RelayDevValidationError)
    case invalidInput
    case failure(RelayDevResponseError)
}

public enum RelayDevCreateBindingOutcome: Sendable, Equatable {
    case created(bindingId: String)
    case invalidRequest(RelayDevValidationError)
    case invalidInput
    case definiteFailure(RelayDevResponseError)
    case ambiguousFailure(RelayDevResponseError)
}

private final class RelayDevSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    typealias TrustEvaluator = @Sendable (SecTrust, String) -> Bool

    private let expectedHost: String?
    private let expectedPort: Int?
    private let evaluateTrust: TrustEvaluator

    init(expectedHost: String? = nil, expectedPort: Int? = nil, evaluateTrust: @escaping TrustEvaluator = RelayDevSessionDelegate.evaluateSystemTrust) {
        self.expectedHost = expectedHost?.lowercased()
        self.expectedPort = expectedPort
        self.evaluateTrust = evaluateTrust
    }

    static func evaluateSystemTrust(_ trust: SecTrust, expectedHost: String) -> Bool {
        let policy = SecPolicyCreateSSL(true, expectedHost as CFString)
        guard SecTrustSetPolicies(trust, policy) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    private func handleChallenge(_ challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let expectedHost, let expectedPort,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host.lowercased() == expectedHost,
              challenge.protectionSpace.port == expectedPort,
              let trust = challenge.protectionSpace.serverTrust,
              evaluateTrust(trust, expectedHost) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    @objc func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    @objc func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    @objc func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 正式 Production 中转客户端仅接受管理员预置的规范 HTTPS DNS 域名（含可选端口如 `:8443`），
/// 始终启用系统根证书校验、禁用代理与重定向，不开放自定义 URLSession 或信任绕过注入。
public struct RelayProductionEndpoint: Sendable, Equatable {
    public let baseURL: URL
    public let expectedOrigin: String
    let host: String
    let port: Int

    public init?(preconfiguredHTTPSOrigin origin: String) {
        guard let parsed = RelayDevEndpoint.canonicalHTTPSOrigin(origin),
              !Self.isDisallowedHost(parsed.host) else {
            return nil
        }
        self.baseURL = parsed.url
        self.expectedOrigin = parsed.origin
        self.host = parsed.host
        self.port = parsed.port
    }

    static func isDisallowedHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") {
            return true
        }
        let unbracketed = (host.hasPrefix("[") && host.hasSuffix("]"))
            ? String(host.dropFirst().dropLast())
            : host
        var addr4 = in_addr()
        var addr6 = in6_addr()
        return inet_pton(AF_INET, unbracketed, &addr4) == 1 || inet_pton(AF_INET6, unbracketed, &addr6) == 1
    }
}

public final class RelayProductionClient: Sendable {
    public let endpoint: RelayProductionEndpoint
    private let session: URLSession
    private let timeout: TimeInterval

    public init(endpoint: RelayProductionEndpoint, timeout: TimeInterval = BridgeAPI.Deadline.request) {
        self.endpoint = endpoint
        self.session = Self.makeSession(endpoint: endpoint)
        self.timeout = timeout
    }

    init(endpoint: RelayProductionEndpoint, session: URLSession, timeout: TimeInterval = BridgeAPI.Deadline.request) {
        self.endpoint = endpoint
        self.session = session
        self.timeout = timeout
    }

    static func makeSession(
        endpoint: RelayProductionEndpoint,
        evaluateTrust: @escaping @Sendable (SecTrust, String) -> Bool = RelayDevSessionDelegate.evaluateSystemTrust
    ) -> URLSession {
        let delegate = RelayDevSessionDelegate(expectedHost: endpoint.host, expectedPort: endpoint.port, evaluateTrust: evaluateTrust)
        return URLSession(configuration: BridgeClient.directConfiguration(), delegate: delegate, delegateQueue: nil)
    }

    public func registrationChallenge() async -> RelayDevChallengeOutcome {
        await RelayDevClient.executeRegistrationChallenge(baseURL: endpoint.baseURL, session: session, timeout: timeout)
    }

    public func register(challenge: String, keyId: String, attestation: Data) async -> RelayDevRegisterOutcome {
        await RelayDevClient.executeRegister(baseURL: endpoint.baseURL, session: session, timeout: timeout, challenge: challenge, keyId: keyId, attestation: attestation)
    }

    public func bindingChallenge(keyId: String) async -> RelayDevBindingChallengeOutcome {
        await RelayDevClient.executeBindingChallenge(baseURL: endpoint.baseURL, session: session, timeout: timeout, keyId: keyId)
    }

    public func createBinding(
        keyId: String,
        challenge: String,
        bindingId: String,
        bridgePublicKey: String,
        token: String,
        assertion: Data,
        bridgeProof: String
    ) async -> RelayDevCreateBindingOutcome {
        await RelayDevClient.executeCreateBinding(
            baseURL: endpoint.baseURL,
            session: session,
            timeout: timeout,
            keyId: keyId,
            challenge: challenge,
            bindingId: bindingId,
            bridgePublicKey: bridgePublicKey,
            token: token,
            assertion: assertion,
            bridgeProof: bridgeProof
        )
    }
}

public final class RelayDevClient: Sendable {
    public let endpoint: RelayDevEndpoint
    private let session: URLSession
    private let timeout: TimeInterval

    public init(endpoint: RelayDevEndpoint, session: URLSession? = nil, timeout: TimeInterval = BridgeAPI.Deadline.request) {
        self.endpoint = endpoint
        self.session = session ?? Self.makeSession(endpoint: endpoint)
        self.timeout = timeout
    }

    static func makeSession(
        endpoint: RelayDevEndpoint = RelayDevEndpoint(baseURL: URL(string: "http://127.0.0.1:1")!),
        evaluateTrust: @escaping @Sendable (SecTrust, String) -> Bool = RelayDevSessionDelegate.evaluateSystemTrust
    ) -> URLSession {
        let delegate: RelayDevSessionDelegate
        switch endpoint.mode {
        case .loopbackHTTP:
            delegate = RelayDevSessionDelegate()
        case .preconfiguredHTTPS(let expectedOrigin):
            if let parsed = RelayDevEndpoint.canonicalHTTPSOrigin(expectedOrigin) {
                delegate = RelayDevSessionDelegate(expectedHost: parsed.host, expectedPort: parsed.port, evaluateTrust: evaluateTrust)
            } else {
                delegate = RelayDevSessionDelegate()
            }
        }
        return URLSession(configuration: BridgeClient.directConfiguration(), delegate: delegate, delegateQueue: nil)
    }

    public static func validatedBaseURL(_ endpoint: RelayDevEndpoint) -> Result<URL, RelayDevValidationError> {
        switch endpoint.mode {
        case .loopbackHTTP:
            return validatedLoopbackBaseURL(endpoint)
        case .preconfiguredHTTPS(let expectedOrigin):
            guard endpoint.developmentOptIn else { return .failure(.developmentOptInDisabled) }
            guard let parsed = RelayDevEndpoint.canonicalHTTPSOrigin(expectedOrigin),
                  endpoint.baseURL == parsed.url else {
                return .failure(.invalidPreconfiguredHTTPSOrigin)
            }
            return .success(parsed.url)
        }
    }

    public static func validatedLoopbackBaseURL(_ endpoint: RelayDevEndpoint) -> Result<URL, RelayDevValidationError> {
        guard endpoint.developmentOptIn else { return .failure(.developmentOptInDisabled) }
        guard let components = URLComponents(url: endpoint.baseURL, resolvingAgainstBaseURL: false),
              components.scheme == "http",
              components.host == "127.0.0.1",
              let port = components.port, (1...65535).contains(port),
              components.user == nil,
              components.password == nil,
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              components.query == nil,
              components.percentEncodedQuery == nil,
              components.fragment == nil,
              components.percentEncodedFragment == nil,
              components.path.isEmpty || components.path == "/" else {
            return .failure(.nonLoopbackOrInvalidURL)
        }
        var canonical = URLComponents()
        canonical.scheme = "http"
        canonical.host = "127.0.0.1"
        canonical.port = port
        guard let url = canonical.url, endpoint.baseURL.absoluteString.hasPrefix("http://127.0.0.1:\(port)") else {
            return .failure(.nonLoopbackOrInvalidURL)
        }
        return .success(url)
    }

    public func registrationChallenge() async -> RelayDevChallengeOutcome {
        let baseURL: URL
        switch Self.validatedBaseURL(endpoint) {
        case .success(let url): baseURL = url
        case .failure(let error): return .invalidRequest(error)
        }
        return await Self.executeRegistrationChallenge(baseURL: baseURL, session: session, timeout: timeout)
    }

    static func executeRegistrationChallenge(baseURL: URL, session: URLSession, timeout: TimeInterval) async -> RelayDevChallengeOutcome {
        let result = await perform(baseURL: baseURL, path: "/v1/registration/challenge", body: nil, session: session, timeout: timeout)
        switch result {
        case .failure(let error): return .failure(error)
        case .success(let (status, data)):
            guard status == 201 else { return .failure(Self.classifyHTTPStatus(status, data: data)) }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["challenge"],
                  let challenge = object["challenge"] as? String,
                  RelayBindingWire.decodeRawURLBase64(challenge, byteCount: 32) != nil else {
                return .failure(.invalidResponse)
            }
            return .challenge(challenge)
        }
    }

    public func register(challenge: String, keyId: String, attestation: Data) async -> RelayDevRegisterOutcome {
        let baseURL: URL
        switch Self.validatedBaseURL(endpoint) {
        case .success(let url): baseURL = url
        case .failure(let error): return .invalidRequest(error)
        }
        return await Self.executeRegister(baseURL: baseURL, session: session, timeout: timeout, challenge: challenge, keyId: keyId, attestation: attestation)
    }

    static func executeRegister(
        baseURL: URL,
        session: URLSession,
        timeout: TimeInterval,
        challenge: String,
        keyId: String,
        attestation: Data
    ) async -> RelayDevRegisterOutcome {
        guard RelayBindingWire.decodeRawURLBase64(challenge, byteCount: 32) != nil,
              RelayBindingWire.decodeCanonicalStandardBase64(keyId, byteCount: 32) != nil,
              !attestation.isEmpty, attestation.count <= RelayBindingWire.maxAttestationBytes,
              let body = try? JSONSerialization.data(
                withJSONObject: [
                    "challenge": challenge,
                    "keyId": keyId,
                    "attestation": attestation.base64EncodedString()
                ],
                options: [.sortedKeys]
              ) else { return .invalidInput }

        switch await perform(baseURL: baseURL, path: "/v1/registration", body: body, session: session, timeout: timeout) {
        case .failure(let error): return .failure(error)
        case .success(let (status, data)):
            guard status == 201 else { return .failure(Self.classifyHTTPStatus(status, data: data)) }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["registered"],
                  let registered = object["registered"] as? Bool,
                  registered else {
                return .failure(.invalidResponse)
            }
            return .registered
        }
    }

    public func bindingChallenge(keyId: String) async -> RelayDevBindingChallengeOutcome {
        let baseURL: URL
        switch Self.validatedBaseURL(endpoint) {
        case .success(let url): baseURL = url
        case .failure(let error): return .invalidRequest(error)
        }
        return await Self.executeBindingChallenge(baseURL: baseURL, session: session, timeout: timeout, keyId: keyId)
    }

    static func executeBindingChallenge(baseURL: URL, session: URLSession, timeout: TimeInterval, keyId: String) async -> RelayDevBindingChallengeOutcome {
        guard RelayBindingWire.decodeCanonicalStandardBase64(keyId, byteCount: 32) != nil,
              let body = try? JSONSerialization.data(withJSONObject: ["keyId": keyId], options: [.sortedKeys]) else {
            return .invalidInput
        }
        switch await perform(baseURL: baseURL, path: "/v1/binding/challenge", body: body, session: session, timeout: timeout) {
        case .failure(let error): return .failure(error)
        case .success(let (status, data)):
            guard status == 201 else { return .failure(Self.classifyHTTPStatus(status, data: data)) }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["challenge", "bindingId"],
                  let challenge = object["challenge"] as? String,
                  let bindingId = object["bindingId"] as? String,
                  RelayBindingWire.decodeRawURLBase64(challenge, byteCount: 32) != nil,
                  RelayBindingWire.decodeRawURLBase64(bindingId, byteCount: 16) != nil else {
                return .failure(.invalidResponse)
            }
            return .issued(challenge: challenge, bindingId: bindingId)
        }
    }

    public func createBinding(
        keyId: String,
        challenge: String,
        bindingId: String,
        bridgePublicKey: String,
        token: String,
        assertion: Data,
        bridgeProof: String
    ) async -> RelayDevCreateBindingOutcome {
        let baseURL: URL
        switch Self.validatedBaseURL(endpoint) {
        case .success(let url): baseURL = url
        case .failure(let error): return .invalidRequest(error)
        }
        return await Self.executeCreateBinding(
            baseURL: baseURL,
            session: session,
            timeout: timeout,
            keyId: keyId,
            challenge: challenge,
            bindingId: bindingId,
            bridgePublicKey: bridgePublicKey,
            token: token,
            assertion: assertion,
            bridgeProof: bridgeProof
        )
    }

    static func executeCreateBinding(
        baseURL: URL,
        session: URLSession,
        timeout: TimeInterval,
        keyId: String,
        challenge: String,
        bindingId: String,
        bridgePublicKey: String,
        token: String,
        assertion: Data,
        bridgeProof: String
    ) async -> RelayDevCreateBindingOutcome {
        guard RelayBindingWire.decodeCanonicalStandardBase64(keyId, byteCount: 32) != nil,
              RelayBindingWire.decodeRawURLBase64(challenge, byteCount: 32) != nil,
              RelayBindingWire.decodeRawURLBase64(bindingId, byteCount: 16) != nil,
              RelayBindingWire.decodeCanonicalStandardBase64(bridgePublicKey, byteCount: 32) != nil,
              RelayBindingWire.decodeCanonicalHexToken(token) != nil,
              !assertion.isEmpty, assertion.count <= RelayBindingWire.maxAssertionBytes,
              RelayBindingWire.decodeCanonicalStandardBase64(bridgeProof, byteCount: 64) != nil else {
            return .invalidInput
        }
        let payload: [String: String] = [
            "keyId": keyId,
            "challenge": challenge,
            "bindingId": bindingId,
            "bridgePublicKey": bridgePublicKey,
            "token": token,
            "assertion": assertion.base64EncodedString(),
            "bridgeProof": bridgeProof
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return .invalidInput
        }

        switch await perform(baseURL: baseURL, path: "/v1/binding", body: body, session: session, timeout: timeout) {
        case .failure(let error):
            return .ambiguousFailure(error)
        case .success(let (status, data)):
            if status == 201 {
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      Set(object.keys) == ["bindingId", "created"],
                      let created = object["created"] as? Bool, created,
                      let returnedId = object["bindingId"] as? String,
                      returnedId == bindingId else {
                    return .ambiguousFailure(.invalidResponse)
                }
                return .created(bindingId: returnedId)
            }
            let classified = Self.classifyHTTPStatus(status, data: data)
            switch status {
            case 400, 401, 409, 415:
                return .definiteFailure(classified)
            default:
                return .ambiguousFailure(classified)
            }
        }
    }

    private static func perform(baseURL: URL, path: String, body: Data?, session: URLSession, timeout: TimeInterval) async -> Result<(Int, Data), RelayDevResponseError> {
        let url = baseURL.appendingPathComponent(String(path.dropFirst()))
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.httpMethod = "POST"
        if let body {
            request.setValue(BridgeAPI.Header.json, forHTTPHeaderField: BridgeAPI.Header.contentType)
            request.httpBody = body
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            return .success((http.statusCode, data))
        } catch is CancellationError {
            return .failure(.network(.cancelled))
        } catch let error as URLError {
            return .failure(.network(RelayCapabilityWire.failure(for: error)))
        } catch {
            return .failure(.network(.network))
        }
    }

    private static func classifyHTTPStatus(_ status: Int, data: Data) -> RelayDevResponseError {
        let code = RelayBindingWire.decodeErrorCode(data)
        switch status {
        case 400: return .badRequest(code)
        case 401: return .unauthorized(code)
        case 409: return .conflict(code)
        case 413: return .payloadTooLarge(code)
        case 415: return .unsupportedMediaType(code)
        default: return .httpStatus(status, code)
        }
    }
}
