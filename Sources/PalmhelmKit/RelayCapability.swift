import Foundation

public enum RelayEnvironment: String, Sendable, Equatable {
    case development
    case production
}

/// 公钥能力只允许在已认证的对应环境 Bridge 上使用；响应的其它字段也必须严格匹配。
public struct RelayCapability: Sendable, Equatable {
    public let relayPublicKey: String
    public let environment: String
    public let supportedActions: [String]

    public init(relayPublicKey: String, environment: String, supportedActions: [String]) {
        self.relayPublicKey = relayPublicKey
        self.environment = environment
        self.supportedActions = supportedActions
    }
}

public enum RelayCapabilityRequestError: Sendable, Equatable {
    case insecureTransport
    case missingSPKI
    case invalidSPKI
    case missingBearer
    case invalidBearer
    case invalidEndpoint
}

public enum RelayCapabilityFailure: Sendable, Equatable {
    case httpStatus(Int)
    case network
    case tls
    case timeout
    case cancelled
}

public enum RelayCapabilityOutcome: Sendable, Equatable {
    case available(RelayCapability)
    case unsupported
    case unauthorized
    case invalidResponse
    case invalidRequest(RelayCapabilityRequestError)
    case failure(RelayCapabilityFailure)
}

enum RelayCapabilityWire {
    static let path = BridgeAPI.Path.devicesSelf + "/relay"

    static func decode(_ data: Data, expectedEnvironment: RelayEnvironment = .development) -> RelayCapability? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["relayPublicKey", "environment", "supportedActions"],
              let key = object["relayPublicKey"] as? String,
              isCanonicalBase64(key, byteCount: 32),
              let environment = object["environment"] as? String,
              environment == expectedEnvironment.rawValue,
              let actions = object["supportedActions"] as? [String], actions == ["create"] else { return nil }
        return RelayCapability(relayPublicKey: key, environment: environment, supportedActions: actions)
    }

    static func isCanonicalBase64(_ value: String, byteCount: Int) -> Bool {
        guard let data = Data(base64Encoded: value), data.count == byteCount else { return false }
        return data.base64EncodedString() == value
    }

    static func isBearer(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        let end = bytes.firstIndex(of: 0x3d) ?? bytes.endIndex
        guard end > bytes.startIndex, bytes[end...].allSatisfy({ $0 == 0x3d }) else { return false }
        return bytes[..<end].allSatisfy { byte in
            (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || (0x30...0x39).contains(byte) ||
                [0x2d, 0x2e, 0x5f, 0x7e, 0x2b, 0x2f].contains(byte)
        }
    }

    static func failure(for error: URLError) -> RelayCapabilityFailure {
        switch error.code {
        case .cancelled: .cancelled
        case .timedOut: .timeout
        case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired, .secureConnectionFailed:
            .tls
        default: .network
        }
    }
}
