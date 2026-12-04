import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(spacing: 0) {
            if store.showingSettings {
                SettingsView()
            } else {
                HeaderView()
                Divider()
                Group {
                    if store.needsOnboarding {
                        OnboardingView()
                    } else {
                        switch store.tab {
                        case .inbox:
                            InboxView()
                        case .participated:
                            PRListView(source: .participated).id("participated")
                        case .mine:
                            PRListView(source: .mine).id("mine")
                        case .repo(let repo):
                            PRListView(source: .repo(repo)).id(repo)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                FooterView()
            }
        }
        .frame(width: 460, height: 620)
        .background(Palette.surface.ignoresSafeArea())
        .tint(Palette.accent)
        .onAppear { store.refreshIfStale() }
    }
}

// MARK: - Header

private struct HeaderView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $store.tab) {
                Text(inboxTitle).tag(Store.Tab.inbox)
                Text("Mine").tag(Store.Tab.mine)
                Text("Participated").tag(Store.Tab.participated)
                ForEach(store.repos, id: \.self) { repo in
                    Text(repo.split(separator: "/").last.map(String.init) ?? repo).tag(Store.Tab.repo(repo))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("⌘1, ⌘2… to switch tabs")

            if let viewer = store.viewer {
                AvatarView(url: viewer.avatarURL, login: viewer.login, size: 22)
                    .help("Signed in as @\(viewer.login)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var inboxTitle: String {
        let count = store.attention.count
        return count > 0 ? "Inbox · \(count)" : "Inbox"
    }
}

// MARK: - Footer

private struct FooterView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        HStack(spacing: 8) {
            if let toast = store.toast {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.pass)
                Text(toast).lineLimit(1).truncationMode(.middle)
            } else if let error = store.lastError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(error).lineLimit(1).help(error)
            } else if let updated = store.lastUpdated {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text("Updated \(RelativeTime.long(updated))")
                }
            } else if store.isLoading {
                Text("Loading…")
            }

            Spacer()

            Button {
                Task { await store.refresh() }
            } label: {
                if store.isLoading {
                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                }
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r")
            .disabled(store.isLoading)
            .help("Refresh (⌘R)")

            Menu {
                Button("Open on GitHub") { store.open(githubURL) }
                Button("Settings…") { store.showingSettings = true }
                    .keyboardShortcut(",")
                Divider()
                Button("Quit PRBar") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.easeInOut(duration: 0.15), value: store.toast)
    }

    private var githubURL: URL {
        switch store.tab {
        case .inbox: return URL(string: "https://github.com/pulls/review-requested")!
        case .participated: return URL(string: "https://github.com/pulls?q=is%3Aopen+is%3Apr+reviewed-by%3A%40me+-author%3A%40me")!
        case .mine: return URL(string: "https://github.com/pulls")!
        case .repo(let repo): return URL(string: "https://github.com/\(repo)/pulls")!
        }
    }
}

// MARK: - Inbox

private struct InboxView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        let sections = store.inboxSections
        if sections.isEmpty {
            if store.lastUpdated == nil && store.lastError == nil {
                ProgressView().controlSize(.small)
            } else {
                EmptyState(symbol: "checkmark.seal", title: "All caught up",
                           message: "Nobody is waiting on you. New review requests, mentions and reviews on your PRs will show up here.", tint: Palette.pass)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            let collapsed = store.collapsedSections.contains(section.id)
                            Section {
                                if !collapsed {
                                    ForEach(section.items) { item in
                                        AttentionRow(item: item).id(item.id)
                                    }
                                }
                            } header: {
                                SectionHeader(title: section.title, count: section.items.count, collapsed: collapsed) {
                                    store.toggleSection(section.id)
                                }
                            }
                        }
                        if let warning = store.mentionsWarning {
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(14)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .onChange(of: store.selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.12)) { proxy.scrollTo(id) }
                }
            }
        }
    }
}

/// The PR's head branch, in monospace under the title.
private struct BranchLine: View {
    let branch: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 9))
            Text(branch)
                .font(.system(size: 10.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        .help(branch)
    }
}

private struct AttentionRow: View {
    let item: AttentionItem
    @EnvironmentObject private var store: Store
    @StateObject private var hover = LocalState(false)

    static func rail(for item: AttentionItem) -> Color { Palette.color(item.severity) }

