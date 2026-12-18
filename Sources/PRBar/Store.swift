import SwiftUI
import AppKit
import Carbon

@MainActor
final class Store: ObservableObject {
    enum Tab: Hashable { case inbox, participated, mine, repo(String) }
    enum TokenSource { case none, keychain, cli }

    private enum Keys {
        static let repos = "repos"
        static let holdLabels = "holdLabels"
        static let interval = "pollInterval"
        static let notifications = "notificationsEnabled"
        static let includeTeam = "includeTeamRequests"
        static let includeReady = "includeReadyToMerge"
        static let useCLI = "useGitHubCLI"
        static let dismissed = "dismissedKeys"
        static let notified = "notifiedKeys"
        static let seeded = "notificationsSeeded"
        static let sort = "repoSort"
        static let grouping = "repoGrouping"
        static let collapsed = "collapsedSections"
        static let hotKey = "globalShortcutEnabled"
        static let countMine = "menuBarCountsMyPRs"
        static let notifyRequests = "notifyReviewRequests"
        static let notifyMentions = "notifyMentions"
        static let notifyReplies = "notifyReplies"
        static let notifyTeams = "notifyTeamActivity"
        static let notifyReviews = "notifyReviewsOnMyPRs"
        static let notifyStatus = "notifyMyPRStatus"
        static let notifyReady = "notifyReadyForReview"
        static let notReadyKeys = "notReadyKeys"
        static let seenReviews = "seenReviewKeys"
        static let reviewsSeeded = "reviewsSeeded"
        static let lastViewed = "prLastViewed"
    }

    // MARK: UI state
    @Published var tab: Tab = .inbox {
        didSet {
            guard tab != oldValue else { return }
            selectedID = nil
            repoQuery = ""
        }
    }
    @Published var showingSettings = false

    // MARK: List state (lives here so keyboard navigation sees the same rows as the views)
    @Published var selectedID: String?
    @Published var expanded: Set<String> = []
    @Published var repoQuery = ""
    @Published var repoFilter: RepoFilter = .all
    @Published var collapsedSections: Set<String> {
        didSet { defaults.set(Array(collapsedSections), forKey: Keys.collapsed) }
    }
    @Published var repoSort: RepoSort {
        didSet { defaults.set(repoSort.rawValue, forKey: Keys.sort) }
    }
    @Published var repoGrouping: RepoGrouping {
        didSet { defaults.set(repoGrouping.rawValue, forKey: Keys.grouping) }
    }
    @Published private(set) var toast: String?

    // MARK: Data
    @Published private(set) var items: [AttentionItem] = []
    @Published private(set) var repoPRs: [String: [PullRequest]] = [:]
    /// The viewer's open PRs across all repositories; nil until the first load.
    @Published private(set) var myPRs: [PullRequest]?
    @Published private(set) var participatedPRs: [PullRequest]?
    @Published private(set) var repoErrors: [String: String] = [:]
    @Published private(set) var viewer: Viewer?
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published private(set) var mentionsWarning: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var tokenSource: TokenSource = .none
    @Published private(set) var tokenResolved = false
    @Published private(set) var dismissed: Set<String>

