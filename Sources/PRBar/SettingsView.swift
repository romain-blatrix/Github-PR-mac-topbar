import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @StateObject private var tokenState = LocalState("")
    @StateObject private var launchState = LocalState(SMAppService.mainApp.status == .enabled)
    @StateObject private var loginErrorState = LocalState<String?>(nil)

    private var tokenInput: String { tokenState.value }
    private var loginItemError: String? { loginErrorState.value }

    private static let tokenURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:org,notifications&description=PRBar")!

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Settings").font(.system(size: 13, weight: .semibold))
                HStack {
                    Button {
                        store.closeSettings()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                            Text("Done")
                        }
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            Form {
                Section("GitHub") {
                    LabeledContent("Account") {
                        if let viewer = store.viewer {
                            HStack(spacing: 6) {
                                AvatarView(url: viewer.avatarURL, login: viewer.login, size: 18)
                                Text("@\(viewer.login)")
                            }
                        } else {
                            Text("Not connected").foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Token", value: tokenSourceText)

                    SecureField("Personal access token", text: $tokenState.value, prompt: Text("ghp_…"))
                    HStack {
                        Button("Save Token") {
                            store.saveToken(tokenInput)
                            tokenState.value = ""
                        }
                        .disabled(tokenInput.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button("Use GitHub CLI") { store.useCLIToken() }
                            .disabled(!store.ghAvailable)
                            .help(store.ghAvailable ? "Use the token from `gh auth login`" : "GitHub CLI (gh) not found")

                        Spacer()

                        Button("Sign Out", role: .destructive) { store.signOut() }
                            .disabled(store.tokenSource == .none)
                    }
                    Link("Create a classic token on GitHub…", destination: Self.tokenURL)
                        .font(.caption)
                    if let warning = store.mentionsWarning {
                        Text(warning).font(.caption).foregroundStyle(Palette.warn)
                    }
                }

                Section {
                    TextField("Repositories", text: $store.reposText, prompt: Text("owner/repo, owner/repo"))
                } header: {
                    Text("Repositories")
                } footer: {
                    Text("Optional. Each repository gets a tab listing all its open pull requests, for example octocat/hello-world. Separate with commas. Your inbox and your own PRs work without any.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Labels", text: $store.holdLabelsText, prompt: Text("wip, mirakl/front-core: work in progress"))
                } header: {
                    Text("Not ready for review")
                } footer: {
                    Text("Optional. Separate with commas. A bare label applies to every repository; prefix it with a repository to scope it, as in mirakl/front-core: work in progress. A PR with a matching label (case insensitive) is treated like a draft: it leaves your review inbox and \"Needs review\", and moves to the Drafts group.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Inbox") {
                    Toggle("Include review requests sent to my teams", isOn: $store.includeTeamRequests)
                    Toggle("Show my approved PRs as ready to merge", isOn: $store.includeReadyToMerge)
                }

                Section("Notifications") {
                    Toggle("Show notifications", isOn: $store.notificationsEnabled)
                    Group {
                        Toggle("Review requested or re-requested", isOn: $store.notifyReviewRequests)
                        Toggle("Mentioned in a comment", isOn: $store.notifyMentions)
                        Toggle("A draft or not-ready PR becomes ready for review", isOn: $store.notifyReadyForReview)
                        Toggle("Reply to a comment I wrote", isOn: $store.notifyReplies)
                        Toggle("Include requests and mentions for my teams", isOn: $store.notifyTeams)
                        Toggle("New review on my PRs", isOn: $store.notifyReviewsOnMyPRs)
                        Toggle("CI failing, conflicts or ready to merge on my PRs", isOn: $store.notifyMyPRStatus)
                    }
                    .padding(.leading, 12)
                    .disabled(!store.notificationsEnabled)
                }
                .disabled(!Notifier.isAvailable)

                Section("Menu bar") {
                    Toggle("Count my PRs in the menu bar number", isOn: $store.menuBarCountsMyPRs)
                    Text("Off: the number counts people waiting on you (reviews and mentions). The dot shows the most urgent thing in your inbox: red for failing CI, conflicts or a review waiting 3+ working days; amber for changes requested or a review waiting a day; indigo for something new; green when your PRs are ready to merge.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Open PRBar with ⌥⌘P from anywhere", isOn: $store.globalShortcutEnabled)
                }

                Section("General") {
                    Picker("Full refresh every", selection: $store.pollInterval) {
                        Text("2 minutes").tag(120)
                        Text("5 minutes").tag(300)
                        Text("10 minutes").tag(600)
                        Text("15 minutes").tag(900)
                    }
                    Text(store.liveUpdatesAvailable
                         ? "New review requests, mentions and reviews arrive within about a minute: PRBar checks your GitHub notifications every minute, which costs nothing when nothing changed. The full refresh catches CI and repository changes."
                         : "Your token can't read notifications, so PRBar refreshes everything every 2 minutes. Use a classic token with the notifications scope to get updates within a minute.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Launch at login", isOn: launchBinding)
                        .disabled(!Notifier.isAvailable)
                    if !Notifier.isAvailable {
                        Text("Notifications and launch at login need the bundled app (run ./build.sh).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let loginItemError {
                        Text(loginItemError).font(.caption).foregroundStyle(Palette.fail)
                    }
                }

                Section("Keyboard") {
                    ShortcutRow(keys: "↑ ↓", action: "Move through the list")
                    ShortcutRow(keys: "↩", action: "Open in browser")
                    ShortcutRow(keys: "Space  → ←", action: "Show or hide checks and reviewers")
                    ShortcutRow(keys: "E", action: "Mark as done (Inbox)")
                    ShortcutRow(keys: "C", action: "Copy gh checkout command")
                    ShortcutRow(keys: "B", action: "Copy branch name")
                    ShortcutRow(keys: "K", action: "Open checks")
                    ShortcutRow(keys: "/", action: "Search (repository tabs)")
                    ShortcutRow(keys: "⌘1  ⌘2", action: "Switch tabs")
                    ShortcutRow(keys: "⌘R", action: "Refresh")
                    ShortcutRow(keys: "⌥⌘P", action: "Open PRBar from anywhere")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    private var tokenSourceText: String {
        switch store.tokenSource {
        case .keychain: return "Personal access token (Keychain)"
        case .cli: return "GitHub CLI"
        case .none: return "None"
        }
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { launchState.value },
            set: { enabled in
                do {
                    if enabled {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                    launchState.value = enabled
                    loginErrorState.value = nil
                } catch {
                    loginErrorState.value = error.localizedDescription
                }
            }
        )
    }
}

private struct ShortcutRow: View {
    let keys: String
    let action: String

    var body: some View {
        LabeledContent(action) {
            Text(keys)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
        }
    }
}
