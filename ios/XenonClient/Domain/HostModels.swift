import Foundation

public struct HostID: Hashable, Codable, Sendable {
    public let rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// Validated tailnet HTTP endpoint (`http://<host>:<port>`, path stripped).
public struct HostEndpoint: Hashable, Codable, Sendable {
    public static let defaultPort = 17890

    public let baseURL: URL

    public init?(rawInput: String, defaultPort: Int = HostEndpoint.defaultPort) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            withScheme = "http://\(trimmed)"
        }
        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }
        components.scheme = scheme
        if components.port == nil && scheme == "http" {
            components.port = defaultPort
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { return nil }
        self.baseURL = url
    }

    public func url(path: String) -> URL {
        baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    public func webSocketURL() -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/ws"
        return components.url!
    }

    public var displayHost: String {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let host = components.host
        else {
            return baseURL.absoluteString
        }
        if let port = components.port, port != Self.defaultPort {
            return "\(host):\(port)"
        }
        return host
    }
}

public struct HostProfile: Identifiable, Hashable, Codable, Sendable {
    public let id: HostID
    public var hostName: String
    public var endpoint: HostEndpoint
    public var lastUsedAt: Date
    public var serverBuild: String?

    public init(
        id: HostID = HostID(),
        hostName: String,
        endpoint: HostEndpoint,
        lastUsedAt: Date = Date(),
        serverBuild: String? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.endpoint = endpoint
        self.lastUsedAt = lastUsedAt
        self.serverBuild = serverBuild
    }
}

public enum PairingError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput
    case invalidHost
    case invalidCode

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "Scan a Xenon QR code or enter a host and 6-digit code."
        case .invalidHost: "Enter a valid Tailscale hostname or IP address."
        case .invalidCode: "Enter the 6-digit pairing code shown on your computer."
        }
    }
}

public enum PairingTarget: Sendable, Equatable {
    case qrLink(endpoint: HostEndpoint, secret: String)
    case manual(endpoint: HostEndpoint, sixDigits: String)

    public var endpoint: HostEndpoint {
        switch self {
        case .qrLink(let endpoint, _), .manual(let endpoint, _): endpoint
        }
    }

    public var code: String {
        switch self {
        case .qrLink(_, let secret): secret
        case .manual(_, let digits): digits
        }
    }

    /// Parses either `http://<host>:<port>/pair#<secret>` or manual `(host, 6-digit code)`.
    public static func parse(qrOrCode: String, manualHost: String? = nil) throws(PairingError) -> PairingTarget {
        let trimmed = qrOrCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: trimmed),
           let scheme = components.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           let secret = components.fragment?.trimmingCharacters(in: .whitespacesAndNewlines),
           !secret.isEmpty,
           let endpoint = HostEndpoint(rawInput: trimmed)
        {
            return .qrLink(endpoint: endpoint, secret: secret)
        }
        guard let manualHost, let endpoint = HostEndpoint(rawInput: manualHost) else {
            throw manualHost == nil ? .invalidInput : .invalidHost
        }
        let digits = trimmed.filter(\.isNumber)
        guard digits.count == 6 else { throw .invalidCode }
        return .manual(endpoint: endpoint, sixDigits: digits)
    }
}
