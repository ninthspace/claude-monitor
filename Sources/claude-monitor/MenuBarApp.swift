import AppKit
import MonitorCore

/// The menu-bar item: a title with the waiting count, and one menu row per live session.
final class MenuBarController: NSObject, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let monitor: Monitor
    var wakeObserver: WakeObserver?
    let focus = FocusController()
    let focusQueue = DispatchQueue(label: "claude-monitor.focus")
    var latest = Snapshot.empty
    /// The items the menu shows now.
    var shownItems: [MenuItemModel] = []
    var menuOpen = false
    var rebuildWhenClosed = false
    /// The right-aligned tab stop each row's badge ends at, shared so the badges line up.
    var badgeTab: CGFloat = 0
    /// Tab titles and tabless sessions by pid: read when the menu opens, when the sessions change, and once a minute.
    var tabs = TabRead()
    let titleQueue = DispatchQueue(label: "claude-monitor.titles")
    /// The read made when the menu is clicked runs here, so it never waits behind a background read.
    let openTitleQueue = DispatchQueue(label: "claude-monitor.titles.open", attributes: .concurrent)
    /// Numbers each title read; a result is applied only if no later read has started.
    var titleGeneration = 0
    let updates: UpdateController

    init(monitor: Monitor, home: URL) {
        self.monitor = monitor
        updates = UpdateController(home: home)
        super.init()
        updates.onChange = { [weak self] in
            guard let self else { return }
            self.render(self.latest)
        }
        statusItem.menu = NSMenu()
        statusItem.menu?.delegate = self
        render(Snapshot.empty)
        monitor.onSnapshot = { [weak self] snapshot in
            DispatchQueue.main.async { self?.received(snapshot) }
        }
        wakeObserver = WakeObserver(center: NSWorkspace.shared.notificationCenter) { [weak monitor] in
            monitor?.sweepNowAsync()
        }
        monitor.start()
        updates.start()
    }

    func render(_ snapshot: Snapshot) {
        latest = snapshot
        refreshTitlesIfDue(snapshot)
        focus.keepMessages(for: Set(snapshot.sessions.map(\.pid)))
        SessionsFile.write(
            SessionsFile.encode(
                snapshot: snapshot, titles: tabs.titles, appPid: ProcessInfo.processInfo.processIdentifier, now: Date()),
            to: monitor.monitorDirectory)
        if let button = statusItem.button {
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.image = snapshot.title.count.map(Self.waitingPill) ?? Self.restingMark
            button.imagePosition = .imageOnly
            button.toolTip = snapshot.title.count.map { "Claude Monitor: \($0) waiting" } ?? "Claude Monitor"
        }
        guard let menu = statusItem.menu else { return }
        let items = MenuBuilder.items(
            snapshot: snapshot, messages: focus.messages, titles: tabs.titles, tabless: tabs.tabless, update: updates.state,
            version: updates.installed?.version)
        switch MenuBuilder.update(from: shownItems, to: items, menuOpen: menuOpen) {
        case .none: return
        case .inPlace: updateInPlace(menu, items)
        case .rebuild: rebuild(menu, items)
        case .deferred: rebuildWhenClosed = true; return
        }
        shownItems = items
    }

    func rebuild(_ menu: NSMenu, _ items: [MenuItemModel]) {
        badgeTab = Self.badgeTab(items)
        menu.removeAllItems()
        for item in items {
            switch item {
            case .session(let line):
                let menuItem = NSMenuItem(title: line.title, action: #selector(rowClicked(_:)), keyEquivalent: "")
                menuItem.target = self
                configure(menuItem, line)
                menu.addItem(menuItem)
                if let message = line.message {
                    let note = NSMenuItem(title: message, action: nil, keyEquivalent: "")
                    note.indentationLevel = 1
                    note.isEnabled = false
                    menu.addItem(note)
                }
            case .info(let text):
                let menuItem = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                menuItem.isEnabled = false
                menu.addItem(menuItem)
            case .command(let command, let text, let enabled):
                let menuItem = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                configure(menuItem, command, enabled: enabled)
                menu.addItem(menuItem)
            case .separator:
                menu.addItem(.separator())
            case .quit:
                menu.addItem(NSMenuItem(title: "Quit Claude Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
            }
        }
    }

    /// Same shape: walk the menu items alongside the models and change only their text.
    func updateInPlace(_ menu: NSMenu, _ items: [MenuItemModel]) {
        badgeTab = Self.badgeTab(items)
        var index = 0
        for item in items {
            guard index < menu.items.count else { return }
            let menuItem = menu.items[index]
            switch item {
            case .session(let line):
                configure(menuItem, line)
                if let message = line.message {
                    index += 1
                    if index < menu.items.count { menu.items[index].title = message }
                }
            case .info(let text):
                menuItem.title = text
            case .command(let command, let text, let enabled):
                menuItem.title = text
                configure(menuItem, command, enabled: enabled)
            case .separator, .quit:
                break
            }
            index += 1
        }
    }

    /// A command item: clickable only when enabled, since the menu enables any item with an action.
    func configure(_ item: NSMenuItem, _ command: MenuCommand, enabled: Bool) {
        item.representedObject = command.rawValue
        item.target = self
        item.action = enabled ? #selector(commandClicked(_:)) : nil
    }

    @objc func commandClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = MenuCommand(rawValue: raw) else { return }
        // After the menu has closed, so an alert doesn't open over it.
        DispatchQueue.main.async { [weak self] in
            switch command {
            case .checkForUpdates: self?.updates.checkByHand()
            case .installUpdate: self?.updates.installByHand()
            }
        }
    }

    /// Dot, title, suffix, detail, badge and tooltip of a session item.
    func configure(_ item: NSMenuItem, _ line: SessionLine) {
        item.representedObject = NSNumber(value: line.row.pid)
        item.toolTip = line.tooltip
        item.image = Self.dot(line.style, twoLine: line.subtitle != nil)
        item.attributedTitle = Self.attributedTitle(line, tab: badgeTab)
        item.badge = nil
        if #available(macOS 14.4, *) { item.subtitle = nil }
    }

    /// The row's title: first line, badge at the right-aligned tab stop `tab`, and the tab title below.
    static func attributedTitle(_ line: SessionLine, tab: CGFloat) -> NSAttributedString {
        let title = firstLine(line)
        let font = titleFont(line.style)
        if let text = MenuBuilder.badgeText(line) {
            let attachment = NSTextAttachment()
            let image = badgeImage(text)
            attachment.image = image
            // Centre the capsule on the capitals of the title.
            attachment.bounds = NSRect(
                x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(),
                width: image.size.width, height: image.size.height)
            title.append(NSAttributedString(string: "\t", attributes: [.font: font]))
            title.append(NSAttributedString(attachment: attachment))
        }
        // The tab title goes on a second line of the item's own title rather than in `subtitle`: AppKit
        // sizes a long `subtitle` as if it wrapped, making that row taller and dropping its dot.
        if let subtitle = line.subtitle {
            title.append(NSAttributedString(string: "\n" + subtitle, attributes: [
                .font: subtitleFont, .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: tab)]
        title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
        return title
    }

    static func titleFont(_ style: SessionStyle) -> NSFont {
        let size = NSFont.menuFont(ofSize: 0).pointSize
        return style == .waiting ? NSFont.boldSystemFont(ofSize: size) : NSFont.menuFont(ofSize: size)
    }

    /// The directory, suffix and detail: the row's first line without its badge.
    static func firstLine(_ line: SessionLine) -> NSMutableAttributedString {
        let size = NSFont.menuFont(ofSize: 0).pointSize
        let title = NSMutableAttributedString(string: line.title, attributes: [.font: titleFont(line.style)])
        let secondary: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor]
        if let suffix = line.suffix { title.append(NSAttributedString(string: " " + suffix, attributes: secondary)) }
        if let detail = line.detail {
            var attributes = secondary
            if line.style == .waiting { attributes[.foregroundColor] = NSColor.systemOrange }
            title.append(NSAttributedString(string: "  " + detail, attributes: attributes))
        }
        return title
    }

    /// Where every row's badge ends: right of the widest first line plus a gap and the widest badge, and
    /// no further left than the widest tab title, so the badges share one right edge.
    static func badgeTab(_ items: [MenuItemModel]) -> CGFloat {
        var first: CGFloat = 0, badge: CGFloat = 0, subtitle: CGFloat = 0
        for case .session(let line) in items {
            first = max(first, firstLine(line).size().width)
            if let text = MenuBuilder.badgeText(line) { badge = max(badge, badgeImage(text).size.width) }
            if let text = line.subtitle {
                subtitle = max(subtitle, NSAttributedString(string: text, attributes: [.font: subtitleFont]).size().width)
            }
        }
        return max(first + 24 + badge, subtitle).rounded(.up)
    }

    static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// The badge: `text` in a grey capsule, redrawn in the menu's current appearance.
    static func badgeImage(_ text: String) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: NSColor.labelColor]
        let textSize = NSAttributedString(string: text, attributes: attributes).size()
        let height: CGFloat = 18
        let size = NSSize(width: max(height, (textSize.width + 14).rounded(.up)), height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            let origin = NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2)
            NSAttributedString(string: text, attributes: attributes).draw(at: origin)
            return true
        }
        // VoiceOver reads the count, as it did from the system badge.
        image.accessibilityDescription = text
        return image
    }

    static let subtitleFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    /// The eight-pointed star: four strokes through a centre, filling `rect`.
    static func drawMark(in rect: NSRect, color: NSColor, lineWidth: CGFloat) {
        let centre = NSPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width / 2 - lineWidth / 2
        let path = NSBezierPath()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        for angle in [90.0, 45.0, 0.0, -45.0] {
            let radians = angle * .pi / 180
            let dx = radius * CGFloat(cos(radians)), dy = radius * CGFloat(sin(radians))
            path.move(to: NSPoint(x: centre.x - dx, y: centre.y - dy))
            path.line(to: NSPoint(x: centre.x + dx, y: centre.y + dy))
        }
        color.setStroke()
        path.stroke()
    }

    /// At rest: the star alone, in orange.
    static let restingMark: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            drawMark(in: rect.insetBy(dx: 1, dy: 1), color: .systemOrange, lineWidth: 1.7)
            return true
        }
        image.isTemplate = false
        return image
    }()

    /// When sessions wait: an orange rounded pill holding the mark and the count in white.
    static func waitingPill(_ count: Int) -> NSImage {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let text = NSAttributedString(string: "\(count)", attributes: [
            .font: font, .foregroundColor: NSColor.white,
        ])
        let textSize = text.size()
        let height: CGFloat = 17, mark: CGFloat = 11, padding: CGFloat = 6, gap: CGFloat = 4
        let width = (padding + mark + gap + textSize.width + padding).rounded(.up)
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            drawMark(in: NSRect(x: padding, y: (height - mark) / 2, width: mark, height: mark), color: .white, lineWidth: 1.6)
            text.draw(at: NSPoint(x: padding + mark + gap, y: (height - textSize.height) / 2))
            return true
        }
        image.isTemplate = false
        return image
    }

    static var dots: [String: NSImage] = [:]

    /// The state dot: filled orange (waiting), filled teal (a subagent or background shell running),
    /// filled blue (busy), an empty grey ring otherwise. macOS
    /// centres an item's image across all its lines, so for a row with a tab title on its second line
    /// the image is as tall as both lines and the dot is drawn level with the first.
    static func dot(_ style: SessionStyle, twoLine: Bool) -> NSImage {
        let key = "\(style.rawValue)-\(twoLine)"
        if let cached = dots[key] { return cached }
        let layout = NSLayoutManager()
        let titleLine = layout.defaultLineHeight(for: NSFont.menuFont(ofSize: 0))
        let subtitleLine = layout.defaultLineHeight(for: subtitleFont)
        // StageKeeper's menu dots: a 12-point image with a 10-point dot (Palette.dot, 1-point inset).
        let box: CGFloat = 12
        let height = twoLine ? (titleLine + subtitleLine).rounded(.up) : box
        let image = NSImage(size: NSSize(width: box, height: height), flipped: true) { _ in
            let top = twoLine ? (titleLine - box) / 2 : 0
            let rect = NSRect(x: 0, y: top, width: box, height: box).insetBy(dx: 1, dy: 1)
            switch style {
            case .waiting:
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: rect).fill()
            case .background:
                NSColor.systemTeal.setFill()
                NSBezierPath(ovalIn: rect).fill()
            case .busy:
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: rect).fill()
            case .idle, .other:
                NSColor.secondaryLabelColor.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
        dots[key] = image
        return image
    }

    /// Called by AppKit just before the menu appears: sweep the sessions and read the tab titles now,
    /// so a closed or renamed tab shows at once. Titles are waited for at most 0.8 s; a slower
    /// read keeps the previous titles until it arrives, and is then applied by the usual update rules.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let snapshot = monitor.sweepNow()
        latest = snapshot
        titleRefresh.read(TitleRefresh.states(snapshot), at: Date())
        titleGeneration += 1
        let generation = titleGeneration
        if let fresh = TabTitles.fetch(
            snapshot: snapshot, runner: OsascriptRunner(), previous: tabs, within: 0.8, on: openTitleQueue,
            late: { [weak self] late in
                DispatchQueue.main.async { self?.applyTitles(late, generation: generation) }
            })
        {
            tabs = fresh
        }
        menuOpen = false
        render(snapshot)
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
    }

    var titleRefresh = TitleRefresh.Tracker()

    /// Fetches titles in the background when the set of sessions changes, when a session's state changes
    /// (at most once a second), and otherwise once a minute, so they are usually in place before the menu
    /// opens and reach `sessions.json` soon after Claude renames a tab.
    func refreshTitlesIfDue(_ snapshot: Snapshot) {
        guard titleRefresh.shouldRead(TitleRefresh.states(snapshot), now: Date()) else { return }
        fetchTitles()
    }

    /// Reads tab titles from each terminal app with a live session, off the main thread, then re-renders.
    /// An app whose script fails (for example, Automation denied) keeps the titles it had.
    func fetchTitles() {
        titleGeneration += 1
        let generation = titleGeneration
        let snapshot = latest
        let previous = tabs
        titleQueue.async { [weak self] in
            let read = TabTitles.fetch(snapshot: snapshot, runner: OsascriptRunner(), previous: previous)
            DispatchQueue.main.async { self?.applyTitles(read, generation: generation) }
        }
    }

    /// Applies a read's titles unless a later read has started since.
    func applyTitles(_ read: TabRead, generation: Int) {
        guard generation == titleGeneration, read != tabs else { return }
        tabs = read
        render(latest)
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        guard rebuildWhenClosed else { return }
        rebuildWhenClosed = false
        // AppKit sends the chosen item's action after `menuDidClose`; rebuild only once it has gone out.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.render(self.latest)
        }
    }

    /// Focuses the session's terminal on a background queue; osascript can wait on a permission prompt.
    /// Links received before the first sweep, held until it arrives.
    var focusLinks = FocusURL.Queue()
    var swept = false

    func received(_ snapshot: Snapshot) {
        render(snapshot)
        guard !swept else { return }
        swept = true
        focusLinks.snapshotArrived(snapshot, focus: focusSession, log: { message in NSLog("%@", message) })
        for url in folderLinks { openFolder(url) }
        folderLinks = []
    }

    /// Folder links received before the first sweep, held until it arrives.
    var folderLinks: [URL] = []

    /// `claude-monitor://focus/<pid>` links, from `claude-monitor focus <pid>` and other tools, and
    /// `claude-monitor://open?path=<folder>` links, from pages that list folders.
    func open(_ url: URL) {
        if url.host == FolderURL.host {
            if swept { openFolder(url) } else { folderLinks.append(url) }
            return
        }
        focusLinks.receive(url, snapshot: swept ? latest : nil, focus: focusSession, log: { message in NSLog("%@", message) })
    }

    func openFolder(_ url: URL) {
        let installed = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal"].compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                TerminalApp(bundlePath: $0.path, name: $0.deletingPathExtension().lastPathComponent, bundleIdentifier: id)
            }
        }
        let action = FolderURL.action(
            url, snapshot: latest, home: FileManager.default.homeDirectoryForCurrentUser, installed: installed)
        switch action {
        case .focus(let session): focusSession(session, latest.terminals[session.pid], latest.ttys[session.pid])
        case .ignore(let reason): NSLog("%@", reason)
        case .open(let path, let app):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = FolderURL.openArguments(path: path, app: app)
            do { try process.run() } catch { NSLog("Could not open %@: %@", path, error.localizedDescription) }
        }
    }

    func focusSession(_ session: Session, _ app: TerminalApp?, _ tty: String?) {
        focusQueue.async { [weak self] in
            guard let self else { return }
            let before = self.focus.messages
            self.focus.focus(pid: session.pid, app: app, tty: tty)
            if self.focus.messages != before {
                DispatchQueue.main.async { self.render(self.latest) }
            }
        }
    }

    @objc func rowClicked(_ sender: NSMenuItem) {
        guard let pid = (sender.representedObject as? NSNumber)?.int32Value else { return }
        if tabs.tabless.contains(pid), let session = latest.sessions.first(where: { $0.pid == pid }) {
            // After the menu has closed, so the alert doesn't open over it.
            DispatchQueue.main.async { [weak self] in self?.offerToEnd(session) }
            return
        }
        let app = latest.terminals[pid]
        let tty = latest.ttys[pid]
        focusQueue.async { [weak self] in
            guard let self else { return }
            let before = self.focus.messages
            self.focus.focus(pid: pid, app: app, tty: tty)
            if self.focus.messages != before {
                DispatchQueue.main.async { self.render(self.latest) }
            }
        }
    }
}

