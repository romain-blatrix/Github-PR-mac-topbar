import Foundation

enum GitHubError: LocalizedError {
    case unauthorized
    case http(Int, String)
    case graphQL(String)
    case invalidRepo(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "GitHub rejected the token."
        case .http(let code, let message): return "GitHub \(code): \(message)"
        case .graphQL(let message): return message
        case .invalidRepo(let repo): return "“\(repo)” is not an owner/repo name."
        }
    }
}

struct GitHubClient: Sendable {
    let token: String

    private static let api = URL(string: "https://api.github.com")!

    private static let graphQLDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let restDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    // MARK: Queries

    func fetchViewer() async throws -> Viewer {
        struct ViewerData: Decodable { let viewer: ActorNode }
        let (data, _) = try await graphQL(Queries.viewer, variables: [:], as: ViewerData.self)
        return Viewer(login: data.viewer.login, avatarURL: data.viewer.avatarUrl)
    }

    /// PRs waiting for the viewer's review, and the viewer's own open PRs.
    func fetchInbox(login: String) async throws -> (reviews: [PullRequest], mine: [PullRequest], participated: [PullRequest]) {
        let variables: [String: Any] = [
            "login": login,
            "reviewQuery": "is:pr is:open archived:false review-requested:@me",
            "mineQuery": "is:pr is:open archived:false author:@me",
            "participatedQuery": "is:pr is:open archived:false reviewed-by:@me -author:@me",
        ]
        let (data, _) = try await graphQL(Queries.inbox, variables: variables, as: InboxData.self)
        return (data.reviews.pullRequests, data.mine.pullRequests, data.participated.pullRequests)
    }

    /// All open PRs of a repository, most recently updated first (up to 200).
    func fetchRepoPRs(_ fullName: String, login: String) async throws -> [PullRequest] {
        let parts = fullName.split(separator: "/").map(String.init)
        guard parts.count == 2 else { throw GitHubError.invalidRepo(fullName) }

        var all: [PullRequest] = []
        var cursor: String?
        for _ in 0..<4 {
            var variables: [String: Any] = ["login": login, "owner": parts[0], "name": parts[1]]
            if let cursor { variables["after"] = cursor }
            let (data, errors) = try await graphQL(Queries.repo, variables: variables, as: RepoData.self)
            guard let repository = data.repository else {
                throw GitHubError.graphQL(errors.first ?? "Repository \(fullName) not found.")
            }
            let connection = repository.pullRequests
            all += (connection.nodes ?? []).compactMap { $0.value?.model }
            guard connection.pageInfo.hasNextPage, let next = connection.pageInfo.endCursor else { break }
            cursor = next
        }
        return all
    }

