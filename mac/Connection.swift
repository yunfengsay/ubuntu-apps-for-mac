import Foundation

struct BridgeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct RemoteApp: Codable {
    let id, name: String
    let terminal, preferred: Bool
    let keywords: [String]
    let categories: [String]?
    let source: String?
}

struct LaunchRequest: Encodable {
    var id: String?
    var executable: String?
    var files: [String] = []
    var mode = "x11"
}

private struct Catalog: Decodable { let apps: [RemoteApp] }
private struct Session: Decodable { let socket: String }

final class Connection {
    private let queue = DispatchQueue(label: "local.ubuntu-apps.connection", qos: .userInitiated)
    private let root: URL
    private let catalogWork = DispatchGroup()
    let workstation: Workstation
    private var accepting = true
    private var closed = false
    private var tunnel: Process?
    private var tunnelInput: FileHandle?
    private var viewer: Process?
    private var activeDirectory: URL?
    private var viewerReady = false
    private var viewerGate: FileHandle?
    private let log: FileHandle
    private let files = FileShare()
    var onDisconnect: ((String) -> Void)?

    private func phase(_ name: String, since start: TimeInterval) {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let line = String(format: "Ubuntu Apps %@ +%.3fs\n", name, elapsed)
        try? log.write(contentsOf: Data(line.utf8))
    }

    init(_ workstation: Workstation) throws {
        self.workstation = workstation
        var name = Array("/tmp/ubuntu-apps.XXXXXXXX".utf8CString)
        guard let dir = mkdtemp(&name) else { throw BridgeError("无法创建专用连接目录。") }
        root = URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Ubuntu Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = logs.appendingPathComponent("viewer.log")
        // Bound history between launches. Errors remain available after the app closes.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 2_000_000 {
            let old = logs.appendingPathComponent("viewer.previous.log")
            try? FileManager.default.removeItem(at: old)
            try FileManager.default.moveItem(at: url, to: old)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        log = try FileHandle(forWritingTo: url)
        try log.seekToEnd()
    }

