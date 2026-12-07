import SwiftUI
import AppKit

// MARK: - Palette
//
// One accent (people waiting on you) and a three-step status scale. Everything else is system gray.

enum Palette {
    static let accent = dynamic(light: 0x5B5BD6, dark: 0x9496F8)
    static let pass = dynamic(light: 0x23865B, dark: 0x4CC38A)
    static let warn = dynamic(light: 0xB7770A, dark: 0xE8B44C)
    static let fail = dynamic(light: 0xC93A51, dark: 0xF2667E)

    /// The panel's background. Solid on purpose: the system material MenuBarExtra uses
    /// renders differently once the panel window is active, so it looked like it changed color.
    static let surface = dynamic(light: 0xF4F4F6, dark: 0x1C1C1F)
    /// One step above the surface, for floating controls like the action strip.
    static let raised = dynamic(light: 0xFFFFFF, dark: 0x2A2A2F)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
    }

    static func color(_ severity: Severity) -> Color {
        switch severity {
        case .info: return accent
        case .pass: return pass
        case .warn: return warn
        case .fail: return fail
        }
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - Tints and symbols

extension AttentionReason {
    var tint: Color {
        switch self {
        case .reviewRequested, .reReviewRequested, .teamReviewRequested, .mentioned, .teamMentioned, .replied:
            return Palette.accent
        case .changesRequested: return Palette.warn
        case .ciFailing, .conflicts: return Palette.fail
        case .readyToMerge: return Palette.pass
        }
    }
}

extension CIState {
    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .failure: return "xmark.circle.fill"
        case .pending: return "clock.fill"
        case .none: return "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .success: return Palette.pass
        case .failure: return Palette.fail
        case .pending: return .secondary
        case .none: return .secondary
        }
    }
}

extension Review {
    var ringColor: Color {
        switch state {
        case "APPROVED": return Palette.pass
        case "CHANGES_REQUESTED": return Palette.warn
        case "PENDING": return Color.secondary.opacity(0.45)
        default: return .secondary
        }
    }

    var stateLabel: String {
        switch state {
        case "APPROVED": return "approved"
        case "CHANGES_REQUESTED": return "requested changes"
        case "COMMENTED": return "commented"
        case "DISMISSED": return "review dismissed"
        default: return "review pending"
        }
    }
}

// MARK: - Avatar

struct AvatarView: View {
    let url: URL?
    let login: String
    var size: CGFloat = 28

    var body: some View {
        AsyncImage(url: url ?? PullRequest.avatarURL(for: login)) { phase in
            if let image = phase.image {
                image.resizable().interpolation(.high)
            } else {
                ZStack {
                    Circle().fill(Color.secondary.opacity(0.18))
                    Text(String(login.prefix(1)).uppercased())
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

// MARK: - Chips

struct Chip: View {
    let text: String
    var symbol: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text)
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(tint)
    }
}

struct ReasonChip: View {
    let reason: AttentionReason
    var body: some View { Chip(text: reason.label, symbol: reason.symbol, tint: reason.tint) }
}

struct LabelChip: View {
    let label: PRLabel

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color(hex: label.color)).frame(width: 6, height: 6)
            Text(label.name)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

// MARK: - Status

struct CIBadge: View {
    let pr: PullRequest
    var showCount = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: pr.ci.symbol).foregroundStyle(pr.ci.tint)
            if showCount, let text = countText { Text(text) }
        }
        .help(pr.checksTooltip)
    }

    private var countText: String? {
        guard !pr.checks.isEmpty else { return nil }
        switch pr.ci {
        case .failure: return "\(pr.failedChecks.count) failed"
        case .pending: return "\(pr.pendingChecks.count) running"
        case .success: return "\(pr.passedChecks.count)/\(pr.checks.count)"
        case .none: return nil
        }
    }
}

struct ReviewBadge: View {
    let pr: PullRequest

    var body: some View {
        HStack(spacing: 6) {
            if !pr.changeRequests.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                    Text("\(pr.changeRequests.count)")
                }
                .foregroundStyle(Palette.warn)
            }
            if !pr.approvals.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("\(pr.approvals.count)")
                }
                .foregroundStyle(Palette.pass)
            }
            if pr.approvals.isEmpty && pr.changeRequests.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "person.badge.clock")
                    if pr.requestedUsers.count + pr.requestedTeams.count > 0 {
                        Text("\(pr.requestedUsers.count + pr.requestedTeams.count)")
                    }
                }
            }
        }
        .monospacedDigit()
        .help(tooltip)
    }

    private var tooltip: String {
        var lines = pr.reviews.map { "@\($0.login) \($0.stateLabel)" }
        if !pr.requestedUsers.isEmpty { lines.append("Waiting on @" + pr.requestedUsers.joined(separator: ", @")) }
        if !pr.requestedTeams.isEmpty { lines.append("Teams: " + pr.requestedTeams.joined(separator: ", ")) }
        return lines.isEmpty ? "No reviews yet" : lines.joined(separator: "\n")
    }
}

