import AppKit
import MonitorCore

/// Draws a picture of the menu-bar item and its open menu for made-up sessions, with the app's own
/// rows, dots, badges and star, for the README. Nothing is read from this machine.
enum Screenshot {
    /// Made-up sessions: (directory, name, status, subagents, background shells, tab title).
    static let samples: [(String, String?, String, Int, Int, String)] = [
        ("api-gateway", nil, "waiting", 0, 0, "Review the rate-limit change"),
        ("billing-service", nil, "waiting", 0, 0, "Fix invoice rounding"),
        ("web-app", nil, "busy", 3, 1, "Add search to the dashboard"),
        ("data-pipeline", nil, "busy", 2, 0, "Backfill March events"),
        ("docs-site", nil, "idle", 0, 1, "Draft the release notes"),
        ("mobile-app", "mobile-app-4c", "idle", 0, 0, "Offline sync"),
        ("mobile-app", "mobile-app-9a", "idle", 0, 0, "Push notifications"),
    ]

    static func items() -> [MenuItemModel] {
        var sessions: [Session] = []
        var counts: [String: SubagentCount] = [:]
        var background: [String: [String]] = [:]
        var titles: [Int32: String] = [:]
        for (index, sample) in samples.enumerated() {
            let pid = Int32(1000 + index), id = "session-\(index)"
            sessions.append(Session(
                pid: pid, sessionId: id, cwd: "/Users/you/code/\(sample.0)", status: sample.2, name: sample.1))
            counts[id] = .count(sample.3)
            if sample.4 > 0 { background[id] = (1...sample.4).map { "Background task \($0)" } }
            titles[pid] = sample.5
        }
        var snapshot = Snapshot.empty
        snapshot.rows = RowModel.rows(sessions, counts: counts, terminals: [:], background: background)
        snapshot.hooksInstalled = true
        snapshot.title = Summary.title(attention: Summary.attentionCount(sessions))
        return MenuBuilder.items(snapshot: snapshot, titles: titles, update: .idle, version: "v0.1.0")
    }

    /// Writes a PNG at twice the point size, in the light or dark appearance.
    static func write(to url: URL, dark: Bool) throws {
        _ = NSApplication.shared
        let items = items()
        let tab = MenuBarController.badgeTab(items)
        let titleX: CGFloat = 32, inset: CGFloat = 6, menuWidth = titleX + tab + 16
        let layout = NSLayoutManager()
        let titleLine = layout.defaultLineHeight(for: NSFont.menuFont(ofSize: 0))
        let subtitleLine = layout.defaultLineHeight(for: MenuBarController.subtitleFont)

        func height(_ item: MenuItemModel) -> CGFloat {
            switch item {
            case .session(let line): return (line.subtitle == nil ? titleLine : titleLine + subtitleLine) + 6
            case .separator: return 11
            case .info, .command, .quit: return titleLine + 6
            }
        }
        let barHeight: CGFloat = 26, gap: CGFloat = 6, margin: CGFloat = 20
        let menuHeight = items.map(height).reduce(inset * 2, +)
        let size = NSSize(width: menuWidth + margin * 2, height: barHeight + gap + menuHeight + margin)
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
            // Desktop and menu bar.
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
            NSRect(x: 0, y: size.height - barHeight, width: size.width, height: barHeight).fill()
            let pill = MenuBarController.waitingPill(2)
            let pillX = margin + 8
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: NSRect(x: pillX - 5, y: size.height - barHeight + 2, width: pill.size.width + 10, height: barHeight - 4), xRadius: 5, yRadius: 5).fill()
            pill.draw(at: NSPoint(x: pillX, y: size.height - barHeight + (barHeight - pill.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
            var symbolX = pillX + pill.size.width + 18
            for name in ["wifi", "battery.75percent", "magnifyingglass"] {
                guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) else { continue }
                let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                    symbol.draw(in: rect)
                    NSColor.labelColor.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(at: NSPoint(x: symbolX, y: size.height - barHeight + (barHeight - symbol.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
                symbolX += symbol.size.width + 16
            }

            // The menu.
            let menuRect = NSRect(x: margin, y: margin, width: menuWidth, height: menuHeight)
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 14
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.6 : 0.25)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            (dark ? NSColor(white: 0.19, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
            NSBezierPath(roundedRect: menuRect, xRadius: 10, yRadius: 10).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: menuRect.insetBy(dx: 0.25, dy: 0.25), xRadius: 10, yRadius: 10).stroke()

            var top = menuRect.maxY - inset
            for item in items {
                let h = height(item)
                let rowRect = NSRect(x: menuRect.minX, y: top - h, width: menuWidth, height: h)
                switch item {
                case .session(let line):
                    let dot = MenuBarController.dot(line.style, twoLine: line.subtitle != nil)
                    dot.draw(in: NSRect(x: rowRect.minX + 12, y: rowRect.maxY - 3 - dot.size.height, width: dot.size.width, height: dot.size.height))
                    // The menu gives text without a colour its own; here that is the label colour.
                    let title = NSMutableAttributedString(attributedString: MenuBarController.attributedTitle(line, tab: tab))
                    title.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: title.length)) { value, range, _ in
                        if value == nil { title.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range) }
                    }
                    title.draw(in: NSRect(x: rowRect.minX + titleX, y: rowRect.minY + 3, width: tab + 8, height: h - 6))
                case .separator:
                    NSColor.separatorColor.setFill()
                    NSRect(x: rowRect.minX + 10, y: rowRect.midY, width: menuWidth - 20, height: 1).fill()
                case .info(let text):
                    NSAttributedString(string: text, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor])
                        .draw(at: NSPoint(x: rowRect.minX + titleX, y: rowRect.minY + 3))
                case .command(_, let text, let enabled):
                    NSAttributedString(string: text, attributes: [
                        .font: NSFont.menuFont(ofSize: 0),
                        .foregroundColor: enabled ? NSColor.labelColor : NSColor.secondaryLabelColor,
                    ]).draw(at: NSPoint(x: rowRect.minX + 14, y: rowRect.minY + 3))
                case .quit:
                    NSAttributedString(string: "Quit Claude Monitor", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
                        .draw(at: NSPoint(x: rowRect.minX + 14, y: rowRect.minY + 3))
                }
                top -= h
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