    private func command(_ operation: String, data: Data? = nil) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = workstation.sshArguments + [workstation.destination, "/usr/bin/python3 ~/.local/share/ubuntu-apps/bridge.py " + operation]
        let output = Pipe()
        let token = UUID().uuidString
        let inputURL = root.appendingPathComponent(token + ".request")
        let errorURL = root.appendingPathComponent(token + ".error")
        FileManager.default.createFile(atPath: errorURL.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        let errors = try FileHandle(forWritingTo: errorURL)
        var input: FileHandle?
        defer {
            try? input?.close()
            try? errors.close()
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        if let data {
            try data.write(to: inputURL, options: .atomic)
            input = try FileHandle(forReadingFrom: inputURL)
        }
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let msg = (try? String(contentsOf: errorURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = msg.flatMap { $0.isEmpty ? nil : $0 } ?? "Ubuntu 未能完成请求。"
            if detail.contains("No route to host") || detail.contains("Operation not permitted") {
                throw BridgeError("连不上 Ubuntu。请检查网络及「系统设置 → 隐私与安全性 → 本地网络」中的授权，然后按 ⌘R。")
            }
            throw BridgeError(detail)
        }
        return bytes
    }

    private func dropViewer() {
        let display = viewer
        let ssh = tunnel
        viewer = nil; tunnel = nil; viewerReady = false
        try? viewerGate?.close()
        viewerGate = nil
        if display?.isRunning == true { display?.terminate() }
        try? tunnelInput?.close()
        tunnelInput = nil
        if ssh?.isRunning == true { ssh?.terminate() }
        if let activeDirectory { try? FileManager.default.removeItem(at: activeDirectory) }
        activeDirectory = nil
    }

    private func observe(_ p: Process) {
        p.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.queue.async {
                guard process === self.viewer || process === self.tunnel else { return }
                self.dropViewer()
                DispatchQueue.main.async { self.onDisconnect?("窗口连接已断开。可从「连接」菜单重新连接。") }
            }
        }
    }

    // Start GTK only for a launch or reconnect. Its connection worker waits for the SSH socket.
    private func prepareViewer() throws {
        if viewer?.isRunning == true, tunnel?.isRunning == true, viewerReady { return }
        dropViewer()
        let fm = FileManager.default
        let runtime = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Ubuntu Apps")
        let pkg = runtime.appendingPathComponent("Xpra.app/Contents")
        let resources = pkg.appendingPathComponent("Resources")
        let host = runtime.appendingPathComponent("Ubuntu 窗口.app/Contents/MacOS/UbuntuWindows")
        guard fm.isExecutableFile(atPath: host.path), fm.fileExists(atPath: pkg.path),
              let script = Bundle.main.url(forResource: "viewer", withExtension: "py")
        else { throw BridgeError("缺少 Ubuntu 窗口组件。请重新运行安装脚本。") }
        let dir = root.appendingPathComponent(UUID().uuidString.prefix(8).description, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        activeDirectory = dir
        let start = ProcessInfo.processInfo.systemUptime
        let socket = dir.appendingPathComponent("peer.sock")
        let ready = dir.appendingPathComponent("ready")
        do {
            let client = Process()
            client.executableURL = host
            client.arguments = [script.path, "socket://" + socket.path, ready.path]
            var env = ProcessInfo.processInfo.environment
            let py = resources.appendingPathComponent("lib/python3.14").path
            env["PYTHONHOME"] = resources.path
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env.removeValue(forKey: "PYTHONOPTIMIZE")
            env["PYTHONPATH"] = [py, py + "/lib-dynload", py + "/site-packages.zip"].joined(separator: ":")
            for (key, relative) in ["GI_TYPELIB_PATH":"lib/girepository-1.0", "XDG_DATA_DIRS":"share", "XDG_CONFIG_DIRS":"etc/xdg",
                                     "GSETTINGS_SCHEMA_DIR":"share/glib-2.0/schemas", "XPRA_RESOURCES_DIR":"share/xpra",
                                     "XPRA_ICON_DIR":"share/xpra/icons"] { env[key] = resources.appendingPathComponent(relative).path }
            env["GTK_DATA_PREFIX"] = resources.path
            client.environment = env
            let gate = Pipe()
            client.standardInput = gate; client.standardOutput = log; client.standardError = log
            observe(client)
            try client.run()
            phase("viewer spawned", since: start)
            viewer = client
            viewerGate = gate.fileHandleForWriting
        } catch { dropViewer(); throw error }
    }

    private func attach(to remoteSocket: String) throws {
        if viewerReady { return }
        guard let dir = activeDirectory, let client = viewer, client.isRunning, let gate = viewerGate else {
            throw BridgeError("窗口客户端未能启动。")
        }
        let fm = FileManager.default
        let socket = dir.appendingPathComponent("peer.sock")
        let ready = dir.appendingPathComponent("ready")
        let start = ProcessInfo.processInfo.systemUptime
        guard remoteSocket.hasPrefix("/run/user/"), !remoteSocket.contains(":"), !remoteSocket.contains("\n")
        else { throw BridgeError("Ubuntu 返回的套接字路径无效。") }
        do {
            let ssh = Process()
            ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            ssh.arguments = workstation.sshArguments + ["-o", "ExitOnForwardFailure=yes", "-L", socket.path + ":" + remoteSocket, workstation.destination, "/bin/cat >/dev/null"]
            let lifetime = Pipe()
            ssh.standardInput = lifetime; ssh.standardOutput = log; ssh.standardError = log
            observe(ssh)
            try ssh.run()
            tunnel = ssh
            tunnelInput = lifetime.fileHandleForWriting
            let deadline = Date().addingTimeInterval(10)
            while ssh.isRunning && !fm.fileExists(atPath: socket.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            guard ssh.isRunning, fm.fileExists(atPath: socket.path) else { throw BridgeError("SSH 窗口隧道未建立。") }
            phase("SSH tunnel", since: start)
            try gate.write(contentsOf: Data([1]))
            try gate.close()
            viewerGate = nil
            let end = Date().addingTimeInterval(16)
            while client.isRunning && !fm.fileExists(atPath: ready.path) && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
            guard client.isRunning, fm.fileExists(atPath: ready.path)
            else { throw BridgeError("Xpra 未能连接 Ubuntu。详细信息在 ~/Library/Logs/Ubuntu Apps/viewer.log。") }
            viewerReady = true
            phase("viewer connected", since: start)
        } catch { dropViewer(); throw error }
    }

    private func perform<T>(_ block: @escaping () throws -> T, _ completion: @escaping (Result<T, Error>) -> Void) {
        guard accepting else { return }
        queue.async {
            guard !self.closed else { return }
            let result = Result { try block() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func catalog(_ completion: @escaping (Result<[RemoteApp], Error>) -> Void) {
        guard accepting else { return }
        catalogWork.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { self.catalogWork.leave() }
            let result = Result {
                let apps = try JSONDecoder().decode(Catalog.self, from: self.command("catalog")).apps
                self.workstation.cache(apps)
                return apps
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func icons(for ids: [String], completion: @escaping ([String: Data]) -> Void) {
        guard accepting else { return }
        catalogWork.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { self.catalogWork.leave() }
            let icons = self.workstation.icons(for: ids) {
                try JSONDecoder().decode([String: Data].self, from: self.command("icons"))
            }
            DispatchQueue.main.async { completion(icons) }
        }
    }

    func launch(_ request: LaunchRequest?, completion: @escaping (Result<Void, Error>) -> Void) {
        perform({
            let start = ProcessInfo.processInfo.systemUptime
            try self.prepareViewer()
            do {
                let response: Data
                if let request {
                    response = try self.command("launch", data: JSONEncoder().encode(request))
                } else {
                    response = try self.command("resume")
                }
                let session = try JSONDecoder().decode(Session.self, from: response)
                self.phase("Ubuntu replied", since: start)
                try self.attach(to: session.socket)
            } catch {
                if !self.viewerReady { self.dropViewer() }
                throw error
            }
        }, completion)
    }

    func openFolder(_ path: String, completion: @escaping (Result<URL, Error>) -> Void) {
        perform({
            _ = try self.command("directory", data: JSONEncoder().encode(["path": path]))
            return try self.files.connect(path: path, ssh: self.workstation.sshArguments + [self.workstation.destination], runtime: self.root)
        }, completion)
    }

    func ejectFolder(_ completion: @escaping (Result<Void, Error>) -> Void) {
        perform({ try self.files.disconnect() }, completion)
    }

    func volumeDidUnmount(_ url: URL) { queue.async { self.files.volumeDidUnmount(url) } }

    func shutdown(_ completion: @escaping (Result<Void, Error>) -> Void) {
        accepting = false
        catalogWork.notify(queue: queue) {
            do { try self.files.disconnect() }
            catch { DispatchQueue.main.async { self.accepting = true; completion(.failure(error)) }; return }
            self.closed = true
            self.dropViewer()
            try? FileManager.default.removeItem(at: self.root)
            try? self.log.close()
            DispatchQueue.main.async { completion(.success(())) }
        }
    }
}
