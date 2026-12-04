import AppKit

enum LibrarySection: Int {
    case all, terminals
    var title: String { self == .all ? "所有应用" : "终端" }
}

private func symbol(_ name: String) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)
}

private final class NavigationButton: NSButton {
    init(_ title: String, _ icon: String) {
        super.init(frame: .zero)
        self.title = ""
        alternateTitle = ""
        bezelStyle = .accessoryBarAction
        isBordered = true
        showsBorderOnlyWhileMouseInside = true
        controlSize = .large
        setAccessibilityTitle(title)
        let glyph = NSImageView()
        glyph.image = symbol(icon)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        glyph.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        for child in [glyph, label] {
            child.setAccessibilityElement(false)
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor), glyph.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
        ])
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PickerView: NSView {
    let search = NSSearchField()
    let table = NSTableView()
    let status = NSTextField(labelWithString: "")
    let openButton = NSButton(title: "打开", target: nil, action: nil)
    let title = NSTextField(labelWithString: LibrarySection.all.title)
    private let host = NSTextField(labelWithString: "")
    private let all = NavigationButton("所有应用", "square.grid.2x2")
    private let terminals = NavigationButton("终端", "terminal")
    private let files = NavigationButton("Finder 文件…", "folder")
    private let settings = NavigationButton("连接设置…", "slider.horizontal.3")
    private let sidebar = NSView()
    private let sideContent = NSView()
    private var sidebarMaterial: NSView?
    var onSection: ((LibrarySection) -> Void)?
    var onFiles: (() -> Void)?
    var onSettings: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let mark = NSImageView(image: NSApp.applicationIconImage)
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.setAccessibilityElement(false)
        let brand = NSTextField(labelWithString: "Ubuntu")
        brand.font = .systemFont(ofSize: 17, weight: .semibold)
        host.font = .systemFont(ofSize: 11)
        host.textColor = .secondaryLabelColor
        host.lineBreakMode = .byTruncatingMiddle
        let identity = NSStackView(views: [brand, host])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 1
        let heading = NSStackView(views: [mark, identity])
        heading.spacing = 8
        mark.widthAnchor.constraint(equalToConstant: 33).isActive = true
        mark.heightAnchor.constraint(equalTo: mark.widthAnchor).isActive = true

        for (index, button) in [all, terminals, files, settings].enumerated() {
            button.target = self
            button.action = #selector(navigate(_:))
            button.tag = index
        }
        let sections = NSStackView(views: [all, terminals])
        let actions = NSStackView(views: [files, settings])
        for group in [sections, actions] {
            group.orientation = .vertical
            group.alignment = .leading
            for view in group.arrangedSubviews { view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
            group.spacing = 3
        }
        addSubview(sidebar)
        updateMaterial()
        for v in [heading, sections, actions] { sideContent.addSubview(v) }
        title.font = .systemFont(ofSize: 25, weight: .bold)
        search.placeholderString = "搜索名称或关键词"
        search.setAccessibilityLabel("搜索 Ubuntu 应用")
        search.sendsSearchStringImmediately = true
        search.controlSize = .large

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("apps"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 40
        table.style = .inset
        table.backgroundColor = .clear
        table.setAccessibilityLabel("Ubuntu 应用列表")
        scroll.documentView = table

        let divider = NSBox()
        divider.boxType = .separator
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large
        openButton.isEnabled = false
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [title, search, scroll, divider, status, openButton] { addSubview(v) }
        for v in [sidebar, heading, sections, actions, title, search, scroll, divider, status, openButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            sidebar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            sidebar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            sidebar.widthAnchor.constraint(equalToConstant: 165),
            heading.topAnchor.constraint(equalTo: sideContent.topAnchor, constant: 18),
            heading.leadingAnchor.constraint(equalTo: sideContent.leadingAnchor, constant: 15),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: sideContent.trailingAnchor, constant: -9),
            sections.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 23),
            sections.leadingAnchor.constraint(equalTo: sideContent.leadingAnchor, constant: 10),
            sections.trailingAnchor.constraint(equalTo: sideContent.trailingAnchor, constant: -10),
            actions.leadingAnchor.constraint(equalTo: sections.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: sections.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: sideContent.bottomAnchor, constant: -12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 15),
            title.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 23),
            search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 9),
            scroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            scroll.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -4),
            divider.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            openButton.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 9),
            openButton.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            openButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            openButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 68),
            status.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -8)
        ])
        setSection(.all)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func updateMaterial() {
        sideContent.removeFromSuperview()
        sidebarMaterial?.removeFromSuperview()
        let material: NSView
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 17
            glass.contentView = sideContent
            material = glass
        } else {
            let background = NSVisualEffectView()
            background.material = .sidebar
            background.blendingMode = .withinWindow
            background.wantsLayer = true
            background.layer?.cornerRadius = 14
            background.layer?.masksToBounds = true
            background.addSubview(sideContent)
            sideContent.frame = background.bounds
            sideContent.autoresizingMask = [.width, .height]
            material = background
        }
        sidebar.addSubview(material)
        material.frame = sidebar.bounds
        material.autoresizingMask = [.width, .height]
        sidebarMaterial = material
    }

    func setSection(_ section: LibrarySection) {
        title.stringValue = section.title
        for (index, button) in [all, terminals].enumerated() {
            let selected = section.rawValue == index
            button.showsBorderOnlyWhileMouseInside = !selected
            button.state = selected ? .on : .off
            button.setAccessibilityValue(selected ? "已选中" : "")
        }
    }

    func setWorkstation(_ station: Workstation?) {
        host.stringValue = station == nil ? "尚未连接" : "SSH 工作站"
        host.toolTip = station?.destination
        files.isEnabled = station != nil
    }

    @objc private func navigate(_ sender: NSButton) {
        if let section = LibrarySection(rawValue: sender.tag) { onSection?(section) }
        else if sender === files { onFiles?() } else { onSettings?() }
    }
}

final class ApplicationCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("desktop-entry")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        for v in [icon, name, detail] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), icon.widthAnchor.constraint(equalToConstant: 25), icon.heightAnchor.constraint(equalToConstant: 25),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor), name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            name.centerYAnchor.constraint(equalTo: centerYAnchor), detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        ])
        textField = name
        imageView = icon
    }
    required init?(coder: NSCoder) { fatalError() }

    func display(_ app: RemoteApp, artwork: NSImage?, duplicate: Bool) {
        name.stringValue = app.name
        let categoryIcons: [(String, String, NSColor)] = [
            ("Development", "chevron.left.forwardslash.chevron.right", .systemIndigo), ("Graphics", "paintpalette", .systemPink),
            ("Network", "globe", .systemBlue), ("AudioVideo", "play.rectangle", .systemPurple),
            ("Office", "doc.text", .systemTeal), ("FileManager", "folder", .systemBlue),
            ("Settings", "gearshape", .secondaryLabelColor), ("Game", "gamecontroller", .systemGreen),
            ("Utility", "wrench.and.screwdriver", .systemOrange)]
        let style = categoryIcons.first { app.categories?.contains($0.0) == true }
        icon.image = artwork ?? symbol(app.terminal ? "terminal.fill" : style?.1 ?? "app.dashed")
        icon.contentTintColor = artwork == nil ? (app.terminal ? .systemOrange : style?.2 ?? .secondaryLabelColor) : nil
        detail.stringValue = app.preferred ? "默认终端" : app.source ?? (duplicate ? app.id : "")
        toolTip = app.id
        setAccessibilityLabel([app.name, detail.stringValue].filter { !$0.isEmpty }.joined(separator: "，"))
    }
}
