// PRBar — a macOS menu bar app for your open GitHub pull requests.
// Build: ./build.sh   (see README.md)
// Requires macOS 13 or later.

import SwiftUI
import AppKit
import Combine
import ServiceManagement

// MARK: - Configuration

enum Config {
    /// How often the app polls GitHub, in seconds.
    static let refreshInterval: TimeInterval = 300
    /// Considered stale (and refreshed when the panel opens) after this long.
    static let staleAfter: TimeInterval = 60
    /// Keychain generic-password service name.
    static let keychainService = "prbar-github-token"
    /// Where the GitHub CLI usually lives. A menu bar app doesn't inherit your shell PATH.
    static let ghPaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
    static let maxResults = 40
}

// MARK: - Palette

/// Muted, desaturated hues — legible against the panel's translucency without
/// shouting. Each one resolves per appearance so it holds up in light and dark.
enum Palette {
    static let sage = adaptive(light: 0x4C7458, dark: 0x8FBE9C)
    static let terracotta = adaptive(light: 0xA5564A, dark: 0xDF9C8E)
    static let ochre = adaptive(light: 0x8F6C2F, dark: 0xD3B173)
    static let periwinkle = adaptive(light: 0x566E92, dark: 0x9DB4D8)
    static let slate = adaptive(light: 0x76767F, dark: 0x94949E)
    /// Repository subheadings. A hue no status uses, so it reads as structure
    /// rather than as another piece of state.
    static let heather = adaptive(light: 0x6B568A, dark: 0xBCA8DC)

