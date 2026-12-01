import Foundation
import Security

public struct ClientPreferences: Codable, Equatable, Sendable {
    public var appearance: AppearanceMode = .system
    public var lowBandwidth: Bool = false
    public var fontSize: Double = 14.0
    public var inputMode: TerminalInputMode?
    public var vimMode: Bool?

    public init(
        appearance: AppearanceMode = .system,
        lowBandwidth: Bool = false,
        fontSize: Double = 14.0,
        inputMode: TerminalInputMode? = nil,
        vimMode: Bool? = nil
    ) {
        self.appearance = appearance
        self.lowBandwidth = lowBandwidth
        self.fontSize = fontSize
        self.inputMode = inputMode
        self.vimMode = vimMode
    }
}

public final class HostStore: Sendable {
    private let service: String
    private let hostsKey = "xenon.hosts.v1"
    private let selectedHostKey = "xenon.selectedHost.v1"
    private let prefsKey = "xenon.prefs.v1"

    public init(keychainService: String) {
        self.service = keychainService
    }

    public static func live(keychainService: String = "io.nimbusdev.xenon") -> HostStore {
        HostStore(keychainService: keychainService)
    }

    private func defaults() -> UserDefaults {
        .standard
    }

    public func loadHosts() -> [HostProfile] {
        guard let data = defaults().data(forKey: hostsKey),
              let hosts = try? JSONDecoder().decode([HostProfile].self, from: data)
        else {
            return []
        }
        return hosts.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    public func saveHosts(_ hosts: [HostProfile]) {
        if let data = try? JSONEncoder().encode(hosts) {
            defaults().set(data, forKey: hostsKey)
        }
    }

    public func loadSelectedHostID() -> HostID? {
        guard let raw = defaults().string(forKey: selectedHostKey),
              let uuid = UUID(uuidString: raw)
        else {
            return nil
        }
        return HostID(uuid)
    }

    public func saveSelectedHostID(_ id: HostID?) {
        if let id {
            defaults().set(id.rawValue.uuidString, forKey: selectedHostKey)
        } else {
            defaults().removeObject(forKey: selectedHostKey)
        }
    }

    public func loadPreferences() -> ClientPreferences {
        guard let data = defaults().data(forKey: prefsKey),
              let prefs = try? JSONDecoder().decode(ClientPreferences.self, from: data)
        else {
            return ClientPreferences()
        }
        return prefs
    }

    public func savePreferences(_ prefs: ClientPreferences) {
        if let data = try? JSONEncoder().encode(prefs) {
            defaults().set(data, forKey: prefsKey)
        }
    }

    public func loadLastSelection(for hostID: HostID) -> TerminalSelection? {
        guard let data = defaults().data(forKey: "xenon.lastSelection.\(hostID.rawValue.uuidString)"),
              let sel = try? JSONDecoder().decode(TerminalSelection.self, from: data)
        else {
            return nil
        }
        return sel
    }

    public func saveLastSelection(_ selection: TerminalSelection?, for hostID: HostID) {
        let key = "xenon.lastSelection.\(hostID.rawValue.uuidString)"
        if let selection, let data = try? JSONEncoder().encode(selection) {
            defaults().set(data, forKey: key)
        } else {
            defaults().removeObject(forKey: key)
        }
    }

    public func saveToken(_ token: String, for hostID: HostID) {
        let account = hostID.rawValue.uuidString
        let data = Data(token.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            for (k, v) in attributes {
                item[k] = v
            }
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    public func loadToken(for hostID: HostID) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: hostID.rawValue.uuidString,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func deleteToken(for hostID: HostID) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: hostID.rawValue.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
