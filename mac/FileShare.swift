import Foundation
import CryptoKit

/// Owns one user-selected Linux directory and its private, loopback-only WebDAV translator.
final class FileShare {
    private let fm = FileManager.default
    private var process: Process?
    private var folder: URL?
    private var workspace: URL?
    private var currentPath: String?
    private var mounted: Bool {
        guard let folder else { return false }
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&entries, MNT_NOWAIT)
        guard let entries else { return false }
        return (0..<Int(count)).contains { index in
            var name = entries[index].f_mntonname
            return withUnsafeBytes(of: &name) { buffer in
                String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self) == folder.path
            }
        }
    }

    func connect(path: String, ssh: [String], runtime: URL) throws -> URL {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw BridgeError("请输入 Ubuntu 文件夹的绝对路径。") }
        if mounted, currentPath == path, let folder { return folder }
        if mounted { throw BridgeError("请先在「连接」菜单推出当前 Ubuntu 文件夹。") }
        try disconnect()
        let tools = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Ubuntu Apps", isDirectory: true)
        let exe = tools.appendingPathComponent("rclone")
        guard fm.isExecutableFile(atPath: exe.path) else { throw BridgeError("缺少 rclone，请运行客户端安装脚本。") }
        let work = runtime.appendingPathComponent("files-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        workspace = work
        // Keep the mountpoint outside the recursively cleaned runtime directory.
        let mounts = tools.appendingPathComponent("Volumes", isDirectory: true)
        try fm.createDirectory(at: mounts, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let leaf = String(URL(fileURLWithPath: path).lastPathComponent.prefix(72))
        let base = leaf == "/" || leaf.isEmpty ? "Ubuntu" : "Ubuntu · " + leaf
        var mount = mounts.appendingPathComponent(base, isDirectory: true)
        if fm.fileExists(atPath: mount.path) {
            mount = mounts.appendingPathComponent(base + " " + String(UUID().uuidString.prefix(6)), isDirectory: true)
        }
        try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        folder = mount
        let user = "finder", password = UUID().uuidString + UUID().uuidString
        let hash = Data(Insecure.SHA1.hash(data: Data(password.utf8))).base64EncodedString()
        let auth = work.appendingPathComponent("htpasswd")
        let logURL = work.appendingPathComponent("rclone.log")
        do {
            guard fm.createFile(atPath: auth.path, contents: Data((user + ":{SHA}" + hash + "\n").utf8), attributes: [.posixPermissions: 0o600]),
                  fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw BridgeError("无法创建 Finder 连接凭据。") }
            let log = try FileHandle(forWritingTo: logURL)
            defer { try? log.close() }
            let child = Process()
            child.executableURL = exe
            child.arguments = ["serve", "webdav", "ubuntu:" + path, "--config", "/dev/null", "--addr", "127.0.0.1:0",
                               "--htpasswd", auth.path, "--dir-cache-time", "1s", "--poll-interval", "0",
                               "--vfs-cache-mode", "off", "--log-level", "INFO"]
            var env = ProcessInfo.processInfo.environment
            env["RCLONE_CONFIG_UBUNTU_TYPE"] = "sftp"
            env["RCLONE_CONFIG_UBUNTU_SSH"] = (["/usr/bin/ssh"] + ssh).joined(separator: " ")
            env["RCLONE_CONFIG_UBUNTU_KNOWN_HOSTS_FILE"] = fm.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/known_hosts").path
            env["RCLONE_CONFIG_UBUNTU_SHELL_TYPE"] = "none"
            env["RCLONE_CONFIG_UBUNTU_DISABLE_HASHCHECK"] = "true"
            child.environment = env; child.standardInput = FileHandle.nullDevice; child.standardError = log; child.standardOutput = log
            try child.run()
            process = child
            let deadline = Date().addingTimeInterval(12)
            var url: URL?
            let pattern = #"http://127\.0\.0\.1:[0-9]+/"#
            var message = ""
            while child.isRunning && url == nil && Date() < deadline {
                message = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                if let range = message.range(of: pattern, options: .regularExpression) { url = URL(string: String(message[range])) }
                else { Thread.sleep(forTimeInterval: 0.05) }
            }
            guard let url, child.isRunning else {
                let details = (try? String(contentsOf: logURL, encoding: .utf8)) ?? message
                throw BridgeError("无法连接 Ubuntu 文件夹。 " + String(details.suffix(400)))
            }
            // Apple's WebDAV mount helper accepts its authentication record on an open FD.
            // Keep the one-session credential out of URLs, argv, Finder history and Keychain.
            var credentials = Data()
            for field in [user, password, "", "", ""] {
                let bytes = Data(field.utf8)
                var count = UInt32(bytes.count).bigEndian
                withUnsafeBytes(of: &count) { credentials.append(contentsOf: $0) }
                credentials.append(bytes)
            }
            let file = work.appendingPathComponent("auth")
            guard fm.createFile(atPath: file.path, contents: credentials, attributes: [.posixPermissions: 0o600])
            else { throw BridgeError("无法准备挂载凭据。") }
            let fd = try FileHandle(forReadingFrom: file)
            try fm.removeItem(at: file)
            defer { try? fd.close() }
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/sbin/mount_webdav")
            helper.arguments = ["-S", "-a0", "-v", "Ubuntu " + URL(fileURLWithPath: path).lastPathComponent, url.absoluteString, mount.path]
            helper.standardInput = fd; helper.standardError = log; helper.standardOutput = log
            try helper.run(); helper.waitUntilExit()
            guard helper.terminationStatus == 0, mounted else {
                let detail = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                throw BridgeError("Finder 挂载失败（\(helper.terminationStatus)）。 " + String(detail.suffix(500)))
            }
            currentPath = path
            return mount
        } catch {
            try disconnect()
            throw error
        }
    }

    func volumeDidUnmount(_ url: URL) {
        if folder?.standardizedFileURL.path == url.standardizedFileURL.path && !mounted { try? disconnect() }
    }

    func disconnect() throws {
        if mounted, let folder {
            let unmount = Process()
            unmount.executableURL = URL(fileURLWithPath: "/sbin/umount")
            unmount.arguments = [folder.path]
            unmount.standardError = FileHandle.nullDevice
            try unmount.run()
            unmount.waitUntilExit()
            guard unmount.terminationStatus == 0 || !mounted else { throw BridgeError("文件夹正在使用，请关闭其中的文件后再推出。") }
        }
        if let process, process.isRunning { process.terminate(); process.waitUntilExit() }
        process = nil
        if let folder { _ = rmdir(folder.path) }
        if let workspace { try? fm.removeItem(at: workspace) }
        folder = nil; workspace = nil; currentPath = nil
    }
}
