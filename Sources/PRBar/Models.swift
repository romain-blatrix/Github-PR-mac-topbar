import Foundation

struct Viewer: Equatable, Sendable {
    let login: String
    let avatarURL: URL?
}

enum CIState: Int, Comparable, Sendable {
    case none = 0, success, pending, failure
    static func < (lhs: CIState, rhs: CIState) -> Bool { lhs.rawValue < rhs.rawValue }

    static func summarize(_ checks: [Check], rollup: String?) -> CIState {
        if checks.contains(where: { $0.state == .failure }) { return .failure }
        if checks.contains(where: { $0.state == .pending }) { return .pending }
        if checks.contains(where: { $0.state == .success }) { return .success }
        switch rollup {
        case "SUCCESS": return .success
        case "FAILURE", "ERROR": return .failure
        case "PENDING", "EXPECTED": return .pending
        default: return .none
        }
    }
}

enum ReviewDecision: Sendable {
    case approved, changesRequested, reviewRequired, none

    init(_ raw: String?) {
        switch raw {
        case "APPROVED": self = .approved
        case "CHANGES_REQUESTED": self = .changesRequested
        case "REVIEW_REQUIRED": self = .reviewRequired
        default: self = .none
        }
    }
}

struct Check: Hashable, Sendable {
    let name: String
    let state: CIState
    let url: URL?
}

struct Review: Hashable, Sendable {
    let login: String
    let avatarURL: URL?
    /// APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED, or PENDING for a request with no review yet.
    let state: String
}

/// A submitted review, used to notify about new reviews on the viewer's PRs.
struct ReviewEvent: Hashable, Sendable {
    let login: String
    let avatarURL: URL?
    let state: String
    let submittedAt: Date
    let url: URL?
}

/// A comment on a PR (conversation or inline), used to spot activity since the viewer last looked.
struct CommentEvent: Hashable, Sendable {
    let login: String
    let createdAt: Date
}

struct PRLabel: Hashable, Sendable {
    let name: String
    let color: String
}

struct PullRequest: Identifiable, Hashable, Sendable {
    let id: String
    let number: Int
    let title: String
    let url: URL
    let repo: String
    let author: String
    let authorAvatarURL: URL?
    let isDraft: Bool
    let createdAt: Date
    let updatedAt: Date
    let reviewDecision: ReviewDecision
    let mergeable: String
    let additions: Int
    let deletions: Int
    let branch: String
    let commentCount: Int
    /// The most recent conversation and inline review comments.
    let recentComments: [CommentEvent]
    let labels: [PRLabel]
    let requestedUsers: [String]
    let requestedTeams: [String]
    let reviews: [Review]
    let viewerHasReviewed: Bool
    let ci: CIState
    let checks: [Check]
    /// When each pending review was last requested, keyed "user:<login>" or "team:<slug>" (lowercased).
    let reviewRequestedAt: [String: Date]
    /// Latest review per reviewer, including comment-only reviews.
    let reviewEvents: [ReviewEvent]
    /// Carries one of the labels the user configured as "not ready for review". Set by the store.
    var isHeld = false

    /// A draft, or held back by a label: nobody should be asked to review it yet.
    var isNotReady: Bool { isDraft || isHeld }

    /// Comments by people other than `login` posted after `date`.
    func newComments(since date: Date, excluding login: String) -> Int {
        recentComments.filter {
            $0.createdAt > date && $0.login.caseInsensitiveCompare(login) != .orderedSame
        }.count
    }

    var repoShortName: String { repo.split(separator: "/").last.map(String.init) ?? repo }
    var failedChecks: [Check] { checks.filter { $0.state == .failure } }
    var pendingChecks: [Check] { checks.filter { $0.state == .pending } }
    var passedChecks: [Check] { checks.filter { $0.state == .success } }
    var approvals: [Review] { reviews.filter { $0.state == "APPROVED" } }
    var changeRequests: [Review] { reviews.filter { $0.state == "CHANGES_REQUESTED" } }
    var hasConflicts: Bool { mergeable == "CONFLICTING" }

    /// Still waiting for a review: open, not a draft, not by the viewer, not approved,
    /// and not sent back with changes requested (that one is on the author).
    /// A PR where the viewer's review was asked for always counts.
    func needsReview(by login: String) -> Bool {
        if isReviewRequested(from: login) { return true }
        return !isNotReady && !isAuthored(by: login) && !isApproved && reviewDecision != .changesRequested
    }

    var isApproved: Bool {
        reviewDecision == .approved || (reviewDecision == .none && !approvals.isEmpty && changeRequests.isEmpty)
    }

    func isAuthored(by login: String) -> Bool {
        author.caseInsensitiveCompare(login) == .orderedSame
    }