    // MARK: Settings
    @Published var reposText: String {
        didSet { defaults.set(reposText, forKey: Keys.repos) }
    }
    /// Labels (comma separated) marking a PR as not ready for review, such as "wip, mirakl/front-core: work in progress".
    /// These PRs are treated like drafts: no review request in the inbox, not "needs review".
    @Published var holdLabelsText: String {
        didSet { defaults.set(holdLabelsText, forKey: Keys.holdLabels); reapplyHoldLabels() }
    }
    /// Seconds between full refreshes. In between, a free check on the notifications inbox
    /// triggers a refresh as soon as something new arrives.
    @Published var pollInterval: Int {
        didSet { defaults.set(pollInterval, forKey: Keys.interval); startPolling() }
    }
    /// False when the token can't read notifications; full refreshes then run every 2 minutes.
    @Published private(set) var liveUpdatesAvailable = true
    @Published var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: Keys.notifications)
            if notificationsEnabled { Notifier.requestAuthorization() }
        }
    }
    @Published var includeTeamRequests: Bool {
        didSet { defaults.set(includeTeamRequests, forKey: Keys.includeTeam); rebuild() }
    }
    @Published var includeReadyToMerge: Bool {
        didSet { defaults.set(includeReadyToMerge, forKey: Keys.includeReady); rebuild() }
    }
    @Published var globalShortcutEnabled: Bool {
        didSet { defaults.set(globalShortcutEnabled, forKey: Keys.hotKey); updateHotKey() }
    }
    @Published var menuBarCountsMyPRs: Bool {
        didSet { defaults.set(menuBarCountsMyPRs, forKey: Keys.countMine) }
    }
    @Published var notifyReviewRequests: Bool {
        didSet { defaults.set(notifyReviewRequests, forKey: Keys.notifyRequests) }
    }
    @Published var notifyReplies: Bool {
        didSet { defaults.set(notifyReplies, forKey: Keys.notifyReplies) }
    }
    @Published var notifyMentions: Bool {
        didSet { defaults.set(notifyMentions, forKey: Keys.notifyMentions) }
    }
    /// Review requests and @mentions that reach you through one of your teams.
    /// A draft or held PR you could review (in a followed repository or your inbox) becomes ready.
    @Published var notifyReadyForReview: Bool {
        didSet { defaults.set(notifyReadyForReview, forKey: Keys.notifyReady) }
    }
    @Published var notifyTeams: Bool {
        didSet { defaults.set(notifyTeams, forKey: Keys.notifyTeams) }
    }
    @Published var notifyReviewsOnMyPRs: Bool {
        didSet { defaults.set(notifyReviewsOnMyPRs, forKey: Keys.notifyReviews) }
    }
    @Published var notifyMyPRStatus: Bool {
        didSet { defaults.set(notifyMyPRStatus, forKey: Keys.notifyStatus) }
    }

    /// When each PR was last opened (or first seen), by PR id. Comments after this count as new.
    @Published private(set) var lastViewed: [String: Date]

    private let defaults = UserDefaults.standard
    private var useCLI: Bool
    private var storedToken: String?
    private var cachedCLIToken: String?
    private var currentToken: String?
    private var notified: Set<String>
    /// Ids of PRs that were a draft or held back at the last refresh.
    private var notReady: Set<String>
    private var lastReviews: [PullRequest] = []
    private var lastMine: [PullRequest] = []
    private var lastMentions: [Mention] = []
    private var pollTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var hotKey: HotKey?
    private var toastTask: Task<Void, Never>?
    private var seenReviews: Set<String>
    private var notificationsLastModified: String?
    private var notificationsCheckedAt: Date?
    private var checkInterval: Int = 60

    let ghAvailable = GHCLI.path != nil

    init() {
        let d = UserDefaults.standard
        reposText = d.string(forKey: Keys.repos) ?? ""
        holdLabelsText = d.string(forKey: Keys.holdLabels) ?? ""
        let interval = d.integer(forKey: Keys.interval)
        pollInterval = interval >= 120 ? interval : 300
        notificationsEnabled = d.object(forKey: Keys.notifications) as? Bool ?? true
        includeTeamRequests = d.object(forKey: Keys.includeTeam) as? Bool ?? true
        includeReadyToMerge = d.object(forKey: Keys.includeReady) as? Bool ?? true
        useCLI = d.object(forKey: Keys.useCLI) as? Bool ?? true
        dismissed = Set(d.stringArray(forKey: Keys.dismissed) ?? [])
        notified = Set(d.stringArray(forKey: Keys.notified) ?? [])
        storedToken = Keychain.read()
        collapsedSections = Set(d.stringArray(forKey: Keys.collapsed) ?? [RepoGroup.drafts.key])
        repoSort = d.string(forKey: Keys.sort).flatMap(RepoSort.init(rawValue:)) ?? .updated
        repoGrouping = d.string(forKey: Keys.grouping).flatMap(RepoGrouping.init(rawValue:)) ?? .status
        globalShortcutEnabled = d.object(forKey: Keys.hotKey) as? Bool ?? true
        menuBarCountsMyPRs = d.object(forKey: Keys.countMine) as? Bool ?? false
        notifyReviewRequests = d.object(forKey: Keys.notifyRequests) as? Bool ?? true
        notifyMentions = d.object(forKey: Keys.notifyMentions) as? Bool ?? true
        notifyReplies = d.object(forKey: Keys.notifyReplies) as? Bool ?? true
        notifyReadyForReview = d.object(forKey: Keys.notifyReady) as? Bool ?? true
        notReady = Set(d.stringArray(forKey: Keys.notReadyKeys) ?? [])
        notifyTeams = d.object(forKey: Keys.notifyTeams) as? Bool ?? true
        notifyReviewsOnMyPRs = d.object(forKey: Keys.notifyReviews) as? Bool ?? true
        notifyMyPRStatus = d.object(forKey: Keys.notifyStatus) as? Bool ?? true
        seenReviews = Set(d.stringArray(forKey: Keys.seenReviews) ?? [])
        lastViewed = (d.dictionary(forKey: Keys.lastViewed) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { self.handleKey(event) }
            return handled ? nil : event
        }
        updateHotKey()
        startPolling()
    }

    // MARK: Derived

    var repos: [String] {
        var seen = Set<String>()
        return reposText
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
            .filter { $0.split(separator: "/").count == 2 && seen.insert($0.lowercased()).inserted }
    }

    /// Everything that needs attention and hasn't been marked as done.
    var attention: [AttentionItem] {
        items.filter { !dismissed.contains($0.dismissKey) }
    }

    /// Rules from the settings text: "label" applies everywhere, "owner/repo: label" only to that repository.
    private var holdRules: [(repo: String?, label: String)] {
        holdLabelsText.split(separator: ",").compactMap { entry in
            let text = entry.trimmingCharacters(in: .whitespaces)
            if let colon = text.firstIndex(of: ":") {
                let scope = text[..<colon].trimmingCharacters(in: .whitespaces)
                let label = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if scope.contains("/"), !scope.contains(" "), !label.isEmpty {
                    return (scope.lowercased(), label)
                }
            }
            return text.isEmpty ? nil : (nil, text)
        }
    }

    private func applyHold(_ prs: [PullRequest]) -> [PullRequest] {
        let rules = holdRules
        return prs.map { pr in
            var copy = pr
            copy.isHeld = rules.contains { rule in
                (rule.repo == nil || rule.repo == pr.repo.lowercased()) && pr.hasLabel(named: rule.label)
            }
            return copy
        }
    }

    /// Re-evaluates the stored lists after the label setting changed, without refetching.
    private func reapplyHoldLabels() {
        repoPRs = repoPRs.mapValues(applyHold)
        myPRs = myPRs.map(applyHold)
        participatedPRs = participatedPRs.map(applyHold)
        lastReviews = applyHold(lastReviews)
        lastMine = applyHold(lastMine)
        rebuild()
        trackReadiness(notify: false, skipping: []) // a settings change isn't news
    }

    var needsOnboarding: Bool { tokenResolved && tokenSource == .none }

    /// People waiting on you: review requests and mentions.
    var waitingOnYouCount: Int { attention.filter { $0.section != .yourPRs }.count }
    var myPRsCount: Int { attention.filter { $0.section == .yourPRs }.count }
    /// The most urgent thing in the inbox, for the menu bar dot.
    var topSeverity: Severity? { attention.map(\.severity).max() }

    var inboxSections: [InboxSectionData] {
        let visible = attention
        return InboxSection.allCases.compactMap { section in
            let items = visible.filter { $0.section == section }
            return items.isEmpty ? nil : InboxSectionData(id: "inbox-\(section)", title: section.title, items: items)
        }
    }

    /// The pull requests a list tab shows; nil while still loading.
    func prs(for tab: Tab) -> [PullRequest]? {
        switch tab {
        case .inbox: return nil
        case .participated: return participatedPRs
        case .mine: return myPRs
        case .repo(let repo): return repoPRs[repo]
        }
    }

    /// Sections for a list tab. Mine gets its own section ids so its collapsed state
    /// (drafts open) stays separate from the repository tabs (drafts collapsed).
    func listSections(for tab: Tab) -> [PRSectionData] {
        if tab == .participated { return participatedSections(participatedPRs ?? []) }
        let sections = repoSections(prs(for: tab) ?? [])
        guard tab == .mine else { return sections }
        return sections.map { PRSectionData(id: "mine-" + $0.id, title: $0.title, prs: $0.prs) }
    }

    /// PRs the viewer reviewed: the ones not approved yet first, then the approved ones still open.
    private func participatedSections(_ list: [PullRequest]) -> [PRSectionData] {
        let login = viewer?.login ?? ""
        let prs = sortedForDisplay(filtered(list, login: login))
        func approved(_ pr: PullRequest) -> Bool {
            pr.reviews.contains { $0.login.caseInsensitiveCompare(login) == .orderedSame && $0.state == "APPROVED" }
        }
        let groups = [
            PRSectionData(id: "participated-open", title: "Not approved yet", prs: prs.filter { !approved($0) }),
            PRSectionData(id: "participated-approved", title: "Approved by you, not merged", prs: prs.filter(approved)),
        ]
        return groups.filter { !$0.prs.isEmpty }
    }

    private func repoSections(_ list: [PullRequest]) -> [PRSectionData] {
        let login = viewer?.login ?? ""
        let prs = sortedForDisplay(filtered(list, login: login))
        switch repoGrouping {
        case .none:
            return prs.isEmpty ? [] : [PRSectionData(id: "all", title: "Open pull requests", prs: prs)]
        case .status:
            return RepoGroup.allCases.compactMap { group in
                let list = prs.filter { RepoGroup.of($0, login: login) == group }
                return list.isEmpty ? nil : PRSectionData(id: group.key, title: group.title, prs: list)
            }
        case .author:
            let byAuthor = Dictionary(grouping: prs, by: \.author)
            return byAuthor
                .sorted { lhs, rhs in
                    let lhsMine = lhs.key.caseInsensitiveCompare(login) == .orderedSame
                    let rhsMine = rhs.key.caseInsensitiveCompare(login) == .orderedSame
                    if lhsMine != rhsMine { return lhsMine }
                    if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                    return lhs.key.lowercased() < rhs.key.lowercased()
                }
                .map { PRSectionData(id: "author-\($0.key.lowercased())", title: "@\($0.key)", prs: $0.value) }
        }
    }

    private func filtered(_ prs: [PullRequest], login: String) -> [PullRequest] {
        let query = repoQuery.trimmingCharacters(in: .whitespaces).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        return prs.filter { pr in
            if !query.isEmpty {
                let haystack = [pr.title, pr.author, String(pr.number), pr.branch] + pr.labels.map(\.name)
                guard haystack.contains(where: { $0.lowercased().contains(query) }) else { return false }
            }
            switch repoFilter {
            case .all: return true
            case .mine: return pr.isAuthored(by: login)
            case .needsReview: return pr.needsReview(by: login)
            case .requestedFromMe: return pr.isReviewRequested(from: login)
            case .failing: return pr.ci == .failure
            case .approved: return pr.isApproved
            }
        }
    }

    private func sortedForDisplay(_ prs: [PullRequest]) -> [PullRequest] {
        switch repoSort {
        case .updated: return prs.sorted { $0.updatedAt > $1.updatedAt }
        case .newest: return prs.sorted { $0.createdAt > $1.createdAt }
        case .oldest: return prs.sorted { $0.createdAt < $1.createdAt }
        case .waiting: return prs.sorted { ($0.waitingSince ?? .distantFuture) < ($1.waitingSince ?? .distantFuture) }
        case .largest: return prs.sorted { $0.additions + $0.deletions > $1.additions + $1.deletions }
        case .smallest: return prs.sorted { $0.additions + $0.deletions < $1.additions + $1.deletions }
        }
    }

    /// Row ids in display order, skipping collapsed sections. Keyboard navigation walks this list.
    var visibleRowIDs: [String] {
        switch tab {
        case .inbox:
            return inboxSections.filter { !collapsedSections.contains($0.id) }.flatMap { $0.items.map(\.id) }
        case .participated, .mine, .repo:
            return listSections(for: tab).filter { !collapsedSections.contains($0.id) }.flatMap { $0.prs.map(\.id) }
        }
    }

    // MARK: Refresh

    /// Full refresh, then cheap notification checks until the next full refresh is due
    /// or the inbox changes, whichever comes first.
    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // Move the baseline forward before refreshing: anything that lands during the
                // refresh then shows up as a change at the next check, never slips through.
                if self.notificationsLastModified != nil { _ = await self.notificationsChanged() }
                await self.refresh()
                if self.notificationsLastModified == nil { _ = await self.notificationsChanged() }
                let fullInterval = self.liveUpdatesAvailable ? self.pollInterval : min(self.pollInterval, 120)
                let nextFull = Date().addingTimeInterval(TimeInterval(fullInterval))

                while !Task.isCancelled {
                    let remaining = nextFull.timeIntervalSinceNow
                    if remaining <= 0 { break }
                    let wait = min(remaining, TimeInterval(self.checkInterval))
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    if Task.isCancelled || Date() >= nextFull { break }
                    if await self.notificationsChanged() { break }
                }
            }
        }
    }

    /// True when the notifications inbox changed since the last check. Free when nothing changed.
    private func notificationsChanged() async -> Bool {
        guard liveUpdatesAvailable, viewer != nil, let token = currentToken else { return false }
        do {
            let previousCheck = notificationsCheckedAt
            notificationsCheckedAt = Date()
            let check = try await GitHubClient(token: token).checkNotifications(
                ifModifiedSince: notificationsLastModified, relevantSince: previousCheck)
            notificationsLastModified = check.lastModified
            if let interval = check.pollInterval { checkInterval = max(30, interval) }
            return check.changed
        } catch GitHubError.unauthorized {
            return true // the full refresh reports the token problem
        } catch GitHubError.http(let status, _) where status == 403 || status == 404 {
            liveUpdatesAvailable = false // token without the notifications scope
            return false
        } catch {
            return false // network hiccup: try again at the next check
        }
    }

    func refreshIfStale() {
        guard !isLoading else { return }
        if let lastUpdated, Date().timeIntervalSince(lastUpdated) < 45 { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        guard let token = await resolveToken() else {
            tokenResolved = true
            viewer = nil
            items = []
            repoPRs = [:]
            lastError = nil
            return
        }
        tokenResolved = true
        let client = GitHubClient(token: token)

        do {
            let me: Viewer
            if let viewer {
                me = viewer
            } else {
                me = try await client.fetchViewer()
                viewer = me
            }
            let login = me.login
            let repos = self.repos

            async let inboxTask = client.fetchInbox(login: login)
            async let mentionsTask = Self.capture { try await client.fetchMentions(login: login) }
            async let reposTask = Self.fetchRepos(client: client, repos: repos, login: login)

            let inbox = try await inboxTask
            let mentionsResult = await mentionsTask
            let repoResults = await reposTask

            switch mentionsResult {
            case .success(let mentions):
                lastMentions = mentions
                mentionsWarning = nil
            case .failure(let error):
                lastMentions = []
                mentionsWarning = "Mentions unavailable: \(error.localizedDescription) Mentions need a classic token with the notifications (or repo) scope."
            }

            var prs: [String: [PullRequest]] = [:]
            var errors: [String: String] = [:]
            for (repo, result) in repoResults {
                switch result {
                case .success(let list): prs[repo] = list
                case .failure(let error):
                    errors[repo] = Self.describe(error)
                    prs[repo] = repoPRs[repo] // keep the last good list
                }
            }
            prs = prs.mapValues(applyHold)
            repoPRs = prs
            repoErrors = errors

            let reviews = applyHold(inbox.reviews)
            let mine = applyHold(inbox.mine)
            lastReviews = reviews
            lastMine = mine
            myPRs = mine
            participatedPRs = applyHold(inbox.participated)
            rebuild()

            lastError = nil
            lastUpdated = Date()
            baselineViewed(Array(prs.values.joined()) + inbox.mine + inbox.reviews + inbox.participated)
            let alreadyAnnounced = notifyAboutNewItems()
            trackReadiness(notify: true, skipping: alreadyAnnounced)
            notifyAboutNewReviews(on: inbox.mine, login: login)
        } catch GitHubError.unauthorized {
            viewer = nil
            cachedCLIToken = nil
            lastError = "GitHub rejected the token. Check it in Settings."
        } catch {
            lastError = Self.describe(error)
        }
    }

    private func resolveToken() async -> String? {
        if let storedToken, !storedToken.isEmpty {
            tokenSource = .keychain
            currentToken = storedToken
            return storedToken
        }
        guard useCLI else {
            tokenSource = .none
            currentToken = nil
            return nil
        }
        if cachedCLIToken == nil {
            cachedCLIToken = await Task.detached { GHCLI.token() }.value
        }
        tokenSource = cachedCLIToken == nil ? .none : .cli
        currentToken = cachedCLIToken
        return cachedCLIToken
    }

    nonisolated private static func capture<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await operation()) } catch { return .failure(error) }
    }

    nonisolated private static func fetchRepos(client: GitHubClient, repos: [String], login: String) async -> [String: Result<[PullRequest], Error>] {
        await withTaskGroup(of: (String, Result<[PullRequest], Error>).self) { group in
            for repo in repos {
                group.addTask {
                    (repo, await capture { try await client.fetchRepoPRs(repo, login: login) })
                }
            }
            var results: [String: Result<[PullRequest], Error>] = [:]
            for await (repo, result) in group { results[repo] = result }
            return results
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        let message = error.localizedDescription
        if message.localizedCaseInsensitiveContains("SAML") {
            return "Your token isn't authorized for this organization's SSO. Authorize it in GitHub → Settings → Tokens → Configure SSO."
        }
        return message
    }

    // MARK: Inbox

    private func rebuild() {
        guard let login = viewer?.login else { items = []; return }
        items = Self.buildItems(
            login: login,
            reviews: lastReviews,
            mine: lastMine,
            mentions: lastMentions,
            includeTeam: includeTeamRequests,
            includeReady: includeReadyToMerge
        )
    }

    private static func buildItems(login: String, reviews: [PullRequest], mine: [PullRequest], mentions: [Mention],
                                   includeTeam: Bool, includeReady: Bool) -> [AttentionItem] {
        var result: [AttentionItem] = []

        for pr in reviews where !pr.isAuthored(by: login) && !pr.isHeld {
            let direct = pr.isReviewRequested(from: login)
            if !direct && !includeTeam { continue }
            let reason: AttentionReason = !direct ? .teamReviewRequested
                : (pr.viewerHasReviewed ? .reReviewRequested : .reviewRequested)
            result.append(AttentionItem(
                id: "review-\(pr.id)", section: .reviews, reasons: [reason],
                title: pr.title, repo: pr.repo, number: pr.number, url: pr.url, updatedAt: pr.updatedAt,
                pr: pr, actor: pr.author, actorAvatarURL: pr.authorAvatarURL, snippet: nil, notificationThreadID: nil,
                teams: direct ? [] : pr.requestedTeams,
                waitingSince: pr.requestTime(for: login)
            ))
        }

        for pr in mine {
            var reasons: [AttentionReason] = []
            if pr.reviewDecision == .changesRequested || !pr.changeRequests.isEmpty { reasons.append(.changesRequested) }
            if pr.ci == .failure { reasons.append(.ciFailing) }
            if pr.hasConflicts { reasons.append(.conflicts) }
            if reasons.isEmpty, includeReady, !pr.isNotReady, pr.isApproved,
               pr.ci == .success || pr.ci == .none, pr.mergeable == "MERGEABLE" {
                reasons.append(.readyToMerge)
            }
            guard !reasons.isEmpty else { continue }
            let requester = reasons.contains(.changesRequested) ? pr.changeRequests.first : nil
            result.append(AttentionItem(
                id: "mine-\(pr.id)", section: .yourPRs, reasons: reasons,
                title: pr.title, repo: pr.repo, number: pr.number, url: pr.url, updatedAt: pr.updatedAt,
                pr: pr, actor: requester?.login, actorAvatarURL: requester?.avatarURL, snippet: nil, notificationThreadID: nil,
                teams: [],
                waitingSince: nil
            ))
        }

        for mention in mentions {
            result.append(AttentionItem(
                id: "mention-\(mention.threadID)", section: .mentions,
                reasons: [mention.reason == "team_mention" ? .teamMentioned : mention.reason == "comment" ? .replied : .mentioned],
                title: mention.title, repo: mention.repo, number: mention.number, url: mention.url,
                updatedAt: mention.updatedAt, pr: nil, actor: mention.actor, actorAvatarURL: mention.actorAvatarURL,
                snippet: mention.snippet, notificationThreadID: mention.threadID,
                teams: mention.teams,
                waitingSince: nil
            ))
        }

        return result.sorted { lhs, rhs in
            lhs.section.rawValue != rhs.section.rawValue
                ? lhs.section.rawValue < rhs.section.rawValue
                : lhs.updatedAt > rhs.updatedAt
        }
    }

    // MARK: Notifications

    @discardableResult
    private func notifyAboutNewItems() -> Set<String> {
        let visible = attention
        let keys = Set(visible.map(\.notifyKey))
        let candidates = visible.filter { !notified.contains($0.notifyKey) }
        let firstRun = !defaults.bool(forKey: Keys.seeded)

        notified.formUnion(keys)
        if notified.count > 800 { notified = keys }
        defaults.set(Array(notified), forKey: Keys.notified)
        defaults.set(true, forKey: Keys.seeded)

        let candidateIDs = Set(candidates.compactMap { $0.pr?.id })
        guard !firstRun, notificationsEnabled, Notifier.isAvailable else { return candidateIDs }
        let fresh = candidates.filter(shouldNotify)
        guard !fresh.isEmpty else { return candidateIDs }

        if fresh.count > 4 {
            Notifier.post(
                id: "batch-\(Date().timeIntervalSince1970)",
                title: "\(fresh.count) pull requests need your attention",
                body: fresh.prefix(3).map(\.title).joined(separator: "\n"),
                url: nil
            )
        } else {
            for item in fresh {
                Notifier.post(id: item.notifyKey, title: item.notificationTitle, subtitle: item.reference,
                              body: item.snippet ?? item.title, url: item.url, imageURL: item.avatarURL)
            }
        }
        return candidateIDs
    }

    /// Remembers which PRs are drafts or not ready, and notifies about those that stopped being so.
    /// `skipping` holds PRs the inbox just announced (a review request), so they aren't announced twice.
    private func trackReadiness(notify: Bool, skipping: Set<String>) {
        guard let login = viewer?.login else { return }
        var all: [String: PullRequest] = [:]
        for pr in repoPRs.values.joined() { all[pr.id] = pr }
        for pr in lastReviews + (participatedPRs ?? []) { all[pr.id] = pr }

        let ready = all.values.filter { pr in
            notReady.contains(pr.id) && !pr.isNotReady && !pr.isAuthored(by: login)
                && pr.needsReview(by: login) && !skipping.contains(pr.id)
        }.sorted { $0.updatedAt > $1.updatedAt }

        // Keep ids of PRs we can't see right now (other lists still loading) rather than forgetting them.
        notReady = Set(all.values.filter(\.isNotReady).map(\.id)).union(notReady.filter { all[$0] == nil })
        if notReady.count > 800 { notReady = Set(all.values.filter(\.isNotReady).map(\.id)) }
        defaults.set(Array(notReady), forKey: Keys.notReadyKeys)

        guard notify, notificationsEnabled, notifyReadyForReview, Notifier.isAvailable, !ready.isEmpty else { return }
        if ready.count > 4 {
            Notifier.post(id: "ready-\(Date().timeIntervalSince1970)",
                          title: "\(ready.count) pull requests are ready for review",
                          body: ready.prefix(3).map(\.title).joined(separator: "\n"), url: nil)
            return
        }
        for pr in ready {
            Notifier.post(id: "ready-\(pr.id)-\(Int(Date().timeIntervalSince1970))",
                          title: "Ready for review: @\(pr.author)",
                          subtitle: "\(pr.repoShortName) #\(pr.number)",
                          body: pr.title, url: pr.url, imageURL: pr.authorAvatarURL)
        }
    }

    private func shouldNotify(_ item: AttentionItem) -> Bool {
        switch item.section {
        case .reviews:
            if item.reasons.contains(.teamReviewRequested) { return notifyReviewRequests && notifyTeams }
            return notifyReviewRequests
        case .mentions:
            if item.reasons.contains(.replied) { return notifyReplies }
            if item.reasons.contains(.teamMentioned) { return notifyMentions && notifyTeams }
            return notifyMentions
        case .yourPRs:
            // Changes requested is announced by the review notification itself.
            return notifyMyPRStatus && item.reasons.contains { $0 != .changesRequested }
        }
    }

    /// Notifies about reviews other people submitted on the viewer's PRs since the last refresh.
    private func notifyAboutNewReviews(on prs: [PullRequest], login: String) {
        var current: [(key: String, pr: PullRequest, review: ReviewEvent)] = []
        for pr in prs {
            for review in pr.reviewEvents where review.login.caseInsensitiveCompare(login) != .orderedSame {
                let key = "\(pr.id)|\(review.login)|\(review.state)|\(Int(review.submittedAt.timeIntervalSince1970))"
                current.append((key: key, pr: pr, review: review))
            }
        }
        let fresh = current.filter { !seenReviews.contains($0.key) }
        let firstRun = !defaults.bool(forKey: Keys.reviewsSeeded)

        seenReviews.formUnion(current.map(\.key))
        if seenReviews.count > 1500 { seenReviews = Set(current.map(\.key)) }
        defaults.set(Array(seenReviews), forKey: Keys.seenReviews)
        defaults.set(true, forKey: Keys.reviewsSeeded)

        guard !firstRun, notificationsEnabled, notifyReviewsOnMyPRs, Notifier.isAvailable, !fresh.isEmpty else { return }

        if fresh.count > 4 {
            Notifier.post(id: "reviews-\(Date().timeIntervalSince1970)",
                          title: "\(fresh.count) new reviews on your pull requests",
                          body: fresh.prefix(3).map { "@\($0.review.login): \($0.pr.title)" }.joined(separator: "\n"),
                          url: nil)
            return
        }
        for entry in fresh {
            let who = "@\(entry.review.login)"
            let title: String
            switch entry.review.state {
            case "APPROVED": title = "\(who) approved your PR"
            case "CHANGES_REQUESTED": title = "\(who) requested changes"
            case "DISMISSED": title = "\(who)'s review was dismissed"
            default: title = "\(who) commented on your PR"
            }
            Notifier.post(id: entry.key, title: title,
                          subtitle: "\(entry.pr.repoShortName) #\(entry.pr.number)",
                          body: entry.pr.title, url: entry.review.url ?? entry.pr.url,
                          imageURL: entry.review.avatarURL)
        }
    }

    // MARK: Actions

    /// Number of comments from others on a PR since it was last opened.
    func newComments(on pr: PullRequest) -> Int {
        guard let seen = lastViewed[pr.id], let login = viewer?.login else { return 0 }
        return pr.newComments(since: seen, excluding: login)
    }

    func markViewed(_ pr: PullRequest) {
        lastViewed[pr.id] = Date()
        saveLastViewed()
    }

    /// PRs met for the first time count as viewed at creation (or now, on the very first run),
    /// so only comments that arrive afterwards show up as new.
    private func baselineViewed(_ prs: [PullRequest]) {
        let firstRun = defaults.object(forKey: Keys.lastViewed) == nil
        var changed = false
        for pr in prs where lastViewed[pr.id] == nil {
            lastViewed[pr.id] = firstRun ? Date() : pr.createdAt
            changed = true
        }
        if lastViewed.count > 1000 {
            let live = Set(prs.map(\.id))
            lastViewed = lastViewed.filter { live.contains($0.key) }
            changed = true
        }
        if changed { saveLastViewed() }
    }

    private func saveLastViewed() {
        defaults.set(lastViewed.mapValues(\.timeIntervalSince1970), forKey: Keys.lastViewed)
    }

    func open(_ item: AttentionItem) {
        if let pr = item.pr { markViewed(pr) }
        MenuBarPanel.close()
        NSWorkspace.shared.open(item.url)
        if item.section == .mentions { dismiss(item) }
    }

    func open(_ pr: PullRequest) {
        markViewed(pr)
        MenuBarPanel.close()
        NSWorkspace.shared.open(pr.url)
    }

    func open(_ url: URL) {
        MenuBarPanel.close()
        NSWorkspace.shared.open(url)
    }

    func dismiss(_ item: AttentionItem) {
        dismissed.insert(item.dismissKey)
        if dismissed.count > 300 {
            dismissed = dismissed.intersection(Set(items.map(\.dismissKey)))
        }
        defaults.set(Array(dismissed), forKey: Keys.dismissed)

        if let thread = item.notificationThreadID, let token = currentToken {
            Task { try? await GitHubClient(token: token).markThreadRead(thread) }
        }
    }

    func copy(_ string: String, message: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        flash(message ?? "Copied")
    }

    func copyCheckout(_ pr: PullRequest) { copy(pr.checkoutCommand, message: "Copied “\(pr.checkoutCommand)”") }
    func copyBranch(_ pr: PullRequest) { copy(pr.branch, message: "Copied branch \(pr.branch)") }
    func copyLink(_ url: URL) { copy(url.absoluteString, message: "Copied link") }
    func openChecks(_ pr: PullRequest) { open(pr.checksURL) }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func toggleExpanded(_ id: String) {
        withAnimation(.easeInOut(duration: 0.15)) {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
    }

    func toggleSection(_ id: String) {
        withAnimation(.easeInOut(duration: 0.15)) {
            if collapsedSections.contains(id) { collapsedSections.remove(id) } else { collapsedSections.insert(id) }
        }
    }

    // MARK: Keyboard

    /// Handles a key press in the panel. Returns true when the key was used.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard !showingSettings, !needsOnboarding else { return false }
        let editing = event.window?.firstResponder is NSTextView
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])

        if modifiers == .command {
            if let characters = event.charactersIgnoringModifiers, let number = Int(characters), number >= 1 {
                let tabs: [Tab] = [.inbox, .participated, .mine] + repos.map { Tab.repo($0) }
                if number <= tabs.count { tab = tabs[number - 1] }
                return true
            }
            return false
        }
        guard modifiers.isEmpty else { return false }

        switch Int(event.keyCode) {
        case kVK_DownArrow:
            moveSelection(by: 1); return true
        case kVK_UpArrow:
            moveSelection(by: -1); return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return openSelected()
        case kVK_Escape:
            if editing {
                if !repoQuery.isEmpty { repoQuery = "" } else { event.window?.makeFirstResponder(nil) }
                return true
            }
            if selectedID != nil { selectedID = nil; return true }
            return false
        case kVK_RightArrow where !editing:
            if let id = selectedID, !expanded.contains(id) { toggleExpanded(id) }
            return true
        case kVK_LeftArrow where !editing:
            if let id = selectedID, expanded.contains(id) { toggleExpanded(id) }
            return true
        default:
            break
        }

        guard !editing, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let target = selectedTarget()
        switch key {
        case " ":
            if let id = selectedID { toggleExpanded(id) }
            return true
        case "/":
            focusSearchField()
            return true
        case "e":
            if let item = target.item { dismissKeepingPosition(item) }
            return true
        case "c":
            if let pr = target.pr { copyCheckout(pr) }
            return true
        case "b":
            if let pr = target.pr { copyBranch(pr) }
            return true
        case "k":
            if let pr = target.pr { openChecks(pr) }
            return true
        default:
            return false
        }
    }

    private func moveSelection(by delta: Int) {
        let ids = visibleRowIDs
        guard !ids.isEmpty else { selectedID = nil; return }
        guard let current = selectedID, let index = ids.firstIndex(of: current) else {
            selectedID = delta > 0 ? ids.first : ids.last
            return
        }
        selectedID = ids[min(max(index + delta, 0), ids.count - 1)]
    }

    private func selectedTarget() -> (item: AttentionItem?, pr: PullRequest?) {
        guard let id = selectedID else { return (nil, nil) }
        switch tab {
        case .inbox:
            if let item = attention.first(where: { $0.id == id }) { return (item, item.pr) }
        case .participated, .mine, .repo:
            if let pr = prs(for: tab)?.first(where: { $0.id == id }) { return (nil, pr) }
        }
        return (nil, nil)
    }

    private func openSelected() -> Bool {
        let target = selectedTarget()
        if let item = target.item { open(item); return true }
        if let pr = target.pr { open(pr); return true }
        return false
    }

    /// Marks an item done and moves the selection to its neighbour.
    func dismissKeepingPosition(_ item: AttentionItem) {
        let ids = visibleRowIDs
        let index = ids.firstIndex(of: item.id)
        dismiss(item)
        guard selectedID == item.id else { return }
        let remaining = visibleRowIDs
        if let index, !remaining.isEmpty {
            selectedID = remaining[min(index, remaining.count - 1)]
        } else {
            selectedID = nil
        }
    }

    private func focusSearchField() {
        guard tab != .inbox, let window = NSApp.keyWindow,
              let field = window.contentView?.firstDescendant(of: NSTextField.self, where: { $0.isEditable })
        else { return }
        window.makeFirstResponder(field)
    }

    private func updateHotKey() {
        guard globalShortcutEnabled else { hotKey = nil; return }
        // ⌥⌘P
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | optionKey)) {
            Task { @MainActor in MenuBarPanel.toggle() }
        }
    }

    // MARK: Settings

    func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Keychain.save(trimmed)
        storedToken = trimmed
        resetSession()
    }

    func useCLIToken() {
        Keychain.delete()
        storedToken = nil
        useCLI = true
        defaults.set(true, forKey: Keys.useCLI)
        resetSession()
    }

    func signOut() {
        Keychain.delete()
        storedToken = nil
        useCLI = false
        defaults.set(false, forKey: Keys.useCLI)
        resetSession()
    }

    func closeSettings() {
        showingSettings = false
        if case .repo(let repo) = tab, !repos.contains(repo) { tab = .inbox }
        Task { await refresh() }
    }

    private func resetSession() {
        notificationsLastModified = nil
        notificationsCheckedAt = nil
        liveUpdatesAvailable = true
        viewer = nil
        cachedCLIToken = nil
        currentToken = nil
        items = []
        repoPRs = [:]
        myPRs = nil
        participatedPRs = nil
        repoErrors = [:]
        lastError = nil
        lastUpdated = nil
        Task { await refresh() }
    }
}