    /// Unread @mentions (personal and team) from the notifications inbox.
    func fetchMentions(login: String) async throws -> [Mention] {
        let threads = try await rest("/notifications?per_page=50", as: [NotificationThread].self)
        let relevant = threads.filter {
            $0.unread
                && ["mention", "team_mention", "comment"].contains($0.reason)
                && ["PullRequest", "Issue"].contains($0.subject.type)
        }
        let capped = Array(relevant.prefix(20))

        return await withTaskGroup(of: (Int, Mention?).self) { group in
            for (index, thread) in capped.enumerated() {
                group.addTask { (index, await self.resolve(thread, login: login)) }
            }
            var results: [(Int, Mention)] = []
            for await (index, mention) in group {
                if let mention { results.append((index, mention)) }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Result of a cheap "anything new?" check on the notifications inbox.
    struct NotificationsCheck: Sendable {
        /// True when the inbox changed since `ifModifiedSince`. Always false on the first check.
        let changed: Bool
        /// Value to send as If-Modified-Since next time.
        let lastModified: String?
        /// Seconds GitHub asks clients to wait between checks (X-Poll-Interval).
        let pollInterval: Int?
    }

    /// Asks GitHub whether the notifications inbox changed, with a conditional request.
    /// A "not modified" (304) answer doesn't count against the rate limit, so this can run every minute.
    /// Notification reasons that can change what PRBar shows. Activity on repositories you merely
    /// watch also updates the inbox, but doesn't need a refresh.
    static let relevantReasons: Set<String> = [
        "review_requested", "mention", "team_mention", "comment", "author", "ci_activity", "assign",
    ]

    /// - Parameter relevantSince: when the previous check ran. A change only counts when a thread
    ///   with a relevant reason was updated after it.
    func checkNotifications(ifModifiedSince: String?, relevantSince: Date?) async throws -> NotificationsCheck {
        let url = URL(string: Self.api.absoluteString + "/notifications?per_page=30")!
        var request = request(url, method: "GET")
        if let ifModifiedSince { request.setValue(ifModifiedSince, forHTTPHeaderField: "If-Modified-Since") }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return NotificationsCheck(changed: false, lastModified: ifModifiedSince, pollInterval: nil)
        }
        let pollInterval = http.value(forHTTPHeaderField: "X-Poll-Interval").flatMap(Int.init)
        switch http.statusCode {
        case 304:
            return NotificationsCheck(changed: false, lastModified: ifModifiedSince, pollInterval: pollInterval)
        case 200..<300:
            var changed = ifModifiedSince != nil
            if changed, let relevantSince,
               let threads = try? Self.restDecoder.decode([NotificationThread].self, from: data) {
                let cutoff = relevantSince.addingTimeInterval(-30) // allow for clock differences
                changed = threads.contains { Self.relevantReasons.contains($0.reason) && $0.updatedAt > cutoff }
            }
            return NotificationsCheck(
                changed: changed,
                lastModified: http.value(forHTTPHeaderField: "Last-Modified") ?? ifModifiedSince,
                pollInterval: pollInterval
            )
        case 401:
            throw GitHubError.unauthorized
        default:
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = json?["message"] as? String
            throw GitHubError.http(http.statusCode, message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
    }

    func markThreadRead(_ threadID: String) async throws {
        let url = Self.api.appendingPathComponent("notifications/threads/\(threadID)")
        _ = try await send(request(url, method: "PATCH"))
    }

    // MARK: Mentions

    /// Returns nil for a "comment" thread (one you took part in) whose latest comment is your own.
    private func resolve(_ thread: NotificationThread, login: String) async -> Mention? {
        let subjectURL = Self.htmlURL(fromAPI: thread.subject.url)
        var url = subjectURL ?? thread.repository.htmlUrl
        var actor: String?
        var avatar: URL?
        var snippet: String?
        var teamHandles: [String] = []

        // The latest comment is usually the one that mentioned us. If there is none, the mention is in the PR/issue body.
        if let source = thread.subject.latestCommentUrl ?? thread.subject.url,
           let comment = try? await rest(absoluteURL: source, as: CommentDTO.self) {
            let body = comment.body ?? ""
            let mentionsViewer = body.localizedCaseInsensitiveContains("@" + login)
            if thread.reason == "comment" {
                // A reply in a thread you commented on: only worth surfacing when someone else wrote it.
                guard let author = comment.user?.login, author.caseInsensitiveCompare(login) != .orderedSame else { return nil }
                url = comment.htmlUrl ?? url
                actor = author
                avatar = comment.user?.avatarUrl
                snippet = Self.snippet(body)
            } else if thread.reason == "team_mention" || mentionsViewer {
                url = comment.htmlUrl ?? url
                actor = comment.user?.login
                avatar = comment.user?.avatarUrl
                snippet = Self.snippet(body)
                if thread.reason == "team_mention" { teamHandles = Self.teamHandles(in: body) }
            }
        }

        return Mention(
            threadID: thread.id,
            reason: thread.reason,
            title: thread.subject.title,
            repo: thread.repository.fullName,
            number: subjectURL.flatMap { Int($0.lastPathComponent) },
            url: url,
            updatedAt: thread.updatedAt,
            actor: actor,
            actorAvatarURL: avatar,
            snippet: snippet,
            teams: teamHandles
        )
    }

    /// Team handles in a comment, like "@acme/web-core", without the "@".
    static func teamHandles(in body: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\w@])@([A-Za-z0-9-]+/[A-Za-z0-9_.-]+)") else { return [] }
        let range = NSRange(body.startIndex..., in: body)
        var seen = Set<String>()
        return regex.matches(in: body, range: range).compactMap { match in
            guard let handleRange = Range(match.range(at: 1), in: body) else { return nil }
            let handle = String(body[handleRange]).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return seen.insert(handle.lowercased()).inserted ? handle : nil
        }
    }

    static func htmlURL(fromAPI string: String?) -> URL? {
        guard var string else { return nil }
        string = string.replacingOccurrences(of: "https://api.github.com/repos/", with: "https://github.com/")
        string = string.replacingOccurrences(of: "/pulls/", with: "/pull/")
        return URL(string: string)
    }

    static func snippet(_ body: String?) -> String? {
        guard let body else { return nil }
        let lines = body
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") && !$0.hasPrefix("<!--") }
        let text = lines.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }

    // MARK: Transport

    private func request(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("PRBar", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func rest<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try await rest(absoluteURL: Self.api.absoluteString + path, as: type)
    }

    private func rest<T: Decodable>(absoluteURL: String, as type: T.Type) async throws -> T {
        guard let url = URL(string: absoluteURL) else { throw GitHubError.http(0, "Bad URL \(absoluteURL)") }
        let data = try await send(request(url, method: "GET"))
        return try Self.restDecoder.decode(T.self, from: data)
    }

    private func graphQL<T: Decodable>(_ query: String, variables: [String: Any], as type: T.Type) async throws -> (T, [String]) {
        var request = request(Self.api.appendingPathComponent("graphql"), method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let data = try await send(request)
        let response = try Self.graphQLDecoder.decode(GraphQLResponse<T>.self, from: data)
        let messages = response.errors?.map(\.message) ?? []
        guard let payload = response.data else {
            throw GitHubError.graphQL(messages.first ?? "Empty response from GitHub.")
        }
        return (payload, messages)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return data }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw GitHubError.unauthorized
        default:
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = json?["message"] as? String
            throw GitHubError.http(http.statusCode, message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
    }
}

// MARK: - GraphQL documents

enum Queries {
    static let prFields = """
    fragment PRFields on PullRequest {
      id number title url isDraft createdAt updatedAt
      reviewDecision mergeable additions deletions headRefName
      repository { nameWithOwner }
      author { login avatarUrl(size: 64) }
      comments { totalCount }
      recentComments: comments(last: 10) { nodes { createdAt author { login } } }
      reviewThreads(last: 20) {
        nodes { comments(last: 5) { nodes { createdAt author { login } } } }
      }
      labels(first: 20) { nodes { name color } }
      reviewRequests(first: 20) {
        nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug } } }
      }
      latestOpinionatedReviews(first: 20) {
        nodes { state author { login avatarUrl(size: 64) } }
      }
      viewerReviews: reviews(author: $login, first: 1) { totalCount }
      latestReviews(first: 30) {
        nodes { state submittedAt url author { login avatarUrl(size: 64) } }
      }
      timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 30) {
        nodes {
          ... on ReviewRequestedEvent {
            createdAt
            requestedReviewer { __typename ... on User { login } ... on Team { slug } }
          }
        }
      }
      commits(last: 1) {
        nodes {
          commit {
            statusCheckRollup {
              state
              contexts(first: 60) {
                nodes {
                  __typename
                  ... on CheckRun { name status conclusion detailsUrl }
                  ... on StatusContext { context state targetUrl }
                }
              }
            }
          }
        }
      }
    }
    """

    static let viewer = "query { viewer { login avatarUrl(size: 64) } }"

    static let inbox = """
    query Inbox($login: String!, $reviewQuery: String!, $mineQuery: String!, $participatedQuery: String!) {
      reviews: search(query: $reviewQuery, type: ISSUE, first: 50) { nodes { ... on PullRequest { ...PRFields } } }
      mine: search(query: $mineQuery, type: ISSUE, first: 50) { nodes { ... on PullRequest { ...PRFields } } }
      participated: search(query: $participatedQuery, type: ISSUE, first: 50) { nodes { ... on PullRequest { ...PRFields } } }
    }
    """ + "\n" + prFields

    static let repo = """
    query Repo($login: String!, $owner: String!, $name: String!, $after: String) {
      repository(owner: $owner, name: $name) {
        pullRequests(states: OPEN, first: 50, after: $after, orderBy: {field: UPDATED_AT, direction: DESC}) {
          pageInfo { hasNextPage endCursor }
          nodes { ...PRFields }
        }
      }
    }
    """ + "\n" + prFields
}

// MARK: - Decoding

private struct GraphQLResponse<T: Decodable>: Decodable {
    let data: T?
    let errors: [GraphQLErrorDTO]?
}

private struct GraphQLErrorDTO: Decodable {
    let message: String
}

/// Decodes to nil instead of failing, for search nodes that aren't pull requests (they come back as `{}`).
struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        do {
            value = try T(from: decoder)
        } catch {
            value = nil
            if let container = try? decoder.container(keyedBy: AnyKey.self), !container.allKeys.isEmpty {
                NSLog("PRBar: skipped a node that failed to decode: \(error)")
            }
        }
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue }
}

struct Connection<T: Decodable>: Decodable {
    let nodes: [T?]?
    var items: [T] { (nodes ?? []).compactMap { $0 } }
}

struct ActorNode: Decodable {
    let login: String
    let avatarUrl: URL?
}

private struct InboxData: Decodable {
    let reviews: SearchConnection
    let mine: SearchConnection
    let participated: SearchConnection
}

private struct SearchConnection: Decodable {
    let nodes: [Lossy<PRNode>]?
    var pullRequests: [PullRequest] { (nodes ?? []).compactMap { $0.value?.model } }
}

private struct RepoData: Decodable {
    let repository: RepositoryNode?

    struct RepositoryNode: Decodable {
        let pullRequests: PRConnection
    }

    struct PRConnection: Decodable {
        let pageInfo: PageInfo
        let nodes: [Lossy<PRNode>]?
    }

    struct PageInfo: Decodable {
        let hasNextPage: Bool
        let endCursor: String?
    }
}

struct PRNode: Decodable {
    let id: String
    let number: Int
    let title: String
    let url: URL
    let isDraft: Bool
    let createdAt: Date
    let updatedAt: Date
    let reviewDecision: String?
    let mergeable: String
    let additions: Int
    let deletions: Int
    let headRefName: String
    let repository: RepositoryName
    let author: ActorNode?
    let comments: Count
    let recentComments: Connection<CommentNode>?
    let reviewThreads: Connection<ThreadNode>?
    let labels: Connection<LabelNode>?
    let reviewRequests: Connection<ReviewRequestNode>
    let latestOpinionatedReviews: Connection<ReviewNode>
    let viewerReviews: Count
    let commits: Connection<CommitNode>
    let timelineItems: Connection<Lossy<RequestEventNode>>?
    let latestReviews: Connection<ReviewEventNode>?

    struct ReviewEventNode: Decodable {
        let state: String
        let submittedAt: Date?
        let url: URL?
        let author: ActorNode?
    }

    struct RequestEventNode: Decodable {
        let createdAt: Date
        let requestedReviewer: ReviewRequestNode.Reviewer?
    }

    struct CommentNode: Decodable {
        let createdAt: Date
        let author: ActorNode?
    }

    struct ThreadNode: Decodable {
        let comments: Connection<CommentNode>
    }

    struct RepositoryName: Decodable { let nameWithOwner: String }
    struct Count: Decodable { let totalCount: Int }
    struct LabelNode: Decodable { let name: String; let color: String }

    struct ReviewRequestNode: Decodable {
        let requestedReviewer: Reviewer?

        struct Reviewer: Decodable {
            let typename: String
            let login: String?
            let slug: String?

            enum CodingKeys: String, CodingKey {
                case typename = "__typename", login, slug
            }
        }
    }

    struct ReviewNode: Decodable {
        let state: String
        let author: ActorNode?
    }

    struct CommitNode: Decodable {
        let commit: Commit
        struct Commit: Decodable { let statusCheckRollup: Rollup? }
        struct Rollup: Decodable {
            let state: String
            let contexts: Connection<ContextNode>
        }
    }

    struct ContextNode: Decodable {
        let typename: String
        let name: String?
        let status: String?
        let conclusion: String?
        let detailsUrl: String?
        let context: String?
        let state: String?
        let targetUrl: String?

        enum CodingKeys: String, CodingKey {
            case typename = "__typename", name, status, conclusion, detailsUrl, context, state, targetUrl
        }

        var check: Check {
            if typename == "CheckRun" {
                let state: CIState
                if status != "COMPLETED" {
                    state = .pending
                } else {
                    switch conclusion {
                    case "SUCCESS": state = .success
                    case "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE": state = .failure
                    default: state = .none
                    }
                }
                return Check(name: name ?? "Check", state: state, url: detailsUrl.flatMap(URL.init(string:)))
            }
            let state: CIState
            switch self.state {
            case "SUCCESS": state = .success
            case "FAILURE", "ERROR": state = .failure
            case "PENDING", "EXPECTED": state = .pending
            default: state = .none
            }
            return Check(name: context ?? "Status", state: state, url: targetUrl.flatMap(URL.init(string:)))
        }
    }

    var model: PullRequest {
        let rollup = commits.items.first?.commit.statusCheckRollup
        let checks = (rollup?.contexts.items ?? []).map(\.check)

        var users: [String] = []
        var teams: [String] = []
        for request in reviewRequests.items {
            guard let reviewer = request.requestedReviewer else { continue }
            if let login = reviewer.login {
                users.append(login)
            } else if let slug = reviewer.slug {
                teams.append(slug)
            }
        }

        var requestedAt: [String: Date] = [:]
        for event in (timelineItems?.items ?? []).compactMap(\.value) {
            guard let reviewer = event.requestedReviewer else { continue }
            if let login = reviewer.login {
                requestedAt["user:" + login.lowercased()] = event.createdAt
            } else if let slug = reviewer.slug {
                requestedAt["team:" + slug.lowercased()] = event.createdAt
            }
        }

        let reviews = latestOpinionatedReviews.items.compactMap { node -> Review? in
            guard let author = node.author else { return nil }
            return Review(login: author.login, avatarURL: author.avatarUrl, state: node.state)
        }

        return PullRequest(
            id: id,
            number: number,
            title: title,
            url: url,
            repo: repository.nameWithOwner,
            author: author?.login ?? "ghost",
            authorAvatarURL: author?.avatarUrl,
            isDraft: isDraft,
            createdAt: createdAt,
            updatedAt: updatedAt,
            reviewDecision: ReviewDecision(reviewDecision),
            mergeable: mergeable,
            additions: additions,
            deletions: deletions,
            branch: headRefName,
            commentCount: comments.totalCount,
            recentComments: (recentComments?.items ?? []
                + (reviewThreads?.items ?? []).flatMap { $0.comments.items })
                .map { CommentEvent(login: $0.author?.login ?? "ghost", createdAt: $0.createdAt) },
            labels: (labels?.items ?? []).map { PRLabel(name: $0.name, color: $0.color) },
            requestedUsers: users,
            requestedTeams: teams,
            reviews: reviews,
            viewerHasReviewed: viewerReviews.totalCount > 0,
            ci: CIState.summarize(checks, rollup: rollup?.state),
            checks: checks,
            reviewRequestedAt: requestedAt,
            reviewEvents: (latestReviews?.items ?? []).compactMap { node -> ReviewEvent? in
                guard let author = node.author, let submittedAt = node.submittedAt, node.state != "PENDING" else { return nil }
                return ReviewEvent(login: author.login, avatarURL: author.avatarUrl, state: node.state,
                                   submittedAt: submittedAt, url: node.url)
            }
        )
    }
}

private struct NotificationThread: Decodable {
    let id: String
    let reason: String
    let unread: Bool
    let updatedAt: Date
    let subject: Subject
    let repository: Repository

    struct Subject: Decodable {
        let title: String
        let url: String?
        let latestCommentUrl: String?
        let type: String
    }

    struct Repository: Decodable {
        let fullName: String
        let htmlUrl: URL
    }
}

private struct CommentDTO: Decodable {
    let htmlUrl: URL?
    let body: String?
    let user: User?

    struct User: Decodable {
        let login: String
        let avatarUrl: URL?
    }
}
