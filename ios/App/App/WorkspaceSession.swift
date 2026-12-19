import Foundation
import Security

enum WorkspaceError: Error {
    case invalidInput, offline, credentialUnavailable, invalidResponse
}

enum WorkspaceKeychain {
    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "top.scriverse.app.workspace",
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) throws -> Data? {
        var query = item(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw WorkspaceError.credentialUnavailable }
        return data
    }

    static func write(_ data: Data, account: String) throws {
        var query = item(account)
        let values = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WorkspaceError.credentialUnavailable }
    }
}

struct WorkspaceProfile: Equatable {
    let id: String
    let origin: URL
    let version: String
    let offline: Bool
    var account: String { "session:" + id + ":" + origin.absoluteString }

    static func networkURL(_ string: String) throws -> URL {
        guard let parts = URLComponents(string: string), ["http", "https"].contains(parts.scheme?.lowercased()),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.fragment == nil, let url = parts.url else { throw WorkspaceError.invalidInput }
        return url
    }

    init(id: String, origin: String, version: String, offline: Bool) throws {
        let url = try Self.networkURL(origin)
        guard UUID(uuidString: id) != nil, (url.path.isEmpty || url.path == "/"), url.query == nil,
              version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw WorkspaceError.invalidInput }
        parts.path = ""
        guard let root = parts.url else { throw WorkspaceError.invalidInput }
        self.id = id
        self.origin = root
        self.version = version
        self.offline = offline
    }

    func ownsAPI(_ url: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return url.scheme?.lowercased() == origin.scheme?.lowercased() && url.host?.lowercased() == origin.host?.lowercased()
            && port(url) == port(origin) && url.path.hasPrefix("/api/")
    }

    func session() throws -> [String: Any] {
        guard let data = try WorkspaceKeychain.read(account) else { return [:] }
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw WorkspaceError.invalidResponse }
        return value
    }

    func save(_ session: [String: Any]) throws {
        try WorkspaceKeychain.write(JSONSerialization.data(withJSONObject: session), account: account)
    }
}

struct WorkspaceRequest {
    let request: URLRequest
    let profile: WorkspaceProfile?
    let login: Bool
    private let token: String?
    private let path: String

    init(url: URL, method: String, headers: [String: String], body: Data, timeout: Int,
         active: WorkspaceProfile?, deviceID: String) throws {
        guard ["GET", "HEAD", "POST", "PATCH", "PUT", "DELETE", "OPTIONS"].contains(method) else { throw WorkspaceError.invalidInput }
        let profile = active.flatMap { $0.ownsAPI(url) ? $0 : nil }
        if profile?.offline == true { throw WorkspaceError.offline }
        self.profile = profile
        path = url.path
        login = profile != nil && method == "POST" && ["/api/auth/login", "/api/auth/register"].contains(path)
        token = try profile?.session()["token"] as? String
        var request = URLRequest(url: url, timeoutInterval: Double(min(3_600_000, max(1000, timeout))) / 1000)
        request.httpMethod = method
        let reserved = ["cookie", "cookie2", "host", "origin", "referer", "content-length", "connection", "transfer-encoding", "proxy-authorization", "accept-encoding"]
        for (name, value) in headers {
            let lower = name.lowercased()
            guard !reserved.contains(lower), !(profile != nil && lower == "authorization") else { continue }
            guard !name.contains(where: { $0.isWhitespace || $0 == ":" }), !value.contains("\r"), !value.contains("\n") else {
                throw WorkspaceError.invalidInput
            }
            request.setValue(value, forHTTPHeaderField: name)
        }
        // 普通工作区请求由 URLSession 协商编码并透明解压。
        let events = request.value(forHTTPHeaderField: "Accept")?.lowercased().contains("text/event-stream") == true
        if profile == nil || events || request.value(forHTTPHeaderField: "Range") != nil {
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        if login, let profile {
            guard var input = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw WorkspaceError.invalidInput }
            input["desktopId"] = deviceID
            input["profileId"] = profile.id
            input["clientVersion"] = profile.version
            request.url = profile.origin.appendingPathComponent("api/desktop/auth").appendingPathComponent(url.lastPathComponent)
            request.httpBody = try JSONSerialization.data(withJSONObject: input)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else {
            if let token, !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if !body.isEmpty { request.httpBody = body }
        }
        self.request = request
    }

    func finish(_ body: Data, status: Int) throws -> Data {
        guard let profile, (200..<300).contains(status) else { return body }
        if login {
            guard var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  var data = payload["data"] as? [String: Any], let bearer = data["token"] as? String,
                  !bearer.isEmpty, data["user"] is [String: Any] else { throw WorkspaceError.invalidResponse }
            try profile.save(data)
            data.removeValue(forKey: "token")
            data["csrfToken"] = NSNull()
            payload["data"] = data
            return try JSONSerialization.data(withJSONObject: payload)
        }
        if path == "/api/auth/session" {
            var saved = try profile.session()
            guard saved["token"] as? String == token else { return body }
            if request.httpMethod == "DELETE" {
                try profile.save([:])
            } else if request.httpMethod == "GET", let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let data = payload["data"] as? [String: Any], data["authenticated"] as? Bool == true,
                      let user = data["user"] as? [String: Any] {
                saved["user"] = user
                try profile.save(saved)
            }
        }
        return body
    }
}