struct DiffStat: View {
    let pr: PullRequest

    var body: some View {
        HStack(spacing: 3) {
            Text("+\(pr.additions)")
            Text("−\(pr.deletions)")
        }
        .monospacedDigit()
        .help("\(pr.additions) additions, \(pr.deletions) deletions")
    }
}

struct ReviewerStack: View {
    let pr: PullRequest

    var body: some View {
        let people = Array(pr.reviewers.prefix(4))
        HStack(spacing: -5) {
            ForEach(people, id: \.login) { reviewer in
                AvatarView(url: reviewer.avatarURL, login: reviewer.login, size: 16)
                    .overlay(Circle().strokeBorder(reviewer.ringColor, lineWidth: reviewer.state == "APPROVED" ? 2 : 1.5))
                    .shadow(color: reviewer.state == "APPROVED" ? Palette.pass.opacity(0.7) : .clear, radius: 3)
                    .overlay(alignment: .bottomTrailing) {
                        if reviewer.state == "APPROVED" {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white, Palette.pass)
                                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                                .offset(x: 3, y: 3)
                        }
                    }
                    .zIndex(reviewer.state == "APPROVED" ? 1 : 0)
                    .help("@\(reviewer.login) \(reviewer.stateLabel)")
            }
            if pr.reviewers.count > 4 {
                Text("+\(pr.reviewers.count - 4)")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.leading, 8)
            }
        }
    }
}

// MARK: - Local view state

/// Stand-in for `@State`, which needs the SwiftUI macro plugin that ships with full Xcode only.
/// Held with `@StateObject`, so it survives view updates the same way.
final class LocalState<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - Layout helpers

/// A list row with hover and selection states, and an optional urgency rail on its leading edge.
struct HoverRow<Content: View>: View {
    @Binding var hovering: Bool
    var selected = false
    /// Color of the urgency rail; nil when nothing needs doing.
    var rail: Color?
    /// Quick actions shown on hover or selection, in a strip inside the row's right edge.
    var actions: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Palette.accent.opacity(0.13) : (hovering ? Color.primary.opacity(0.05) : Color.clear))
            )
            .overlay {
                if let actions, hovering || selected {
                    // One row of buttons in the top-right corner. It floats over the row,
                    // so the content underneath never moves or rewraps.
                    actions
                        .modifier(ActionStripStyle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 5)
                        .padding(.trailing, 6)
                }
            }
            .overlay(alignment: .leading) {
                if let rail {
                    Capsule()
                        .fill(rail)
                        .frame(width: 3)
                        .padding(.vertical, 7)
                        .padding(.leading, 3)
                }
            }
            .padding(.horizontal, 6)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { hovering = $0 }
    }
}

struct SectionHeader: View {
    let title: String
    let count: Int
    var collapsed: Bool?
    var action: (() -> Void)?

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 5) {
                if let collapsed {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                }
                Text(title)
                Text("\(count)").foregroundStyle(.tertiary)
                Spacer()
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .background(Palette.surface)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var tint: Color = .secondary

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Waiting time

struct WaitingBadge: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let age = RelativeTime.businessAge(since: since, now: context.date)
            HStack(spacing: 2) {
                Image(systemName: "hourglass")
                Text(RelativeTime.duration(since: since, now: context.date))
            }
            .font(.system(size: 11, weight: age >= 86_400 ? .semibold : .regular))
            .foregroundStyle(Self.tint(for: age))
            .monospacedDigit()
            .help("Waiting since \(RelativeTime.long(since)) (weekends not counted for the color)")
        }
    }

    /// Under a working day: neutral. One to three working days: orange. Longer: red.
    static func tint(for businessAge: TimeInterval) -> Color {
        if businessAge >= 3 * 86_400 { return Palette.fail }
        if businessAge >= 86_400 { return Palette.warn }
        return .secondary
    }
}

// MARK: - Failing checks

struct FailingChecksLine: View {
    let pr: PullRequest

    var body: some View {
        let names = pr.failedChecks.map(\.name)
        if !names.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "xmark.octagon.fill")
                Text(names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : ""))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.fail)
            .help(names.joined(separator: "\n"))
        }
    }
}

