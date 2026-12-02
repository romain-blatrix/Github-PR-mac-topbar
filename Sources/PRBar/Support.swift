import SwiftUI
import AppKit
import Carbon
import Security
import UserNotifications

// MARK: - Keychain

/// The GitHub token, stored in the login Keychain under the app's bundle identifier.
enum Keychain {
    private static var service: String { Bundle.main.bundleIdentifier ?? "PRBar" }
    private static let account = "github-token"

    private static func query(service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static var base: [String: Any] { query(service: service) }

    static func read() -> String? { read(service: service) }

    private static func read(service: String) -> String? {
        var lookup = Self.query(service: service)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        let token = String(decoding: data, as: UTF8.self)
        return token.isEmpty ? nil : token
    }

    static func save(_ token: String) {
        delete()
        var query = base
        query[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(query as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
    }
}

// MARK: - GitHub CLI

enum GHCLI {
    private static let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    static var path: String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The token `gh auth login` stored. Blocking: call off the main thread.
    static func token() -> String? {
        guard let path else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["auth", "token", "--hostname", "github.com"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

// MARK: - Notifications

enum Notifier {
    /// UserNotifications only works from a real .app bundle (not `swift run`).
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func requestAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Posts a notification. With `imageURL` (an avatar), the image is downloaded and shown
    /// on the notification, the way Mail and Slack show the sender.
    static func post(id: String, title: String, subtitle: String? = nil, body: String, url: URL?, imageURL: URL? = nil) {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        content.threadIdentifier = "prbar"
        if let url { content.userInfo = ["url": url.absoluteString] }

        Task.detached {
            if let imageURL, let attachment = await attachment(from: imageURL, id: id) {
                content.attachments = [attachment]
            }
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private static func attachment(from url: URL, id: String) async -> UNNotificationAttachment? {
        guard let (data, _) = try? await URLSession.shared.data(from: url), data.count > 8 else { return nil }
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let isJPEG = data.starts(with: [0xFF, 0xD8])
        guard isPNG || isJPEG else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PRBarAvatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(40))
        let file = folder.appendingPathComponent("\(safeName)-\(UUID().uuidString).\(isPNG ? "png" : "jpg")")
        do {
            try data.write(to: file)
            // The system moves the file into its own store when the notification is added.
            return try UNNotificationAttachment(identifier: "avatar", url: file, options: nil)
        } catch {
            return nil
        }
    }
}

// MARK: - Formatting

enum RelativeTime {
    private static let dayMonth: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return formatter
    }()

    private static let full: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3600)h" }
        if seconds < 86_400 * 7 { return "\(seconds / 86_400)d" }
        return dayMonth.string(from: date)
    }

    /// Compact elapsed time: "12m", "5h", "3d".
    static func duration(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 3600 { return "\(max(1, seconds / 60))m" }
        if seconds < 86_400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86_400)d"
    }

    /// Time elapsed since `start`, not counting Saturdays and Sundays.
    static func businessAge(since start: Date, now: Date = Date()) -> TimeInterval {
        let calendar = Calendar.current
        var total: TimeInterval = 0
        var cursor = start
        var steps = 0
        while cursor < now && steps < 120 {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            let end = min(calendar.startOfDay(for: tomorrow), now)
            if !calendar.isDateInWeekend(cursor) { total += end.timeIntervalSince(cursor) }
            cursor = end
            steps += 1
        }
        return total
    }

    static func long(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 15 { return "just now" }
        return full.localizedString(for: date, relativeTo: now)
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - Global shortcut

/// A system-wide hot key through Carbon, which needs no Accessibility permission.
final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &eventType, context, &handlerRef)
        let id = EventHotKeyID(signature: OSType(0x5052_4252), id: 1) // "PRBR"
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

/// Opens or closes the menu bar panel by clicking PRBar's own status item.
/// SwiftUI's MenuBarExtra has no API for this.
@MainActor
enum MenuBarPanel {
    static func toggle() {
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBarWindow") {
            if let button = window.contentView?.firstDescendant(of: NSStatusBarButton.self, where: { _ in true }) {
                NSApp.activate()
                button.performClick(nil)
                return
            }
        }
    }
}

extension MenuBarPanel {
    /// Closes the panel if it's currently showing.
    static func close() {
        for window in NSApp.windows where window.isVisible && window is NSPanel {
            let name = String(describing: type(of: window))
            if name.contains("StatusBarWindow") { continue }
            window.orderOut(nil)
        }
    }
}

extension NSView {
    /// Depth-first search of this view and its subviews.
    func firstDescendant<T: NSView>(of type: T.Type, where predicate: (T) -> Bool) -> T? {
        if let view = self as? T, predicate(view) { return view }
        for subview in subviews {
            if let match = subview.firstDescendant(of: type, where: predicate) { return match }
        }
        return nil
    }
}

// MARK: - Menu bar icon

/// PRBar's menu bar glyph: two branches and an arrow back into the base, like the app icon.
/// Without a dot it's a template image, tinted by macOS like any system icon. With a dot it has to
/// carry color, so the glyph is drawn in the menu bar's own text color for the current appearance.
enum MenuBarIcon {
    private static var cache: [String: NSImage] = [:]

    /// Vivid versions of the palette, readable at 5pt on light and dark menu bars.
    static func dotColor(_ severity: Severity) -> NSColor {
        switch severity {
        case .info: return NSColor(rgb: 0x7474F2)
        case .pass: return NSColor(rgb: 0x34C77B)
        case .warn: return NSColor(rgb: 0xF5A524)
        case .fail: return NSColor(rgb: 0xF2445A)
        }
    }

    static func image(dot: Severity?, darkMenuBar: Bool) -> NSImage {
        let key = "\(dot.map { String($0.rawValue) } ?? "none")-\(darkMenuBar)"
        if let cached = cache[key] { return cached }

        let glyphColor: NSColor = dot == nil ? .black : (darkMenuBar ? .white : NSColor.black.withAlphaComponent(0.85))
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            drawGlyph(color: glyphColor)
            if let dot {
                let center = NSPoint(x: 15.2, y: 2.9)
                // Knock out a gap around the dot so it reads against the glyph.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: center.x - 3.7, y: center.y - 3.7, width: 7.4, height: 7.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                dotColor(dot).setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - 2.6, y: center.y - 2.6, width: 5.2, height: 5.2)).fill()
            }
            return true
        }
        image.isTemplate = dot == nil
        cache[key] = image
        return image
    }

    private static func drawGlyph(color: NSColor) {
        color.setStroke()
        color.setFill()

        let line: CGFloat = 1.6
        let ring: CGFloat = 2.1
        func circle(_ x: CGFloat, _ y: CGFloat) {
            let path = NSBezierPath(ovalIn: NSRect(x: x - ring, y: y - ring, width: ring * 2, height: ring * 2))
            path.lineWidth = line
            path.stroke()
        }

        // Left branch: two rings joined by a line.
        circle(4.5, 3.4)
        circle(4.5, 12.6)
        let left = NSBezierPath()
        left.move(to: NSPoint(x: 4.5, y: 3.4 + ring))
        left.line(to: NSPoint(x: 4.5, y: 12.6 - ring))
        left.lineWidth = line
        left.stroke()

        // Right branch: ring, up, curve left, arrow pointing back at the base.
        circle(12.5, 12.6)
        let right = NSBezierPath()
        right.move(to: NSPoint(x: 12.5, y: 12.6 - ring))
        right.line(to: NSPoint(x: 12.5, y: 6.2))
        right.appendArc(withCenter: NSPoint(x: 10.3, y: 6.2), radius: 2.2, startAngle: 0, endAngle: 270, clockwise: true)
        right.line(to: NSPoint(x: 8.6, y: 4.0))
        right.lineWidth = line
        right.lineCapStyle = .round
        right.lineJoinStyle = .round
        right.stroke()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 6.6, y: 4.0))
        arrow.line(to: NSPoint(x: 9.0, y: 2.0))
        arrow.line(to: NSPoint(x: 9.0, y: 6.0))
        arrow.close()
        arrow.fill()
    }
}