    func hasLabel(named name: String) -> Bool {
        labels.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func isReviewRequested(from login: String) -> Bool {
        requestedUsers.contains { $0.caseInsensitiveCompare(login) == .orderedSame }
    }

    /// When the viewer's review was requested, directly or else through one of the requested teams.
    func requestTime(for login: String) -> Date? {
        if let direct = reviewRequestedAt["user:" + login.lowercased()] { return direct }
        return requestedTeams.compactMap { reviewRequestedAt["team:" + $0.lowercased()] }.max()
    }

    /// Since when this PR has been waiting on reviewers: the oldest pending request, else its creation date.
    var waitingSince: Date? {
        guard !isNotReady, !isApproved else { return nil }
        let keys = requestedUsers.map { "user:" + $0.lowercased() } + requestedTeams.map { "team:" + $0.lowercased() }
        return keys.compactMap { reviewRequestedAt[$0] }.min() ?? createdAt
    }

    var checkoutCommand: String { "gh pr checkout \(number) -R \(repo)" }

    var checksURL: URL { url.appendingPathComponent("checks") }

    /// Failures first, then running, passed and neutral.
    var sortedChecks: [Check] {
        let order: [CIState: Int] = [.failure: 0, .pending: 1, .success: 2, .none: 3]
        return checks.sorted { (order[$0.state] ?? 9, $0.name) < (order[$1.state] ?? 9, $1.name) }
    }

    /// Reviewers who reviewed, followed by requested reviewers who haven't yet.
    var reviewers: [Review] {
        var result = reviews
        let reviewed = Set(reviews.map { $0.login.lowercased() })
        for login in requestedUsers where !reviewed.contains(login.lowercased()) {
            result.append(Review(login: login, avatarURL: Self.avatarURL(for: login), state: "PENDING"))
        }
        return result
    }

    var checksTooltip: String {
        guard !checks.isEmpty else { return "No checks" }
        var lines: [String] = []
        if !failedChecks.isEmpty {
            lines.append("Failed: " + failedChecks.map(\.name).joined(separator: ", "))
        }
        if !pendingChecks.isEmpty {
            lines.append("Running: " + pendingChecks.map(\.name).joined(separator: ", "))
        }
        lines.append("\(passedChecks.count) of \(checks.count) checks passed")
        return lines.joined(separator: "\n")
    }

    static func avatarURL(for login: String) -> URL? {
        URL(string: "https://github.com/\(login).png?size=64")
    }
}

struct Mention: Hashable, Sendable {
    let threadID: String
    let reason: String
    let title: String
    let repo: String
    let number: Int?
    let url: URL
    let updatedAt: Date
    let actor: String?
    let actorAvatarURL: URL?
    let snippet: String?
    /// Team handles mentioned in the comment, like "acme/web-core".
    let teams: [String]
}

// MARK: - Inbox

enum AttentionReason: String, Hashable, Sendable {
    case reviewRequested, reReviewRequested, teamReviewRequested
    case changesRequested, ciFailing, conflicts, readyToMerge
    case mentioned, teamMentioned, replied

    var label: String {
        switch self {
        case .reviewRequested: return "Review requested"
        case .reReviewRequested: return "Re-requested"
        case .teamReviewRequested: return "Team review"
        case .changesRequested: return "Changes requested"
        case .ciFailing: return "CI failing"
        case .conflicts: return "Conflicts"
        case .readyToMerge: return "Ready to merge"
        case .mentioned: return "Mentioned"
        case .teamMentioned: return "Team mentioned"
        case .replied: return "New reply"
        }
    }

    var symbol: String {
        switch self {
        case .reviewRequested: return "eye"
        case .reReviewRequested: return "arrow.clockwise"
        case .teamReviewRequested: return "person.3"
        case .changesRequested: return "arrow.uturn.backward"
        case .ciFailing: return "xmark.octagon"
        case .conflicts: return "exclamationmark.triangle"
        case .readyToMerge: return "checkmark.seal"
        case .mentioned, .teamMentioned: return "at"
        case .replied: return "arrowshape.turn.up.left"
        }
    }
}

/// How urgently something needs you. Drives the row rail and the menu bar dot.
enum Severity: Int, Comparable, Sendable {
    case info, pass, warn, fail
    static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

    /// A wait: info under one working day, then warn, then fail after three.
    static func waiting(since date: Date, now: Date = Date()) -> Severity {
        let age = RelativeTime.businessAge(since: date, now: now)
        if age >= 3 * 86_400 { return .fail }
        if age >= 86_400 { return .warn }
        return .info
    }
}

enum InboxSection: Int, CaseIterable, Identifiable, Sendable {
    case reviews, yourPRs, mentions
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .reviews: return "Waiting for your review"
        case .yourPRs: return "Your pull requests"
        case .mentions: return "Mentions"
        }
    }
}