    static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

private extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - Appearance

enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    /// Tapping the button walks through the three states.
    var next: AppearanceMode {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var label: String {
        switch self {
        case .system: return "Matching system"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// nil hands the decision back to macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Setting it on the window is what makes the materials and the dynamic
/// palette colours re-resolve, so the choice lives outside the SwiftUI view.
@MainActor
final class AppearanceSetting: ObservableObject {
    private static let key = "AppearanceMode"

    @Published var mode: AppearanceMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.key) }
    }

    init() {
        let stored = UserDefaults.standard.string(forKey: Self.key) ?? ""
        mode = AppearanceMode(rawValue: stored) ?? .system
    }
}

// MARK: - Shell helper

@discardableResult
func shell(_ path: String, _ args: [String]) -> String? {
    guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = Pipe()
    do { try process.run() } catch { return nil }
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Browser tabs

/// Clicking a pull request should land you on the tab you already have open for
/// it rather than piling up duplicates. Browsers only expose their tabs over
/// AppleScript, so each running browser gets asked whether it has a match.
enum BrowserTabs {
    private enum Dialect { case chromium, safari }

    /// Only browsers that are *already running* are consulted, so nothing gets
    /// launched merely to be searched. Firefox exposes no AppleScript tab API,
    /// so links open there in a new tab as before.
    private static let browsers: [String: Dialect] = [
        "com.google.Chrome": .chromium,
        "com.google.Chrome.canary": .chromium,
        "com.brave.Browser": .chromium,
        "com.microsoft.edgemac": .chromium,
        "company.thebrowser.Browser": .chromium,
        "com.vivaldi.Vivaldi": .chromium,
        "org.chromium.Chromium": .chromium,
        "com.operasoftware.Opera": .chromium,
        "com.apple.Safari": .safari,
    ]

    /// Focuses an existing tab showing `urlString`, or opens a new one.
    static func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        Task.detached {
            if focusExistingTab(urlString) { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    private static func focusExistingTab(_ urlString: String) -> Bool {
        // The URL goes to osascript as an argument rather than spliced into the
        // script, but bail on anything that could still confuse the parser.
        guard !urlString.contains("\""), !urlString.contains("\\") else { return false }

        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier,
                  let dialect = browsers[bundleID] else { continue }
            let source = script(dialect, bundleID: bundleID)
            if shell("/usr/bin/osascript", ["-e", source, urlString]) == "found" { return true }
        }
        return false
    }

    /// Matching the URL plus any sub-page or anchor means a tab parked on the
    /// Files view still counts — while the `/` guard stops `/pull/12` from
    /// matching `/pull/123`.
    private static func script(_ dialect: Dialect, bundleID: String) -> String {
        let matches = """
        set u to (URL of t as string)
                        if u is target or u starts with (target & "/") or u starts with (target & "#") or u starts with (target & "?") then
        """

        switch dialect {
        case .chromium:
            return """
            on run argv
                set target to item 1 of argv
                tell application id "\(bundleID)"
                    repeat with w in windows
                        set i to 1
                        repeat with t in tabs of w
                            try
                                \(matches)
                                    set active tab index of w to i
                                    set index of w to 1
                                    activate
                                    return "found"
                                end if
                            end try
                            set i to i + 1
                        end repeat
                    end repeat
                end tell
                return "none"
            end run
            """
        case .safari:
            return """
            on run argv
                set target to item 1 of argv
                tell application id "\(bundleID)"
                    repeat with w in windows
                        try
                            repeat with t in tabs of w
                                \(matches)
                                    set current tab of w to t
                                    set index of w to 1
                                    activate
                                    return "found"
                                end if
                            end repeat
                        end try
                    end repeat
                end tell
                return "none"
            end run
            """
        }
    }
}

// MARK: - Token discovery

enum TokenStore {
    /// Looked up in order: environment override, Keychain, then the GitHub CLI's own token.
    static func find() -> String? {
        if let env = ProcessInfo.processInfo.environment["PRBAR_GITHUB_TOKEN"], !env.isEmpty {
            return env
        }
        if let keychain = shell("/usr/bin/security",
                                ["find-generic-password", "-s", Config.keychainService, "-w"]),
           !keychain.isEmpty {
            return keychain
        }
        for path in Config.ghPaths {
            if let token = shell(path, ["auth", "token"]), !token.isEmpty, token != "null" {
                return token
            }
        }
        return nil
    }
}

// MARK: - Model

/// Decodes to nil instead of throwing, so one odd search result can't sink the whole response.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct PullRequest: Decodable, Identifiable, Hashable {
    let number: Int
    let title: String
    let url: String
    let isDraft: Bool
    let updatedAt: Date
    let additions: Int
    let deletions: Int
    let repository: Repository
    let reviewDecision: String?
    let commits: Commits?

    var id: String { url }

    struct Repository: Decodable, Hashable { let nameWithOwner: String }

    struct Commits: Decodable, Hashable {
        let nodes: [Node]
        struct Node: Decodable, Hashable {
            let commit: Commit
            struct Commit: Decodable, Hashable {
                let statusCheckRollup: Rollup?
                struct Rollup: Decodable, Hashable { let state: String }
            }
        }
    }

    var checkState: String? { commits?.nodes.first?.commit.statusCheckRollup?.state }

    /// The one thing a glance should tell you: what state is this PR in?
    var status: Status {
        if isDraft { return .draft }
        if checkState == "FAILURE" || checkState == "ERROR" { return .checksFailing }
        if reviewDecision == "CHANGES_REQUESTED" { return .changesRequested }
        if reviewDecision == "APPROVED" { return .approved }
        if checkState == "PENDING" || checkState == "EXPECTED" { return .checksRunning }
        return .waiting
    }

    enum Status {
        case draft, checksFailing, changesRequested, approved, checksRunning, waiting

        var color: Color {
            switch self {
            case .draft: return Palette.slate
            case .checksFailing, .changesRequested: return Palette.terracotta
            case .approved: return Palette.sage
            case .checksRunning: return Palette.ochre
            case .waiting: return Palette.periwinkle
            }
        }

        var label: String {
            switch self {
            case .draft: return "Draft"
            case .checksFailing: return "Checks failing"
            case .changesRequested: return "Changes requested"
            case .approved: return "Approved"
            case .checksRunning: return "Checks running"
            case .waiting: return "Waiting on review"
            }
        }
    }
}

struct GraphQLResponse: Decodable {
    let data: Payload?
    let errors: [GraphQLError]?

    struct GraphQLError: Decodable { let message: String }

    struct Payload: Decodable {
        let viewer: Viewer
        let authored: SearchResult
        struct Viewer: Decodable { let login: String }
        struct SearchResult: Decodable { let nodes: [Lenient<PullRequest>] }
    }
}

// MARK: - GitHub client

enum GitHubError: LocalizedError {
    case noToken
    case unauthorized
    case rateLimited
    case api(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .noToken: return "No GitHub token found."
        case .unauthorized: return "GitHub rejected the token. It may be expired or missing the repo scope."
        case .rateLimited: return "Hit GitHub's rate limit. It'll clear shortly."
        case .api(let message): return message
        case .network(let message): return message
        }
    }
}

struct GitHubClient {
    private static let query = """
    query {
      viewer { login }
      authored: search(query: "is:pr is:open author:@me archived:false", type: ISSUE, first: \(Config.maxResults)) {
        nodes { ...PRFields }
      }
    }
    fragment PRFields on PullRequest {
      number
      title
      url
      isDraft
      updatedAt
      additions
      deletions
      repository { nameWithOwner }
      reviewDecision
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    }
    """

