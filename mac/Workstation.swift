import Foundation
import CryptoKit

struct Workstation: Codable, Equatable {
    let host: String
    let user: String
    let port: UInt16?

    init(host: String, user: String, port: String) throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let names = letters.union(CharacterSet(charactersIn: "._-"))
        guard !host.isEmpty, !host.hasPrefix("-"), host.utf8.count <= 253,
              host.unicodeScalars.allSatisfy(names.union(CharacterSet(charactersIn: ":%")).contains),
              !user.hasPrefix("-"), user.unicodeScalars.allSatisfy(names.contains)
        else { throw BridgeError("请输入 SSH 主机名、IP 地址或配置别名；用户名请单独填写。") }
        let value = UInt16(port)
        guard port.isEmpty || (value ?? 0) > 0 else { throw BridgeError("SSH 端口范围为 1–65535。") }
        self.host = host
        self.user = user
        self.port = value
    }

    var destination: String { user.isEmpty ? host : user + "@" + host }
    var terminalURL: URL? {
        var url = URLComponents()
        url.scheme = "ssh"
        url.host = host.contains(":") ? "[\(host)]" : host
        if !user.isEmpty { url.user = user }
        if let port { url.port = Int(port) }
        return url.url
    }
    var sshArguments: [String] {
        var args = ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ForwardAgent=no",
                    "-o", "ControlPath=none", "-o", "ConnectTimeout=7", "-o", "ServerAliveInterval=15",
                    "-o", "ServerAliveCountMax=2", "-o", "LogLevel=ERROR"]
        if let port { args += ["-p", String(port)] }
        return args
    }

    static func current() -> Self? {
        if let data = UserDefaults.standard.data(forKey: "workstation"),
           let saved = try? JSONDecoder().decode(Self.self, from: data) {
            return try? Self(host: saved.host, user: saved.user, port: saved.port.map(String.init) ?? "")
        }
        return try? Self(host: Bundle.main.object(forInfoDictionaryKey: "UbuntuHost") as? String ?? "",
                         user: Bundle.main.object(forInfoDictionaryKey: "UbuntuUser") as? String ?? "", port: "")
    }

    func save() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "workstation")
    }

    private func cacheFile(_ kind: String) -> URL {
        let identity = [host, user, port.map(String.init) ?? ""].joined(separator: "\n")
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "UbuntuApps")
            .appendingPathComponent(kind + "-1-" + key + ".json")
    }

    private func cached<T: Decodable>(_ type: T.Type, _ kind: String) -> T? {
        let file = cacheFile(kind)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
              let bytes = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    private func write<T: Encodable>(_ value: T, _ kind: String) {
        let file = cacheFile(kind)
        do {
            let data = try JSONEncoder().encode(value)
            guard data.count <= 4_000_000 else { return }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
        } catch { /* An unavailable disk cache must not interrupt browsing. */ }
    }

    func cachedCatalog() -> CatalogSnapshot? { cached(CatalogSnapshot.self, "catalog") }
    func cache(_ apps: [RemoteApp]) { write(CatalogSnapshot(updated: Date(), apps: apps), "catalog") }

    func icons(for ids: [String], fetch: () throws -> [String: Data]) -> [String: Data] {
        let last = cached(IconSnapshot.self, "icons")
        if let last, last.ids == ids, (0..<86400).contains(Date().timeIntervalSince(last.updated)) { return last.images }
        guard let images = try? fetch() else { return last?.images ?? [:] }
        write(IconSnapshot(updated: Date(), ids: ids, images: images), "icons")
        return images
    }
}

struct CatalogSnapshot: Codable {
    let updated: Date
    let apps: [RemoteApp]
    var isFresh: Bool { (0..<300).contains(Date().timeIntervalSince(updated)) }
}

private struct IconSnapshot: Codable {
    let updated: Date
    let ids: [String]
    let images: [String: Data]
}