    var body: some View {
        let selected = store.selectedID == item.id
        let expanded = store.expanded.contains(item.id)

        HoverRow(hovering: $hover.value, selected: selected, rail: Self.rail(for: item),
                 actions: AnyView(QuickActions(pr: item.pr) { store.dismissKeepingPosition(item) })) {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: item.avatarURL, login: item.avatarLogin, size: 28)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(item.reasons, id: \.self) { ReasonChip(reason: $0) }
                        Spacer(minLength: 4)
                        if let since = item.waitingSince {
                            WaitingBadge(since: since)
                        } else {
                            Text(RelativeTime.short(item.updatedAt))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(height: 18)

                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let snippet = item.snippet {
                        Text(snippet)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? 6 : 2)
                    }

                    if let pr = item.pr {
                        BranchLine(branch: pr.branch)
                    }

                    if let pr = item.pr, item.reasons.contains(.ciFailing) {
                        FailingChecksLine(pr: pr)
                    }

                    HStack(spacing: 8) {
                        Text(item.reference)
                        if let actor = item.actor {
                            Text("@\(actor)")
                        }
                        if let teams = item.teamHandles {
                            Text("for \(teams)")
                                .foregroundStyle(Palette.accent)
                                .help("Reached you through your team")
                        }
                        Spacer(minLength: 4)
                        if let pr = item.pr {
                            ReviewBadge(pr: pr)
                            CIBadge(pr: pr)
                            DisclosureButton(expanded: expanded) { store.toggleExpanded(item.id) }
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                    if expanded, let pr = item.pr {
                        PRDetails(pr: pr)
                    }
                }
            }
        }
        .onTapGesture {
            store.selectedID = item.id
            store.open(item)
        }
        .contextMenu {
            Button("Open in Browser") { store.open(item) }
            if let pr = item.pr {
                Button("Open Checks") { store.openChecks(pr) }
                Button(expanded ? "Hide Details" : "Show Details") { store.toggleExpanded(item.id) }
                Divider()
                Button("Copy Checkout Command") { store.copyCheckout(pr) }
                Button("Copy Branch Name") { store.copyBranch(pr) }
            }
            Button("Copy Link") { store.copyLink(item.url) }
            Divider()
            Button("Mark as Done") { store.dismissKeepingPosition(item) }
        }
    }
}

// MARK: - Repository

/// A list of pull requests: one repository's open PRs, or the viewer's own across repositories.
private struct PRListView: View {
    let source: Store.Tab
    @EnvironmentObject private var store: Store

    private var repo: String? {
        if case .repo(let repo) = source { return repo }
        return nil
    }