    func fetch() async throws -> (authored: [PullRequest], login: String) {
        guard let token = TokenStore.find() else { throw GitHubError.noToken }

        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        request.httpMethod = "POST"
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("PRBar", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": Self.query])
        request.timeoutInterval = 20

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GitHubError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200: break
            case 401: throw GitHubError.unauthorized
            // A 403 with budget left isn't throttling — it's a scope or SSO problem.
            case 403 where http.value(forHTTPHeaderField: "x-ratelimit-remaining") != "0":
                throw GitHubError.unauthorized
            case 403, 429: throw GitHubError.rateLimited
            default: throw GitHubError.api("GitHub returned HTTP \(http.statusCode).")
            }
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded: GraphQLResponse
        do {
            decoded = try decoder.decode(GraphQLResponse.self, from: data)
        } catch {
            throw GitHubError.api("Couldn't read GitHub's response.")
        }

        if let message = decoded.errors?.first?.message { throw GitHubError.api(message) }
        guard let payload = decoded.data else { throw GitHubError.api("GitHub returned no data.") }

        let authored = payload.authored.nodes.compactMap(\.value)
            .sorted { $0.updatedAt > $1.updatedAt }
        return (authored, payload.viewer.login)
    }
}

// MARK: - Store

@MainActor
final class PRStore: ObservableObject {
    @Published private(set) var authored: [PullRequest] = []
    @Published private(set) var login: String = ""
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsToken = false

    private let client = GitHubClient()
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Config.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Menu bar badge: how many of your pull requests are open.
    var badge: String { "\(authored.count)" }

    /// Grouped under repository subheadings, most recently touched repo first.
    var repositories: [RepoGroup] {
        Dictionary(grouping: authored, by: \.repository.nameWithOwner)
            .map { RepoGroup(name: $0.key, pullRequests: $0.value) }
            .sorted { lhs, rhs in
                (lhs.pullRequests.first?.updatedAt ?? .distantPast)
                    > (rhs.pullRequests.first?.updatedAt ?? .distantPast)
            }
    }

    struct RepoGroup: Identifiable {
        let name: String
        let pullRequests: [PullRequest]
        var id: String { name }
    }

