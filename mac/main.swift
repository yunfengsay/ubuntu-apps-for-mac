import AppKit

final class AppPicker: NSObject, NSApplicationDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let picker = PickerView(frame: .zero)
    private var search: NSSearchField { picker.search }
    private var table: NSTableView { picker.table }
    private var status: NSTextField { picker.status }
    private var openButton: NSButton { picker.openButton }
    private var statusItem: NSStatusItem!
    private var section = LibrarySection.all
    private var duplicates = Set<String>()
    private var iconIDs: [String] = []
    private var iconDate = Date.distantPast
    private var iconData: [String: Data] = [:]
    private let decodedIcons = NSCache<NSString, NSImage>()
    private var catalogDate: Date?
    private var changingHost = false
    private var bridge: Connection?
    private var catalog: [RemoteApp] = []
    private var matches: [RemoteApp] = []
    private var loading = false
    private var pendingTerminal = false
    private var actionCount = 0
    private var shuttingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        installStatusItem()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumeUnmounted),
                                                         name: NSWorkspace.didUnmountNotification, object: nil)
        if let station = Workstation.current() { use(station) }
        else {
            picker.setWorkstation(nil)
            status.stringValue = "请先设置 Ubuntu 的 SSH 主机。"
        }
        showPicker()
        if let args = initialRequest() { launch(args, args.id ?? args.executable ?? "") }
    }

    private func menuItem(_ title: String, _ action: Selector, _ key: String = "", shifts: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if shifts { item.keyEquivalentModifierMask = [.command, .shift] }
        return item
    }

    private func buildMenu() {
        let main = NSMenu()
        func section(_ title: String) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            main.addItem(root)
            let menu = NSMenu(title: title)
            root.submenu = menu
            return menu
        }
        let app = section("Ubuntu 应用")
        app.addItem(menuItem("连接设置…", #selector(connectionSettings), ","))
        app.addItem(.separator())
        app.addItem(withTitle: "退出 Ubuntu 应用", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let programs = section("应用")
        programs.addItem(menuItem("显示应用列表", #selector(showPicker), "l"))
        programs.addItem(menuItem("打开选中应用", #selector(openSelected), "\r"))
        programs.addItem(menuItem("打开终端", #selector(openTerminal), "t"))
        programs.addItem(menuItem("用 Mac 终端连接", #selector(openMacTerminal), "t", shifts: true))
        programs.addItem(menuItem("用选中应用打开 Ubuntu 文件…", #selector(openFile), "o"))
        programs.addItem(menuItem("以 Wayland 打开选中应用", #selector(openWayland), "w", shifts: true))
        programs.addItem(menuItem("按可执行文件路径打开…", #selector(openPath), "o", shifts: true))
        let edit = section("编辑")
        for (title, action, key) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let session = section("连接")
        session.addItem(menuItem("在 Finder 打开 Ubuntu 文件夹…", #selector(chooseFolder), "f", shifts: true))
        session.addItem(menuItem("推出 Ubuntu 文件夹", #selector(ejectFolder)))
        session.addItem(.separator())
        session.addItem(menuItem("重新连接窗口", #selector(reconnect), "k"))
        session.addItem(menuItem("刷新应用列表", #selector(refresh), "r"))
        let windows = section("窗口")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = main
    }

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "Ubuntu 应用")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Ubuntu 应用"
        statusItem.button?.setAccessibilityLabel("Ubuntu 应用")
        let menu = NSMenu()
        for (title, action, icon) in [
            ("显示应用列表", #selector(showPicker), "square.grid.2x2"),
            ("打开终端", #selector(openTerminal), "terminal"),
            ("用 Mac 终端连接", #selector(openMacTerminal), "apple.terminal"),
            ("重新连接窗口", #selector(reconnect), "arrow.triangle.2.circlepath"),
            ("在 Finder 打开 Ubuntu 文件夹…", #selector(chooseFolder), "folder")] {
            let item = menuItem(title, action)
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("连接设置…", #selector(connectionSettings)))
        let quit = NSMenuItem(title: "退出 Ubuntu 应用", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem.menu = menu
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 484),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Ubuntu 应用"
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 515, height: 300)
        window.isReleasedWhenClosed = false
        window.delegate = self
        if !window.setFrameUsingName("UbuntuAppsLibrary") { window.center() }
        window.setFrameAutosaveName("UbuntuAppsLibrary")
        window.contentView = picker
        search.delegate = self
        search.target = self
        search.action = #selector(searchChanged)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        openButton.target = self
        openButton.action = #selector(openSelected)
        picker.onSection = { [weak self] section in
            guard let self else { return }
            self.section = section
            self.picker.setSection(section)
            self.search.stringValue = ""
            self.filter()
            self.window.makeFirstResponder(self.search)
        }
        picker.onFiles = { [weak self] in self?.chooseFolder() }
        picker.onSettings = { [weak self] in self?.connectionSettings() }
    }

    private func use(_ station: Workstation) {
        do {
            let connection = try Connection(station)
            bridge = connection
            connection.onDisconnect = { [weak self, weak connection] message in
                guard let self, self.bridge === connection else { return }
                self.status.stringValue = message
            }
            let snapshot = station.cachedCatalog()
            iconIDs = []
            iconData = [:]
            decodedIcons.removeAllObjects()
            catalogDate = snapshot?.updated
            replaceCatalog(snapshot?.apps ?? [])
            picker.setWorkstation(station)
            if snapshot?.isFresh != true { refresh() }
        } catch { showError(error) }
    }

    private func replaceCatalog(_ apps: [RemoteApp]) {
        catalog = apps
        var names = Set<String>()
        duplicates = Set(apps.compactMap { names.insert($0.name).inserted ? nil : $0.name })
        filter()
        let ids = apps.map(\.id).sorted()
        guard let connection = bridge, !ids.isEmpty, ids != iconIDs || Date().timeIntervalSince(iconDate) >= 86400 else { return }
        iconIDs = ids
        iconDate = Date()
        connection.icons(for: ids) { [weak self, weak connection] images in
            guard let self, self.bridge === connection, self.iconIDs == ids else { return }
            self.iconData = images
            self.decodedIcons.removeAllObjects()
            self.table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<self.matches.count), columnIndexes: IndexSet(integer: 0))
        }
    }

    @objc private func connectionSettings() {
        guard !changingHost, !shuttingDown else { return }
        showPicker()
        let dialog = NSAlert()
        dialog.messageText = "连接 Ubuntu"
        dialog.informativeText = "填写 Mac 上可以用 SSH 连接的主机。已有 SSH 配置可直接使用别名。"
        let current = bridge?.workstation ?? Workstation.current()
        let host = NSTextField(string: current?.host ?? "")
        let user = NSTextField(string: current?.user ?? "")
        let port = NSTextField(string: current?.port.map(String.init) ?? "")
        let fields = [(host, "主机", "主机名、IP 或 SSH 别名"), (user, "用户名", "使用 SSH 配置"), (port, "端口", "使用 SSH 配置")]
        let grid = NSGridView(views: fields.map { field, label, hint in
            field.placeholderString = hint
            field.setAccessibilityLabel(label)
            return [NSTextField(labelWithString: label), field]
        })
        grid.columnSpacing = 12
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 330, height: 88)
        dialog.accessoryView = grid
        dialog.addButton(withTitle: "保存")
        dialog.addButton(withTitle: "取消")
        dialog.window.initialFirstResponder = host
        while dialog.runModal() == .alertFirstButtonReturn {
            do {
                let next = try Workstation(host: host.stringValue, user: user.stringValue, port: port.stringValue)
                guard next != current else { if bridge == nil { use(next) }; return }
                let apply = {
                    do {
                        try next.save()
                        self.bridge = nil
                        self.pendingTerminal = false
                        self.loading = false
                        self.use(next)
                    } catch { self.showError(error) }
                }
                if let previous = bridge {
                    changingHost = true
                    previous.shutdown { [weak self] result in
                        guard let self else { return }
                        self.changingHost = false
                        switch result {
                        case .success: apply()
                        case .failure(let error): self.showError(error)
                        }
                    }
                } else { apply() }
                return
            } catch { dialog.informativeText = error.localizedDescription }
        }
    }

    @objc private func showPicker() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(search)
        if bridge != nil && (catalogDate.map { Date().timeIntervalSince($0) >= 300 } ?? true) { refresh() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPicker()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func refresh() {
        guard let bridge, !loading, !changingHost, !shuttingDown else { return }
        loading = true
        if catalog.isEmpty { status.stringValue = "正在读取 Ubuntu 应用…" }
        bridge.catalog { [weak self] result in
            guard let self, self.bridge === bridge else { return }
            self.loading = false
            switch result {
            case .success(let apps):
                self.catalogDate = Date()
                self.replaceCatalog(apps)
                if self.pendingTerminal { self.pendingTerminal = false; self.openTerminal() }
            case .failure(let error): self.pendingTerminal = false; self.showError(error)
            }
        }
    }

    private func filter() {
        let before = selected?.id
        let terms = search.stringValue.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        matches = catalog.filter { app in
            if section == .terminals && !app.terminal { return false }
            if terms.isEmpty { return true }
            let tags = ([app.name, app.id] + app.keywords + (app.terminal ? ["终端", "terminal"] : [])).joined(separator: " ")
            return terms.allSatisfy { tags.localizedCaseInsensitiveContains($0) }
        }
        table.reloadData()
        if !matches.isEmpty {
            let index = matches.firstIndex(where: { $0.id == before }) ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        openButton.isEnabled = selected != nil
        if actionCount == 0 {
            if bridge == nil { status.stringValue = "请先设置 Ubuntu 的 SSH 主机。" }
            else if matches.isEmpty { status.stringValue = terms.isEmpty ? "此分类中没有应用" : "没有找到匹配的应用" }
            else { status.stringValue = terms.isEmpty ? "\(matches.count) 个应用" : "\(matches.count) 个匹配" }
            status.toolTip = nil
        }
    }

    @objc private func searchChanged() { filter() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) { openSelected(); return true }
        if selector == #selector(NSResponder.moveDown(_:)) && !matches.isEmpty {
            window.makeFirstResponder(table); return true
        }
        return false
    }
    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableViewSelectionDidChange(_ notification: Notification) { openButton.isEnabled = selected != nil }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ApplicationCell.reuseID, owner: self) as? ApplicationCell ?? ApplicationCell(frame: .zero)
        let app = matches[row]
        var image = decodedIcons.object(forKey: app.id as NSString)
        if image == nil, let data = iconData[app.id], let icon = NSImage(data: data) {
            image = icon
            decodedIcons.setObject(icon, forKey: app.id as NSString)
        }
        cell.display(app, artwork: image, duplicate: duplicates.contains(app.name))
        return cell
    }

    private var selected: RemoteApp? { matches.indices.contains(table.selectedRow) ? matches[table.selectedRow] : nil }
    private var preferredTerminal: RemoteApp? { catalog.first(where: { $0.preferred }) ?? catalog.first(where: { $0.terminal }) }
    @objc private func openSelected() { if let app = selected { launch(LaunchRequest(id: app.id), app.name) } }
    @objc private func openWayland() { if let app = selected { launch(LaunchRequest(id: app.id, mode: "wayland"), app.name) } }
    @objc private func openTerminal() {
        guard bridge != nil else { connectionSettings(); return }
        if let app = preferredTerminal { launch(LaunchRequest(id: app.id), app.name) }
        else if catalog.isEmpty { pendingTerminal = true; refresh() }
        else { showError(BridgeError("Ubuntu 应用目录中没有图形终端。")) }
    }
    @objc private func openMacTerminal() {
        guard let station = bridge?.workstation else { connectionSettings(); return }
        guard let url = station.terminalURL,
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { showError(BridgeError("无法为此工作站打开 Mac 终端。")); return }
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: .init()) { [weak self] _, error in
            if let error { DispatchQueue.main.async { self?.showError(error) } }
        }
    }

    @objc private func reconnect() { launch(nil, "已有窗口") }

    private func askForPath(title: String, button: String, chooseBackend: Bool = false, initial: String = "") -> (String, String)? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: .zero)
        field.placeholderString = "Ubuntu 上的绝对路径"
        field.stringValue = initial
        let backend = NSButton(checkboxWithTitle: "以 Wayland 打开", target: nil, action: nil)
        let accessory = NSStackView(views: chooseBackend ? [field, backend] : [field])
        accessory.orientation = .vertical; accessory.alignment = .leading
        accessory.frame = NSRect(x: 0, y: 0, width: 340, height: chooseBackend ? 55 : 24)
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        alert.accessoryView = accessory
        alert.addButton(withTitle: button); alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard field.stringValue.hasPrefix("/") else { showError(BridgeError("请输入 Ubuntu 上以 / 开头的绝对路径。")); return nil }
        return (field.stringValue, backend.state == .on ? "wayland" : "x11")
    }
    @objc private func openFile() {
        guard let app = selected, let (path, _) = askForPath(title: "用 \(app.name) 打开 Ubuntu 文件", button: "打开") else { return }
        launch(LaunchRequest(id: app.id, files: [path]), app.name)
    }
    @objc private func openPath() {
        guard let (path, mode) = askForPath(title: "打开 Ubuntu 上的可执行文件", button: "打开", chooseBackend: true) else { return }
        launch(LaunchRequest(executable: path, mode: mode), (path as NSString).lastPathComponent)
    }
    @objc private func chooseFolder() {
        guard let station = bridge?.workstation else { connectionSettings(); return }
        showPicker()
        let initial = station.user.isEmpty ? "/" : "/home/" + station.user
        guard let (path, _) = askForPath(title: "在 Finder 打开 Ubuntu 文件夹", button: "打开", initial: initial) else { return }
        openFolder(path)
    }
    private func openFolder(_ path: String) {
        status.stringValue = "正在挂载 Ubuntu 文件夹…"
        bridge?.openFolder(path) { [weak self] result in
            switch result {
            case .success(let url):
                self?.status.stringValue = "已挂载 " + path
                // Finder owns browsing the volume. The launcher opens only its local
                // mountpoint directory and never opens or reads a mounted file.
                NSWorkspace.shared.open(url.deletingLastPathComponent(), configuration: NSWorkspace.OpenConfiguration())
            case .failure(let error): self?.showError(error)
            }
        }
    }
    @objc private func ejectFolder() {
        bridge?.ejectFolder { [weak self] result in
            switch result {
            case .success: self?.status.stringValue = "Ubuntu 文件夹已推出"
            case .failure(let error): self?.showError(error)
            }
        }
    }
    @objc private func volumeUnmounted(_ note: Notification) {
        if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { bridge?.volumeDidUnmount(url) }
    }
    private func showError(_ error: Error) {
        status.stringValue = error.localizedDescription
        status.toolTip = error.localizedDescription
    }

    private func launch(_ request: LaunchRequest?, _ label: String) {
        guard !changingHost, !shuttingDown else { return }
        guard let bridge else { connectionSettings(); return }
        actionCount += 1
        status.stringValue = request == nil ? "正在连接已有窗口…" : "正在打开 \(label)…"
        bridge.launch(request) { [weak self] result in
            guard let self else { return }
            self.actionCount -= 1
            switch result {
            case .success:
                self.status.stringValue = request == nil ? "已重新连接窗口" : "已将 \(label) 的启动请求发给 Ubuntu"
                self.status.toolTip = nil
            case .failure(let error): self.showError(error)
            }
        }
    }

    private func initialRequest() -> LaunchRequest? {
        var args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
        if args.isEmpty { return nil }
        let mode = args.first == "--wayland" ? "wayland" : "x11"
        if mode == "wayland" { args.removeFirst() }
        if args == ["--terminal"] { openTerminal(); return nil }
        if args == ["--mac-terminal"] { openMacTerminal(); return nil }
        if args == ["--reconnect"] { reconnect(); return nil }
        if args.count == 2, args[0] == "--folder" { openFolder(args[1]); return nil }
        guard args.count >= 2, ["--launch", "--executable"].contains(args[0]) else {
            showError(BridgeError("启动参数支持 --terminal、--mac-terminal、--reconnect、--launch 桌面 ID 和 --executable 绝对路径。")); return nil
        }
        let id = args[0] == "--launch" ? args[1] : nil, executable = args[0] == "--executable" ? args[1] : nil
        let paths = Array(args.dropFirst(2))
        guard executable?.hasPrefix("/") != false, paths.allSatisfy({ $0.hasPrefix("/") }) else {
            showError(BridgeError("文件和可执行文件须使用 Ubuntu 上的绝对路径。")); return nil
        }
        return LaunchRequest(id: id, executable: executable, files: paths, mode: mode)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shuttingDown || changingHost { return .terminateCancel }
        guard let bridge else { return .terminateNow }
        shuttingDown = true
        bridge.shutdown { [weak self] result in
            switch result {
            case .success: NSApp.reply(toApplicationShouldTerminate: true)
            case .failure(let error):
                self?.shuttingDown = false
                self?.showError(error)
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppPicker()
app.delegate = delegate
app.run()