extension MenuBarController {
    /// Asks before ending a session whose terminal tab is gone, then sends it SIGTERM, as closing its
    /// tab would have. The session is looked up again first, so a pid reused since the menu opened is
    /// never signalled.
    func offerToEnd(_ session: Session) {
        let name = session.name ?? URL(fileURLWithPath: session.cwd).lastPathComponent
        let alert = NSAlert()
        alert.messageText = "End the Claude session \u{201C}\(name)\u{201D}?"
        alert.informativeText = """
            No terminal tab shows this session, so it can't be brought to the front. \
            Ending it stops its Claude process (pid \(session.pid)) in \(session.cwd).
            """
        alert.addButton(withTitle: "End Session")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let current = monitor.sweepNow()
        guard current.sessions.contains(where: { $0.pid == session.pid && $0.sessionId == session.sessionId }) else {
            return
        }
        if kill(session.pid, SIGTERM) != 0 {
            NSLog("claude-monitor: could not end pid %d: %s", session.pid, strerror(errno))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.monitor.sweepNowAsync() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        controller = MenuBarController(monitor: Monitor(home: home, processes: SystemProcessTable()), home: home)
        for url in pendingURLs { controller?.open(url) }
        pendingURLs = []
    }

    /// Links that arrive before the controller exists (the link that launched the app).
    var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let controller { controller.open(url) } else { pendingURLs.append(url) }
        }
    }
}

/// Runs the menu-bar app until it quits.
func runMenuBar() -> Never {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
    exit(0)
}