    var body: some View {
        let sections = store.listSections(for: source)
        let prs = store.prs(for: source)
        let error = repo.flatMap { store.repoErrors[$0] }

        VStack(spacing: 0) {
            RepoToolbar(total: prs?.count)

            if let error, prs == nil {
                EmptyState(symbol: "exclamationmark.triangle", title: "Couldn't load \(repo ?? "pull requests")",
                           message: error, tint: Palette.warn)
            } else if prs == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                EmptyState(symbol: "tray", title: "No pull requests", message: emptyMessage)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                            ForEach(sections) { section in
                                let collapsed = store.collapsedSections.contains(section.id)
                                Section {
                                    if !collapsed {
                                        ForEach(section.prs) { pr in
                                            PRRow(pr: pr, showsRepo: source == .mine || source == .participated).id(pr.id)
                                        }
                                    }
                                } header: {
                                    SectionHeader(title: section.title, count: section.prs.count, collapsed: collapsed) {
                                        store.toggleSection(section.id)
                                    }
                                }
                            }
                            if let error {
                                Text("Showing the last loaded list. \(error)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(14)
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    .onChange(of: store.selectedID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeInOut(duration: 0.12)) { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }

    private var emptyMessage: String {
        if !store.repoQuery.isEmpty { return "Nothing matches “\(store.repoQuery)”." }
        if source == .mine && store.repoFilter == .all { return "You have no open pull requests." }
        if source == .participated && store.repoFilter == .all { return "You have no open pull requests you reviewed." }
        return "No open pull requests match this filter."
    }
}

private struct RepoToolbar: View {
    let total: Int?
    @EnvironmentObject private var store: Store

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search  (press / )", text: $store.repoQuery)
                    .textFieldStyle(.plain)
                if !store.repoQuery.isEmpty {
                    Button { store.repoQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))

            if store.repoFilter != .all {
                Button {
                    store.repoFilter = .all
                } label: {
                    HStack(spacing: 3) {
                        Text(store.repoFilter.rawValue)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(Color.accentColor)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Clear filter")
            }

            Menu {
                Picker("Show", selection: $store.repoFilter) {
                    ForEach(RepoFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Sort by", selection: $store.repoSort) {
                    ForEach(RepoSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Group by", selection: $store.repoGrouping) {
                    ForEach(RepoGrouping.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filter, sort and group")

            if let total {
                Text("\(total) open")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct PRRow: View {
    let pr: PullRequest
    /// Shows the repository name in front of the number (for lists that span repositories).
    var showsRepo = false
    @EnvironmentObject private var store: Store
    @StateObject private var hover = LocalState(false)

    /// Only rows that need you get a rail: your review (aging), or your own PR failing.
    static func rail(for pr: PullRequest, login: String) -> Color? {
        if pr.isReviewRequested(from: login) {
            return Palette.color(.waiting(since: pr.requestTime(for: login) ?? pr.createdAt))
        }
        if pr.isAuthored(by: login) {
            if pr.ci == .failure || pr.hasConflicts { return Palette.fail }
            if pr.reviewDecision == .changesRequested { return Palette.warn }
        }
        return nil
    }

    var body: some View {
        let login = store.viewer?.login ?? ""
        let selected = store.selectedID == pr.id
        let expanded = store.expanded.contains(pr.id)
        let newComments = pr.isAuthored(by: login) ? store.newComments(on: pr) : 0

        HoverRow(hovering: $hover.value, selected: selected, rail: Self.rail(for: pr, login: login),
                 actions: AnyView(QuickActions(pr: pr))) {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: pr.authorAvatarURL, login: pr.author, size: 26)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(pr.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }

                    HStack(spacing: 6) {
                        if showsRepo {
                            Text("\(pr.repoShortName) #\(pr.number)").monospacedDigit()
                        } else {
                            Text("#\(pr.number)").monospacedDigit()
                            Text("@\(pr.author)")
                            if pr.isAuthored(by: login) { Chip(text: "You", tint: .secondary) }
                        }
                        if pr.isReviewRequested(from: login) { Chip(text: "Your review", symbol: "eye", tint: Palette.accent) }
                        if pr.hasConflicts { Chip(text: "Conflicts", symbol: "exclamationmark.triangle", tint: Palette.fail) }
                        Spacer(minLength: 4)
                        if let since = pr.waitingSince {
                            WaitingBadge(since: since)
                        } else {
                            Text(RelativeTime.short(pr.updatedAt))
                                .foregroundStyle(.tertiary)
                                .help("Updated \(RelativeTime.long(pr.updatedAt))")
                        }
                    }
                    .lineLimit(1)

                    BranchLine(branch: pr.branch)

                    if pr.ci == .failure {
                        FailingChecksLine(pr: pr)
                    }

                    HStack(spacing: 10) {
                        ReviewBadge(pr: pr)
                        CIBadge(pr: pr, showCount: true)
                        DiffStat(pr: pr)
                        if newComments > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "bubble.left.fill")
                                Text("\(newComments) new")
                            }
                            .monospacedDigit()
                            .foregroundStyle(Palette.accent)
                            .help("\(newComments) new comment\(newComments == 1 ? "" : "s") since you last opened this PR")
                        } else if pr.commentCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "bubble.left")
                                Text("\(pr.commentCount)")
                            }
                            .monospacedDigit()
                        }
                        Spacer(minLength: 4)
                        ReviewerStack(pr: pr)
                        DisclosureButton(expanded: expanded) { store.toggleExpanded(pr.id) }
                    }

                    if !pr.labels.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(pr.labels.prefix(3), id: \.self) { LabelChip(label: $0) }
                        }
                    }

                    if expanded {
                        PRDetails(pr: pr)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .onTapGesture {
            store.selectedID = pr.id
            store.open(pr)
        }
        .contextMenu {
            Button("Open in Browser") { store.open(pr) }
            Button("Open Checks") { store.openChecks(pr) }
            Button("Open Files Changed") { store.open(pr.url.appendingPathComponent("files")) }
            Button(expanded ? "Hide Details" : "Show Details") { store.toggleExpanded(pr.id) }
            Divider()
            Button("Copy Checkout Command") { store.copyCheckout(pr) }
            Button("Copy Branch Name") { store.copyBranch(pr) }
            Button("Copy Link") { store.copyLink(pr.url) }
        }
    }
}

// MARK: - Onboarding

private struct OnboardingView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
            Text("Connect to GitHub").font(.headline)
            Text("PRBar can reuse your GitHub CLI login, or a classic personal access token with the repo, read:org and notifications scopes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                if store.ghAvailable {
                    Button("Use GitHub CLI Login") { store.useCLIToken() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Paste a Token…") { store.showingSettings = true }
            }
            .padding(.top, 4)
            if let error = store.lastError {
                Text(error).font(.caption).foregroundStyle(Palette.fail)
            }
        }
        .padding(32)
    }
}
