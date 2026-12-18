# PRBar

A native macOS menu bar app that shows the GitHub pull requests that need you: review requests, mentions, reviews on your PRs, failing CI. Optionally, it also lists every open PR of the repositories you follow.

Everything is per person. PRBar signs in with your own GitHub account, shows your own review requests and PRs, and keeps your token in your own Keychain. Nothing is shared, and there is no server: the app only talks to GitHub.

## Install

### From a release

1. Download `PRBar.zip` from the [Releases](../../releases) page and unzip it.
2. Move `PRBar.app` to `/Applications`.
3. The app isn't notarized by Apple, so macOS blocks the first launch. Either right click the app › **Open** › **Open**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PRBar.app
   ```

### From source

Needs macOS 14+ and the Xcode command line tools (`xcode-select --install`).

```bash
git clone <this repository>
cd PRBar
./build.sh --install
```

Building it yourself avoids the Gatekeeper warning entirely.

## Connect your GitHub account

On first launch PRBar asks how to sign in:

- **GitHub CLI** (easiest): if you've run `gh auth login`, PRBar reuses that login. Nothing to paste.
- **Personal access token**: create a [classic token](https://github.com/settings/tokens/new?scopes=repo,read:org,notifications&description=PRBar) with the `repo`, `read:org` and `notifications` scopes and paste it in Settings. Fine-grained tokens work too, but can't read notifications, so you lose mentions and the one-minute updates.

If your organization enforces SAML single sign-on and you see an SSO error, open GitHub › Settings › Developer settings › Tokens, then **Configure SSO › Authorize** for that organization. A `gh` login is usually already authorized.

## Configure

Gear icon › Settings:

- **Repositories** (optional): `owner/repo` names, separated by commas. Each one gets a tab with all its open PRs. Your inbox and your own PRs work without any.
- **Not ready for review**: labels (e.g. `wip, mirakl/front-core: work in progress`) that mark a PR as not ready. A bare label applies to every repository; `owner/repo: label` applies to that repository only. Such PRs are treated like drafts: they leave your review inbox and "Needs review", and appear under "Drafts and not ready".
- **Inbox**: include review requests sent to your teams, show your approved PRs as ready to merge.
- **Notifications**: on or off for review requests, mentions, new reviews on your PRs, and CI or conflict changes.
- **Menu bar**: what the number counts, and the ⌥⌘P shortcut.
- **Full refresh interval** and **launch at login**.

## What it shows

**Inbox** (the number in the menu bar)
- **Waiting for your review**: review requested, re-requested (you reviewed and they asked again), or requested from one of your teams
- **Your pull requests**: changes requested, CI failing, merge conflicts, and approved + green ("ready to merge")
- **Mentions**: unread @mentions and team mentions, with the comment

Hover a row and click the check mark (or press E) to mark it as done. It comes back if the PR gets new activity. Opening a mention marks it as read on GitHub.

**Mine**: all your open PRs across every repository, grouped by status.

**Repository tabs**: every open PR of each repository you follow, grouped into Needs your review, Awaiting review, Changes requested, Approved and Drafts. Filter (Mine, Needs review, Requested from me, Failing CI, Approved), sort (updated, newest, oldest, waiting longest, size) and group (status, author, none).

Each row shows review status, reviewers, CI status, diff size and labels. Expand a row (chevron, Space or →) to see every check with a link and each reviewer's state. Review requests show how long they've been waiting, turning amber after one working day and red after three.

## Notifications and updates

Native macOS notifications, each switchable in Settings:
- review requested or re-requested, including requests sent to one of your teams
- mentioned in a comment, including team handles like `@acme/web-core`
- a draft, or a PR with a "not ready" label, becomes ready for review (in your followed repositories and inbox)
- new review on one of your PRs: approved, changes requested or commented
- CI failing, conflicts or ready to merge on your PRs

Team notifications name the team ("Review requested from @web-core", "@alice mentioned @acme/web-core") and have their own switch, since busy teams can be noisy. Clicking a notification opens the PR. The first refresh after install only records what already exists, so you aren't flooded.

PRBar checks your GitHub notifications every minute with a conditional request. When nothing changed, GitHub answers "not modified" and the check doesn't count against your rate limit. As soon as something new arrives, PRBar runs a full refresh, so you hear about it within about a minute. A full refresh also runs every 5 minutes (configurable) to catch CI and repository changes.

## Menu bar

The number counts people waiting on you (review requests and mentions). The dot on the icon shows the most urgent thing in your inbox:
- red: CI failing or conflicts on your PRs, or a review waiting 3+ working days
- amber: changes requested on your PRs, or a review waiting a working day
- indigo: something new is waiting on you
- green: your PRs are ready to merge

## Keyboard

| Key | Action |
| --- | --- |
| ↑ ↓ | Move through the list |
| ↩ | Open in browser |
| Space, → ← | Show or hide details |
| E | Mark as done (Inbox) |
| C / B | Copy checkout command / branch |
| K | Open checks |
| / | Search |
| ⌘1, ⌘2, ⌘3 | Switch tabs |
| ⌘R | Refresh |
| ⌥⌘P | Open PRBar from anywhere |

## Privacy and security

- **Your token** stays in your login Keychain (or in the GitHub CLI's own store). It's never written to a file, logged, or sent anywhere but `api.github.com`.
- **Settings** live in `~/Library/Preferences/<bundle id>.plist`, along with which items you marked as done.
- **Network**: PRBar only talks to `api.github.com`, plus GitHub's avatar servers for profile pictures. There's no telemetry and no server of its own.
- **Permissions**: the app reads with the scopes you give it. The only write it does is marking a mention as read when you open it.

## Build options

```bash
./build.sh            # build build/PRBar.app
./build.sh --install  # build, copy to /Applications and launch
./build.sh --zip      # build and package build/PRBar.zip to share
```

Environment variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `BUNDLE_ID` | `io.github.prbar.PRBar` | App identifier. Also names the Keychain item and the settings file. |
| `VERSION` | latest git tag, else `1.0` | Version shown in Finder |
| `UNIVERSAL` | `0` | `1` builds for Apple Silicon and Intel (needs full Xcode) |

`swift run` works for quick iteration, without notifications or launch at login.

## Releasing

Pushing a version tag builds a universal app on GitHub Actions and attaches `PRBar.zip` to a new release:

```bash
git tag v1.0
git push origin v1.0
```

## Uninstall

```bash
rm -rf /Applications/PRBar.app
defaults delete io.github.prbar.PRBar
security delete-generic-password -s io.github.prbar.PRBar -a github-token
```

Use your own identifier if you built with a custom `BUNDLE_ID`.

## Notes

- After a rebuild, macOS may ask once to let PRBar read its Keychain item, because the ad-hoc signature changes.
- GitHub search can lag about a minute behind, so a brand-new review request may take one refresh to appear.

## License

MIT. See [LICENSE](LICENSE).