struct AttentionItem: Identifiable, Hashable, Sendable {
    let id: String
    let section: InboxSection
    let reasons: [AttentionReason]
    let title: String
    let repo: String
    let number: Int?
    let url: URL
    let updatedAt: Date
    let pr: PullRequest?
    let actor: String?
    let actorAvatarURL: URL?
    let snippet: String?
    let notificationThreadID: String?
    /// Teams involved, for team review requests ("web-core") and team mentions ("acme/web-core").
    let teams: [String]
    /// For review requests: when the viewer's review was requested.
    let waitingSince: Date?

    /// Changes whenever the subject gets new activity, so a dismissed item comes back when something new happens.
    var dismissKey: String { "\(id)@\(Int(updatedAt.timeIntervalSince1970))" }
    /// Identifies what a notification announced, so the same news isn't announced twice.
    /// Review requests change key on a new request, mentions on new activity in the thread,
    /// and your PRs only when their reasons change.
    var notifyKey: String {
        let reasonList = reasons.map(\.rawValue).joined(separator: ",")
        switch section {
        case .reviews: return "\(id)#\(reasonList)@\(Int((waitingSince ?? updatedAt).timeIntervalSince1970))"
        case .mentions: return "\(id)@\(Int(updatedAt.timeIntervalSince1970))"
        case .yourPRs: return "\(id)#\(reasonList)"
        }
    }

    /// Review requests age from info to warn to fail; your PRs take their worst status; mentions are info.
    var severity: Severity {
        if let waitingSince { return .waiting(since: waitingSince) }
        if reasons.contains(.ciFailing) || reasons.contains(.conflicts) { return .fail }
        if reasons.contains(.changesRequested) { return .warn }
        if reasons.contains(.readyToMerge) { return .pass }
        return .info
    }

    var reference: String {
        let short = repo.split(separator: "/").last.map(String.init) ?? repo
        return number.map { "\(short) #\($0)" } ?? short
    }

    /// "@web-core" or "@web-core, @design", or nil when no team is involved.
    var teamHandles: String? {
        teams.isEmpty ? nil : teams.map { "@" + $0 }.joined(separator: ", ")
    }

    var avatarLogin: String { actor ?? pr?.author ?? "?" }
    var avatarURL: URL? { actorAvatarURL ?? (actor == nil ? pr?.authorAvatarURL : nil) }

    var notificationTitle: String {
        let by = actor.map { " by @\($0)" } ?? ""
        switch reasons.first ?? .mentioned {
        case .reviewRequested: return "Review requested" + by
        case .reReviewRequested: return "Re-review requested" + by
        case .teamReviewRequested:
            return (teamHandles.map { "Review requested from \($0)" } ?? "Team review requested") + by
        case .changesRequested: return "Changes requested" + by
        case .ciFailing: return "CI is failing on your PR"
        case .conflicts: return "Your PR has merge conflicts"
        case .readyToMerge: return "Your PR is ready to merge"
        case .mentioned: return actor.map { "@\($0) mentioned you" } ?? "You were mentioned"
        case .replied: return actor.map { "@\($0) replied to your comment" } ?? "New reply to your comment"
        case .teamMentioned:
            let team = teamHandles ?? "your team"
            return actor.map { "@\($0) mentioned \(team)" } ?? "\(team.prefix(1).uppercased() + team.dropFirst()) was mentioned"
        }
    }
}

// MARK: - Repository tab options

enum RepoFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case mine = "Mine"
    case needsReview = "Needs review"
    case requestedFromMe = "Requested from me"
    case failing = "Failing CI"
    case approved = "Approved"
    var id: String { rawValue }
}

enum RepoSort: String, CaseIterable, Identifiable {
    case updated = "Recently updated"
    case newest = "Newest"
    case oldest = "Oldest"
    case waiting = "Waiting longest"
    case largest = "Largest"
    case smallest = "Smallest"
    var id: String { rawValue }
}

enum RepoGrouping: String, CaseIterable, Identifiable {
    case status = "Status"
    case author = "Author"
    case none = "None"
    var id: String { rawValue }
}

enum RepoGroup: Int, CaseIterable {
    case needsYou, awaiting, changes, approved, drafts

    var key: String { "status-\(self)" }

    var title: String {
        switch self {
        case .needsYou: return "Needs your review"
        case .awaiting: return "Awaiting review"
        case .changes: return "Changes requested"
        case .approved: return "Approved"
        case .drafts: return "Drafts and not ready"
        }
    }

    static func of(_ pr: PullRequest, login: String) -> RepoGroup {
        if pr.isNotReady { return .drafts }
        if pr.isReviewRequested(from: login) { return .needsYou }
        if pr.reviewDecision == .changesRequested { return .changes }
        if pr.isApproved { return .approved }
        return .awaiting
    }
}

struct InboxSectionData: Identifiable {
    let id: String
    let title: String
    let items: [AttentionItem]
}

struct PRSectionData: Identifiable {
    let id: String
    let title: String
    let prs: [PullRequest]
}