    func refreshIfStale() {
        guard let last = lastUpdated else { refresh(); return }
        if Date().timeIntervalSince(last) > Config.staleAfter { refresh() }
    }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        Task { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        do {
            let result = try await client.fetch()
            authored = result.authored
            login = result.login
            errorMessage = nil
            needsToken = false
            lastUpdated = Date()
        } catch GitHubError.noToken {
            needsToken = true
            errorMessage = nil
        } catch {
            needsToken = false
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject private var store: PRStore
    @EnvironmentObject private var appearance: AppearanceSetting

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6)
            content
            Divider().opacity(0.6)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .preferredColorScheme(appearance.mode.colorScheme)
        .onAppear { store.refreshIfStale() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Pull requests")
                .font(.system(size: 13, weight: .semibold))
            if !store.login.isEmpty {
                Text(store.login)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                appearance.mode = appearance.mode.next
            } label: {
                Image(systemName: appearance.mode.symbol)
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("Appearance: \(appearance.mode.label)")
            if store.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 16, height: 16)
            } else {
                Button(action: store.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .help("Refresh now")
            }
        }
        .padding(.horizontal, 14)
        // Extra headroom keeps the controls clear of the window's drag region.
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var content: some View {
        if store.needsToken {
            setupView
        } else if let message = store.errorMessage, store.authored.isEmpty {
            messageView(icon: "exclamationmark.triangle", title: "Couldn't reach GitHub", detail: message)
        } else if store.authored.isEmpty, store.lastUpdated != nil {
            messageView(icon: "checkmark.circle", title: "Nothing open", detail: "You have no open pull requests.")
        } else if store.lastUpdated == nil {
            messageView(icon: "arrow.clockwise", title: "Loading", detail: "Fetching your pull requests.")
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(store.repositories) { repo in
                    Section {
                        ForEach(repo.pullRequests) { pr in
                            PRRow(pullRequest: pr)
                        }
                    } header: {
                        RepoHeader(nameWithOwner: repo.name, count: repo.pullRequests.count)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a GitHub token")
                .font(.system(size: 12, weight: .semibold))
            Text("Run this in Terminal, paste your token when prompted, then hit refresh.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("security add-generic-password -a \"$USER\" \\\n  -s prbar-github-token -w")
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            Text("Or sign in with the GitHub CLI (gh auth login) and PRBar will use that token.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func messageView(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
            Text(title).font(.system(size: 12, weight: .medium))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(updatedText)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Open GitHub") {
                BrowserTabs.open("https://github.com/pulls")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var updatedText: String {
        guard let last = store.lastUpdated else { return "Not updated yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Updated \(formatter.localizedString(for: last, relativeTo: Date()))"
    }
}

/// Repository subheading. The owner stays quiet so the repo name carries the line.
struct RepoHeader: View {
    let nameWithOwner: String
    let count: Int

    private var parts: (owner: String, repo: String) {
        let pieces = nameWithOwner.split(separator: "/", maxSplits: 1)
        guard pieces.count == 2 else { return ("", nameWithOwner) }
        return (String(pieces[0]), String(pieces[1]))
    }

    var body: some View {
        HStack(spacing: 0) {
            if !parts.owner.isEmpty {
                Text(parts.owner + "/")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.heather.opacity(0.55))
            }
            Text(parts.repo)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.heather)
                .lineLimit(1)
            Text("\(count)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.heather.opacity(0.6))
                .padding(.leading, 7)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }
}

struct PRRow: View {
    let pullRequest: PullRequest
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 0) {
                // Status rail: the colour is the whole point of the row at a glance.
                Capsule()
                    .fill(pullRequest.status.color.opacity(0.85))
                    .frame(width: 2.5)
                    .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("#\(pullRequest.number)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text(pullRequest.title)
                            .font(.system(size: 12))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Text(relativeTime)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }

                    HStack(spacing: 8) {
                        Text(pullRequest.status.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(pullRequest.status.color)
                        Text("+\(pullRequest.additions) −\(pullRequest.deletions)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 14)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isHovering ? Color.primary.opacity(0.05) : Color.clear)
        .onHover { isHovering = $0 }
        .help(pullRequest.title)
    }

    private var relativeTime: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: pullRequest.updatedAt, relativeTo: Date())
    }

    private func open() {
        BrowserTabs.open(pullRequest.url)
    }
}

// MARK: - Panel window

/// SwiftUI's `MenuBarExtra` window is a fixed size, so the panel is an
/// NSPanel instead — same behaviour, but the user can drag its edges.
final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Status bar

@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    private let store = PRStore()
    private let appearance = AppearanceSetting()
    private var statusItem: NSStatusItem?
    private var panel: PanelWindow?
    private var outsideClickMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    private enum PanelSize {
        static let key = "PanelContentSize"
        static let fallback = NSSize(width: 400, height: 480)
        static let minimum = NSSize(width: 300, height: 220)
    }

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let icon = NSImage(systemSymbolName: "arrow.triangle.pull",
                           accessibilityDescription: "Pull requests")
        // Template mode lets the menu bar tint it for light, dark and tinted bars.
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        // Keeps its slot in the menu bar across launches.
        item.autosaveName = "PRBarStatusItem"
        statusItem = item

        registerAsLoginItem()

        store.$authored
            .receive(on: RunLoop.main)
            .sink { [weak self] pullRequests in
                self?.statusItem?.button?.title = " \(pullRequests.count)"
            }
            .store(in: &cancellables)

        appearance.$mode
            .receive(on: RunLoop.main)
            .sink { [weak self] mode in
                self?.panel?.appearance = mode.nsAppearance
            }
            .store(in: &cancellables)
    }

    // MARK: Login item

    /// A menu bar app is only useful if it's actually there, so PRBar adds
    /// itself to Login Items once. If you remove it in System Settings it stays
    /// removed — the flag means we don't put it back behind your back.
    private func registerAsLoginItem() {
        let key = "DidRegisterLoginItem"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)

        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            // Not fatal: the app simply won't start itself at the next login.
            NSLog("PRBar: couldn't add itself to Login Items — \(error.localizedDescription)")
        }
    }

    // MARK: Panel lifecycle

    @objc private func togglePanel() {
        if let panel, panel.isVisible { hide() } else { show() }
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        positionBelowStatusItem(panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        store.refreshIfStale()

        // Only fires for clicks in *other* apps, so clicking our own status
        // item or the panel itself can't fight with this.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    private func hide() {
        panel?.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func makePanel() -> PanelWindow {
        let panel = PanelWindow(
            contentRect: NSRect(origin: .zero, size: savedSize()),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // A titled window gives us resize handles on every edge; hiding its
        // chrome keeps the popover look.
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.minSize = PanelSize.minimum
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.appearance = appearance.mode.nsAppearance
        panel.contentView = NSHostingView(
            rootView: PanelView()
                .environmentObject(store)
                .environmentObject(appearance)
        )
        return panel
    }

    // MARK: Geometry

    private func positionBelowStatusItem(_ panel: NSPanel) {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var origin = NSPoint(x: anchor.midX - panel.frame.width / 2,
                             y: anchor.minY - panel.frame.height - 6)

        if let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - panel.frame.width - 8)
            origin.y = max(origin.y, visible.minY + 8)
        }
        panel.setFrameOrigin(origin)
    }

    private func savedSize() -> NSSize {
        let defaults = UserDefaults.standard
        guard let stored = defaults.array(forKey: PanelSize.key) as? [Double], stored.count == 2 else {
            return PanelSize.fallback
        }
        return NSSize(width: max(stored[0], PanelSize.minimum.width),
                      height: max(stored[1], PanelSize.minimum.height))
    }

    /// Remember whatever size the user drags it to.
    func windowDidResize(_ notification: Notification) {
        guard let panel else { return }
        let size = panel.contentRect(forFrameRect: panel.frame).size
        UserDefaults.standard.set([size.width, size.height], forKey: PanelSize.key)
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StatusBarController()
        controller.start()
        self.controller = controller
    }
}

@main
enum PRBar {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
