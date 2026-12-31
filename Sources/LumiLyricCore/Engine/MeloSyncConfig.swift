import Foundation
import Security

struct MeloSyncConfig: Sendable, Equatable {
    var isEnabled = false
    var serverURL = ""
    var deviceName: String
    let deviceId: String

    private static let prefix = "com.zhenghuan.LumiLyric.melosync."

    static func load(_ defaults: UserDefaults) -> Self {
        let idKey = prefix + "deviceId"
        let id: String
        if let saved = defaults.string(forKey: idKey), UUID(uuidString: saved) != nil {
            id = saved
        } else {
            id = UUID().uuidString
            defaults.set(id, forKey: idKey)
        }
        let name = defaults.string(forKey: prefix + "deviceName") ?? defaultName
        return Self(isEnabled: defaults.bool(forKey: prefix + "enabled"),
                    serverURL: defaults.string(forKey: prefix + "server") ?? "",
                    deviceName: name, deviceId: id).normalized
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(isEnabled, forKey: Self.prefix + "enabled")
        defaults.set(normalized.serverURL, forKey: Self.prefix + "server")
        defaults.set(normalized.deviceName, forKey: Self.prefix + "deviceName")
    }

    private static var defaultName: String {
        let host = (Host.current().localizedName ?? "Mac")
            .replacingOccurrences(of: #"(?i)(\.local\.?| \(\d+\))$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Mac" : host.limitedUTF16(64)
    }

    var normalized: Self {
        var result = self
        result.serverURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.serverURL.last == "/" { result.serverURL.removeLast() }
        result.deviceName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    var validationMessage: String? {
        let value = normalized
        guard let url = URL(string: value.serverURL, encodingInvalidCharacters: false),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, (1...65535).contains(url.port ?? 443),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return "请填写完整的服务器地址，不要包含账号、密码或查询参数。"
        }
        if scheme == "http" && !Self.isLocal(host) {
            return "公网 HTTP 会暴露令牌和听歌记录，请改用 HTTPS。"
        }
        guard !value.deviceName.isEmpty, value.deviceName.utf16.count <= 64 else {
            return "请填写本机名称，最多 64 个字符。"
        }
        return nil
    }

    private static func isLocal(_ host: String) -> Bool {
        if ["localhost", "[::1]"].contains(host.lowercased()) { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 127 || octets[0] == 10 || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 172 && (16...31).contains(octets[1]))
    }
}

extension String {
    /// The server validates JS String.length, measured in UTF-16 code units.
    func limitedUTF16(_ limit: Int) -> String {
        guard utf16.count > limit else { return self }
        var remaining = limit
        return String(prefix { character in
            remaining -= character.utf16.count
            return remaining >= 0
        })
    }
}

/// Bind the secret to its destination in one atomic Keychain value, even if the
/// app exits between a credential change and the corresponding preferences save.
struct MeloSyncCredential: Codable, Sendable {
    let serverURL: String
    let token: String
}

protocol MeloSyncTokenStore: Sendable {
    func read() throws -> MeloSyncCredential?
    func save(_ credential: MeloSyncCredential) throws
    func delete() throws
}

/// Invoked only on the sync actor. Never put a credential in a preferences model.
struct KeychainStore: MeloSyncTokenStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.zhenghuan.LumiLyric.melosync",
         kSecAttrAccount as String: "device-token"]
    }

    func read() throws -> MeloSyncCredential? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let credential = try? JSONDecoder().decode(MeloSyncCredential.self, from: data)
        else { throw MeloSyncError.keychain }
        return credential
    }

    func save(_ credential: MeloSyncCredential) throws {
        let data = try JSONEncoder().encode(credential)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw MeloSyncError.keychain }
        } else if status != errSecSuccess {
            throw MeloSyncError.keychain
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MeloSyncError.keychain }
    }
}