// MARK: - Quick actions

struct QuickActionButton: View {
    let symbol: String
    let help: String
    var height: CGFloat = 17
    /// Color of the icon and its highlight while hovered.
    var tint: Color = Palette.accent
    let action: () -> Void
    @StateObject private var hover = LocalState(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: height < 15 ? 10 : 11, weight: .medium))
                .foregroundStyle(hover.value ? tint : Color.secondary)
                .frame(width: 22, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hover.value ? tint.opacity(0.15) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(QuickActionPressStyle())
        .onHover { hover.value = $0 }
        .animation(.easeOut(duration: 0.1), value: hover.value)
        .help(help)
    }
}

/// Dims and slightly shrinks the button while pressed, so a click visibly lands.
private struct QuickActionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
    }
}

struct QuickActions: View {
    let pr: PullRequest?
    var onDone: (() -> Void)?
    @EnvironmentObject var store: Store

    var body: some View {
        let buttonHeight: CGFloat = 20
        HStack(spacing: 1) {
            if let pr {
                QuickActionButton(symbol: "checklist", help: "Open checks (K)", height: buttonHeight) { store.openChecks(pr) }
                QuickActionButton(symbol: "terminal", help: "Copy “\(pr.checkoutCommand)” (C)", height: buttonHeight) { store.copyCheckout(pr) }
                QuickActionButton(symbol: "arrow.triangle.branch", help: "Copy branch name (B)", height: buttonHeight) { store.copyBranch(pr) }
            }
            if let onDone {
                QuickActionButton(symbol: "checkmark.circle", help: "Mark as done (E)", height: buttonHeight,
                                  tint: Palette.pass, action: onDone)
            }
        }
    }
}

private struct ActionStripStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(2)
            // A solid control surface with a hairline edge reads as part of the row,
            // where frosted glass and a drop shadow looked detached from it.
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Palette.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.06), radius: 1, y: 0.5)
    }
}

struct DisclosureButton: View {
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(expanded ? "Hide details (←)" : "Show checks and reviewers (→ or Space)")
    }
}

// MARK: - Details

struct PRDetails: View {
    let pr: PullRequest
    @EnvironmentObject var store: Store

    let checkLimit = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !pr.reviewers.isEmpty || !pr.requestedTeams.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    DetailTitle(title: "Reviewers", trailing: reviewSummary)
                    ForEach(pr.reviewers, id: \.login) { reviewer in
                        HStack(spacing: 6) {
                            AvatarView(url: reviewer.avatarURL, login: reviewer.login, size: 16)
                            Text("@\(reviewer.login)").foregroundStyle(.primary)
                            Spacer()
                            Text(reviewer.stateLabel)
                                .foregroundStyle(reviewer.state == "PENDING" ? Color.secondary : reviewer.ringColor)
                        }
                    }
                    ForEach(pr.requestedTeams, id: \.self) { team in
                        HStack(spacing: 6) {
                            Image(systemName: "person.3.fill").frame(width: 16)
                            Text(team).foregroundStyle(.primary)
                            Spacer()
                            Text("review pending")
                        }
                    }
                }
            }

            if !pr.checks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    DetailTitle(title: "Checks", trailing: "\(pr.passedChecks.count) of \(pr.checks.count) passed")
                    ForEach(Array(pr.sortedChecks.prefix(checkLimit).enumerated()), id: \.offset) { _, check in
                        Button {
                            store.open(check.url ?? pr.checksURL)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: check.state.symbol)
                                    .foregroundStyle(check.state.tint)
                                    .frame(width: 16)
                                Text(check.name)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.system(size: 9))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if pr.checks.count > checkLimit {
                        Button("Show all \(pr.checks.count) checks") { store.openChecks(pr) }
                            .buttonStyle(.link)
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                Text(pr.branch)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Text("Opened \(RelativeTime.long(pr.createdAt))")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.045)))
        .padding(.top, 2)
    }

    private var reviewSummary: String {
        var parts: [String] = []
        if !pr.approvals.isEmpty { parts.append("\(pr.approvals.count) approved") }
        if !pr.changeRequests.isEmpty { parts.append("\(pr.changeRequests.count) changes requested") }
        let pending = pr.reviewers.filter { $0.state == "PENDING" }.count + pr.requestedTeams.count
        if pending > 0 { parts.append("\(pending) pending") }
        return parts.joined(separator: " · ")
    }
}

private struct DetailTitle: View {
    let title: String
    let trailing: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text(trailing)
        }
        .foregroundStyle(.tertiary)
    }
}
