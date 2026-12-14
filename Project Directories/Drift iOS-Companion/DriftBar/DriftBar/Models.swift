import Foundation
import AppKit
import Combine

// MARK: - Claude model

/// Single source of truth for the Claude model used by every CLI invocation
/// (chat, sessions, fixer, vision checks, generated scripts).
enum DriftClaude {
    static let model = "claude-opus-5-5"
    static let displayName = "Claude Opus 5.5"
}

// MARK: - Claude CLI lookup

/// One place that finds the `claude` CLI and builds the environment to run it.
///
/// An app opened from Finder or the Dock gets a short PATH
/// (`/usr/bin:/bin:/usr/sbin:/sbin`). `bash -lc "command -v claude"` used to find
/// an old npm install whose first line is `#!/usr/bin/env node`, and starting it
/// with the app's PATH failed with `env: node: No such file or directory` (#9).
/// So read the PATH the user's login shell really uses, pick the same `claude`
/// Terminal would, and hand that PATH to every child process.
enum ClaudeCLI {
    nonisolated(unsafe) private static var cachedShellPath: String?
    nonisolated(unsafe) private static var cachedClaude: String?
    nonisolated private static let lock = NSLock()

    /// PATH from an interactive login zsh (nvm, fnm, Homebrew all set it in
    /// .zshrc or .zprofile), with the usual install folders appended.
    nonisolated static func shellPath() -> String {
        lock.lock(); if let p = cachedShellPath { lock.unlock(); return p }; lock.unlock()
        let marker = "__DRIFT_PATH__"
        let out = run("/bin/zsh", ["-lic", "print -r -- \"\(marker)${PATH}\(marker)\""], timeout: 8)
        var parts: [String] = []
        if let out, let a = out.range(of: marker),
           let b = out.range(of: marker, range: a.upperBound..<out.endIndex) {
            parts = out[a.upperBound..<b.lowerBound].split(separator: ":").map(String.init)
        }
        let home = NSHomeDirectory()
        for extra in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                      "/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !parts.contains(extra) {
            parts.append(extra)
        }
        let path = parts.joined(separator: ":")
        lock.lock(); cachedShellPath = path; lock.unlock()
        return path
    }

    /// The newest `claude` this Mac has. Candidates are every `claude` on the
    /// login-shell PATH (Terminal's copy first) plus the copies the Claude
    /// desktop app keeps for itself. Each one is asked for `--version` and the
    /// highest wins, so an old npm install can't shadow a newer CLI; an old CLI
    /// rejects new models ("version X or newer is required"). Shell functions
    /// and aliases named `claude` are skipped. Cached for the app's lifetime.
    nonisolated static func find() -> String? {
        lock.lock(); if let c = cachedClaude { lock.unlock(); return c }; lock.unlock()
        let fm = FileManager.default
        var candidates: [String] = []
        var seen = Set<String>()
        func add(_ p: String) {
            guard fm.isExecutableFile(atPath: p) else { return }
            // Keep the real path: fnm's per-shell folders vanish when that shell exits.
            let real = (p as NSString).resolvingSymlinksInPath
            if seen.insert(real).inserted { candidates.append(real) }
        }
        for dir in shellPath().split(separator: ":") { add("\(dir)/claude") }
        add("\(NSHomeDirectory())/.claude/local/claude")
        let desktop = "\(NSHomeDirectory())/Library/Application Support/Claude/claude-code"
        for version in (try? fm.contentsOfDirectory(atPath: desktop)) ?? [] {
            for build in (try? fm.contentsOfDirectory(atPath: "\(desktop)/\(version)")) ?? [] {
                add("\(desktop)/\(version)/\(build)/claude.app/Contents/MacOS/claude")
            }
        }
        let env = ["PATH": shellPath(), "HOME": NSHomeDirectory()]
        var best: (path: String, version: [Int])?
        for c in candidates {
            guard let out = run(c, ["--version"], timeout: 10, environment: env),
                  let v = parseVersion(out) else { continue }
            if let current = best, !current.version.lexicographicallyPrecedes(v) { continue }
            best = (c, v)
        }
        let found = best?.path ?? candidates.first
        if let found { lock.lock(); cachedClaude = found; lock.unlock() }
        return found
    }

    /// "2.1.345 (Claude Code)" -> [2, 1, 345]
    nonisolated static func parseVersion(_ text: String) -> [Int]? {
        guard let token = text.split(whereSeparator: { $0 == " " || $0.isNewline })
            .first(where: { $0.first?.isNumber == true && $0.contains(".") }) else { return nil }
        let parts = token.split(separator: ".").compactMap { Int($0) }
        return parts.isEmpty ? nil : parts
    }

    /// Environment for a `claude` child process: login-shell PATH, the
    /// project's Claude account, and no API-billing variables.
    nonisolated static func environment(projectDirectory: URL?,
                                        base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        var path = shellPath()
        if let claude = find() {
            let dir = (claude as NSString).deletingLastPathComponent
            if !path.split(separator: ":").contains(Substring(dir)) { path = dir + ":" + path }
        }
        env["PATH"] = path
        // Always set (or clear) it: an inherited value would override the repo's own login.
        if let dir = configDir(for: projectDirectory), !dir.isEmpty {
            env["CLAUDE_CONFIG_DIR"] = dir
        } else {
            env.removeValue(forKey: "CLAUDE_CONFIG_DIR")  // `default`: ~/.claude
        }
        for k in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                  "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX"] {
            env.removeValue(forKey: k)
        }
        return env
    }

    /// Which Claude login a run uses (#32), the same rule as the owner's `claude` shell wrapper:
    /// - inside a repo: the nearest `.claude-account` file above it names the config folder
    ///   (`default` means ~/.claude, returned as ""); with none, ~/.claude-personal.
    /// - not tied to a repo (the Today ranking): Drift's own `claude_config_dir` setting in
    ///   ~/.config/drift/config.json (RealP, owner's choice 13 Dec 2026), else ~/.claude-personal.
    nonisolated static func configDir(for projectDirectory: URL?) -> String? {
        let home = NSHomeDirectory()
        func expand(_ p: String) -> String { p.hasPrefix("~") ? home + p.dropFirst() : p }
        if let project = projectDirectory {
            var dir: URL? = project.standardizedFileURL
            while let d = dir, d.path != "/" {
                if let raw = try? String(contentsOf: d.appendingPathComponent(".claude-account"), encoding: .utf8) {
                    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    return value == "default" || value.isEmpty ? "" : expand(value)
                }
                dir = d.deletingLastPathComponent()
            }
            return home + "/.claude-personal"
        }
        let cfgURL = URL(fileURLWithPath: home + "/.config/drift/config.json")
        if let data = try? Data(contentsOf: cfgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dir = obj["claude_config_dir"] as? String, !dir.isEmpty {
            return expand(dir)
        }
        return home + "/.claude-personal"
    }

    /// The account a login folder holds, for showing in the UI: "juls@realpeptides.co".
    nonisolated static func accountEmail(configDir: String?) -> String? {
        let dir = (configDir?.isEmpty ?? true) ? NSHomeDirectory() + "/.claude" : configDir!
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/.claude.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let acct = obj["oauthAccount"] as? [String: Any] else { return nil }
        return acct["emailAddress"] as? String
    }

    nonisolated private static func run(_ exe: String, _ args: [String], timeout: TimeInterval,
                                        environment: [String: String]? = nil) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let environment { p.environment = environment }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        // Read before waitUntilExit so a chatty shell can't fill the pipe.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Core Models

/// Decoding is deliberately tolerant: real `drift_check.py` output historically
/// used `startedAt`/`score` and omitted `iterations`, `summary.*` fields, and
/// per-screen scores. Every field below falls back instead of throwing so a
/// real run never fails to decode.
struct DriftRun: Codable, Identifiable {
    let id: String
    let projectName: String
    let timestamp: String
    let summary: RunSummary
    let screens: [DriftScreen]
    let iterations: [Iteration]

    enum CodingKeys: String, CodingKey {
        case id
        case projectName = "project_name"
        case timestamp
        case startedAt
        case summary
        case screens
        case iterations
    }

    init(id: String, projectName: String, timestamp: String, summary: RunSummary,
         screens: [DriftScreen], iterations: [Iteration]) {
        self.id = id
        self.projectName = projectName
        self.timestamp = timestamp
        self.summary = summary
        self.screens = screens
        self.iterations = iterations
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        timestamp = try c.decodeIfPresent(String.self, forKey: .timestamp)
            ?? c.decodeIfPresent(String.self, forKey: .startedAt)
            ?? ""
        summary = try c.decodeIfPresent(RunSummary.self, forKey: .summary) ?? RunSummary()
        screens = try c.decodeIfPresent([DriftScreen].self, forKey: .screens) ?? []
        iterations = try c.decodeIfPresent([Iteration].self, forKey: .iterations) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encode(summary, forKey: .summary)
        try c.encode(screens, forKey: .screens)
        try c.encode(iterations, forKey: .iterations)
    }
}

struct RunSummary: Codable {
    let overallScore: Double
    let totalScreens: Int
    let passingScreens: Int
    let reviewScreens: Int
    let criticalIssues: Int
    let majorIssues: Int
    let autoFixed: Int
    let totalIterations: Int
    let status: RunStatus

    enum CodingKeys: String, CodingKey {
        case overallScore = "overall_score"
        case totalScreens = "total_screens"
        case totalScreensDiscovered = "total_screens_discovered"
        case passingScreens = "passing_screens"
        case reviewScreens = "review_screens"
        case criticalIssues = "critical_issues"
        case majorIssues = "major_issues"
        case autoFixed = "auto_fixed"
        case totalIterations = "total_iterations"
        case status
    }

    init(overallScore: Double = 0, totalScreens: Int = 0, passingScreens: Int = 0,
         reviewScreens: Int = 0, criticalIssues: Int = 0, majorIssues: Int = 0,
         autoFixed: Int = 0, totalIterations: Int = 0, status: RunStatus = .unknown) {
        self.overallScore = overallScore
        self.totalScreens = totalScreens
        self.passingScreens = passingScreens
        self.reviewScreens = reviewScreens
        self.criticalIssues = criticalIssues
        self.majorIssues = majorIssues
        self.autoFixed = autoFixed
        self.totalIterations = totalIterations
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        overallScore = try c.decodeIfPresent(Double.self, forKey: .overallScore) ?? 0
        totalScreens = try c.decodeIfPresent(Int.self, forKey: .totalScreens)
            ?? c.decodeIfPresent(Int.self, forKey: .totalScreensDiscovered)
            ?? 0
        passingScreens = try c.decodeIfPresent(Int.self, forKey: .passingScreens) ?? 0
        reviewScreens = try c.decodeIfPresent(Int.self, forKey: .reviewScreens) ?? 0
        criticalIssues = try c.decodeIfPresent(Int.self, forKey: .criticalIssues) ?? 0
        majorIssues = try c.decodeIfPresent(Int.self, forKey: .majorIssues) ?? 0
        autoFixed = try c.decodeIfPresent(Int.self, forKey: .autoFixed) ?? 0
        totalIterations = try c.decodeIfPresent(Int.self, forKey: .totalIterations) ?? 0
        status = try c.decodeIfPresent(RunStatus.self, forKey: .status) ?? .unknown
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(overallScore, forKey: .overallScore)
        try c.encode(totalScreens, forKey: .totalScreens)
        try c.encode(passingScreens, forKey: .passingScreens)
        try c.encode(reviewScreens, forKey: .reviewScreens)
        try c.encode(criticalIssues, forKey: .criticalIssues)
        try c.encode(majorIssues, forKey: .majorIssues)
        try c.encode(autoFixed, forKey: .autoFixed)
        try c.encode(totalIterations, forKey: .totalIterations)
        try c.encode(status, forKey: .status)
    }
}

enum RunStatus: String, Codable {
    case pass
    case acceptable
    case needsReview = "needs_review"
    case fail
    case inProgress = "in_progress"
    case unknown

    /// Accepts the hyphenated / legacy status strings the Python pipeline
    /// emits (`completed`, `needs-review`, `failed`) instead of throwing.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "completed": self = .pass
        case "needs-review": self = .needsReview
        case "failed": self = .fail
        default: self = RunStatus(rawValue: raw) ?? .unknown
        }
    }
}

struct DriftScreen: Codable, Identifiable {
    var id: String { name }
    let name: String
    let score: Double
    let filePath: String
    let discrepancies: [Discrepancy]
    var screenshotPath: String? = nil
    var designPath: String? = nil

    enum CodingKeys: String, CodingKey {
        case name
        case score
        case filePath = "file_path"
        case discrepancies
        case screenshotPath = "screenshot_path"
        case designPath = "design_path"
    }

    init(name: String, score: Double, filePath: String, discrepancies: [Discrepancy],
         screenshotPath: String? = nil, designPath: String? = nil) {
        self.name = name
        self.score = score
        self.filePath = filePath
        self.discrepancies = discrepancies
        self.screenshotPath = screenshotPath
        self.designPath = designPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        // Discovery-style records carry no score/discrepancies — default them.
        score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        filePath = try c.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        discrepancies = try c.decodeIfPresent([Discrepancy].self, forKey: .discrepancies) ?? []
        screenshotPath = try c.decodeIfPresent(String.self, forKey: .screenshotPath)
        designPath = try c.decodeIfPresent(String.self, forKey: .designPath)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(score, forKey: .score)
        try c.encode(filePath, forKey: .filePath)
        try c.encode(discrepancies, forKey: .discrepancies)
        try c.encodeIfPresent(screenshotPath, forKey: .screenshotPath)
        try c.encodeIfPresent(designPath, forKey: .designPath)
    }
}

struct Discrepancy: Codable, Identifiable {
    var id: String { "\(element)-\(type)-\(severity)" }
    let type: DiscrepancyType
    let severity: Severity
    let element: String
    let expected: String
    let actual: String
    var fixHint: String? = nil
    let status: FixStatus
    let confidence: Double

    enum CodingKeys: String, CodingKey {
        case type, severity, element, expected, actual
        case fixHint = "fix_hint"
        case status, confidence
    }
}

enum DiscrepancyType: String, Codable {
    case color, spacing, typography, layout
    case missingElement = "missing_element"
    case extraElement = "extra_element"
    case alignment, content
}

enum Severity: String, Codable, CaseIterable {
    case critical, major, minor, cosmetic
}

enum FixStatus: String, Codable {
    case open, fixed
    case wontFix = "wont_fix"
}

struct Iteration: Codable, Identifiable {
    var id: Int { number }
    let number: Int
    let score: Double
    let delta: Double
    let fixed: Int
    let regressions: Int
    var timestamp: String? = nil
}

struct RunIndexEntry: Codable, Identifiable {
    let id: String
    let projectName: String
    let timestamp: String
    let overallScore: Double
    let totalScreens: Int
    let passingScreens: Int
    let status: String
    let iterations: Int

    enum CodingKeys: String, CodingKey {
        case id
        case projectName = "project_name"
        case timestamp
        case overallScore = "overall_score"
        case totalScreens = "total_screens"
        case passingScreens = "passing_screens"
        case status
        case iterations
    }
}

struct RunIndex: Codable {
    let runs: [RunIndexEntry]
}

// MARK: - Settings

struct DriftSettings: Codable {
    var figmaFileId: String = ""
    var passThreshold: Double = 0.9
    var maxIterations: Int = 5
    var simulatorDevice: String = "iPhone 16 Pro"
    var watchedProjectPath: String = ""
    var autoRunOnBuild: Bool = true
}

// MARK: - Helpers

extension Double {
    var scoreFormatted: String {
        "\(Int(self * 100))%"
    }

    var scoreColor: ScoreLevel {
        if self >= 0.9 { return .pass }
        if self >= 0.7 { return .warning }
        return .fail
    }
}

enum ScoreLevel {
    case pass, warning, fail
}

// MARK: - Walkthrough Session Models

struct WalkthroughSession: Codable, Identifiable {
    let id: String
    let app: String
    let target: String
    let scope: String
    let status: String
    let startedAt: String
    let updatedAt: String
    let events: [WalkthroughEvent]
    let artifacts: [WalkthroughArtifact]
    let markdown: String?
    let problems: String?
    let artifactsDir: String?
    let latestEvent: WalkthroughEvent?
    let currentEvent: WalkthroughEvent?
    let latestArtifact: WalkthroughArtifact?
    let latestVisualArtifact: WalkthroughArtifact?

    enum CodingKeys: String, CodingKey {
        case id, app, target, scope, status, events, artifacts, markdown, problems
        case startedAt = "started_at"
        case updatedAt = "updated_at"
        case artifactsDir = "artifacts_dir"
        case latestEvent = "latest_event"
        case currentEvent = "current_event"
        case latestArtifact = "latest_artifact"
        case latestVisualArtifact = "latest_visual_artifact"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? ""
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        // The producer only writes these keys once the first event/artifact is
        // attached — a fresh session JSON legitimately lacks them, and a thrown
        // keyNotFound here used to kill the entire live pane.
        events = try c.decodeIfPresent([WalkthroughEvent].self, forKey: .events) ?? []
        artifacts = try c.decodeIfPresent([WalkthroughArtifact].self, forKey: .artifacts) ?? []
        markdown = try c.decodeIfPresent(String.self, forKey: .markdown)
        problems = try c.decodeIfPresent(String.self, forKey: .problems)
        artifactsDir = try c.decodeIfPresent(String.self, forKey: .artifactsDir)
        latestEvent = try c.decodeIfPresent(WalkthroughEvent.self, forKey: .latestEvent)
        currentEvent = try c.decodeIfPresent(WalkthroughEvent.self, forKey: .currentEvent)
        latestArtifact = try c.decodeIfPresent(WalkthroughArtifact.self, forKey: .latestArtifact)
        latestVisualArtifact = try c.decodeIfPresent(WalkthroughArtifact.self, forKey: .latestVisualArtifact)
    }

    var displayStatus: String {
        status.replacingOccurrences(of: "-", with: " ").uppercased()
    }

    var visualArtifact: WalkthroughArtifact? {
        if let latestVisualArtifact { return latestVisualArtifact }
        return artifacts.last { $0.isVisual }
    }

    var diagnosticEvents: [WalkthroughEvent] {
        events.filter { !$0.console.isEmpty || !$0.network.isEmpty || !$0.logs.isEmpty || $0.status == "failed" || $0.status == "blocked" }
    }

    var problemEvents: [WalkthroughEvent] {
        events.filter { $0.type == "finding" || $0.type == "design-review" || $0.status == "failed" || $0.status == "blocked" }
    }
}

struct WalkthroughEvent: Codable, Identifiable {
    var id: String { "\(time)-\(type)-\(screen)-\(action)" }

    let time: String
    let type: String
    let screen: String
    let route: String
    let component: String
    let file: String
    let line: String
    let action: String
    let expected: String
    let actual: String
    let status: String
    let evidence: String
    let diagnostics: String
    let console: String
    let network: String
    let logs: String
    let severity: String
    let recommendation: String
    let variant: String
    let x: String
    let y: String
    let elementLabel: String
    let selector: String
    let confidence: String
    let screenshotLabel: String

    enum CodingKeys: String, CodingKey {
        case time, type, screen, route, component, file, line, action, expected, actual, status
        case evidence, diagnostics, console, network, logs, severity, recommendation, variant, x, y, selector, confidence
        case elementLabel = "element_label"
        case screenshotLabel = "screenshot_label"
    }

    var headline: String {
        if !action.isEmpty { return action }
        if !actual.isEmpty { return actual }
        return type
    }

    var detail: String {
        if !actual.isEmpty { return actual }
        if !expected.isEmpty { return expected }
        if !diagnostics.isEmpty { return diagnostics }
        return route
    }
}

struct WalkthroughArtifact: Codable, Identifiable {
    var id: String { path }

    let time: String
    let path: String
    let url: String
    let source: String
    let label: String
    let kind: String
    let mime: String

    var isVisual: Bool {
        mime.hasPrefix("image/") || mime.hasPrefix("video/") || kind == "screenshot"
    }
}

@MainActor
final class WalkthroughSessionStore: ObservableObject {
    @Published var latestSession: WalkthroughSession?
    @Published var latestImage: NSImage?
    /// Ignore walkthroughs that started before this (the session window sets its run's start).
    var notBefore: Date?
    @Published var sessionCount: Int = 0
    @Published var lastRefresh: Date?

    private var timer: Timer?
    private let decoder = JSONDecoder()
    private var lastSessionPath: URL?
    private var lastSessionModDate: Date?
    private var lastImagePath: String?

    var rootURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("walkthrough-sessions", isDirectory: true)
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            latestSession = nil
            latestImage = nil
            sessionCount = 0
            lastSessionPath = nil
            lastImagePath = nil
            return
        }

        let jsonFiles = entries.filter { url in
            url.pathExtension == "json" && !url.lastPathComponent.hasSuffix(".problems.json")
        }
        sessionCount = jsonFiles.count
        guard let latest = jsonFiles.max(by: { lhs, rhs in
            modificationDate(lhs) < modificationDate(rhs)
        }) else {
            latestSession = nil
            latestImage = nil
            return
        }

        // Skip re-decoding when the latest file hasn't changed — this runs
        // every 0.75s and full decode on each tick is pure main-thread churn.
        let modDate = modificationDate(latest)
        if let notBefore, modDate < notBefore {
            // Nothing from this run yet: the newest file belongs to an earlier one.
            if latestSession != nil { latestSession = nil; latestImage = nil; lastSessionPath = nil }
            return
        }
        if latest == lastSessionPath, modDate == lastSessionModDate, latestSession != nil {
            return
        }

        guard let data = try? Data(contentsOf: latest) else { return }
        let session: WalkthroughSession
        do {
            session = try decoder.decode(WalkthroughSession.self, from: data)
        } catch {
            // Surface decode failures instead of silently showing a stale pane.
            NSLog("DriftBar: failed to decode walkthrough session %@: %@",
                  latest.lastPathComponent, String(describing: error))
            return
        }

        if let notBefore, let started = ISO8601DateFormatter().date(from: session.startedAt), started < notBefore {
            return  // an older walkthrough that was touched again; not this run's
        }
        latestSession = session
        lastSessionPath = latest
        lastSessionModDate = modDate
        lastRefresh = Date()
        loadVisualArtifact(session.visualArtifact)
    }

    func openReport() {
        guard let markdown = latestSession?.markdown else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: markdown))
    }

    func revealArtifacts() {
        guard let path = latestSession?.artifactsDir else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func copyProblemsPath() {
        guard let problems = latestSession?.problems else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(problems, forType: .string)
    }

    func copyBridgeCommand(projectDirectory: URL?) {
        let repo = projectDirectory?.path ?? "$PWD"
        let command = "python3 drift.plugin/skills/drift-check/scripts/drift_check.py --repo \"\(repo)\" --platform auto"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }

    private func loadVisualArtifact(_ artifact: WalkthroughArtifact?) {
        guard let artifact, !artifact.path.isEmpty else {
            latestImage = nil
            lastImagePath = nil
            return
        }
        guard artifact.path != lastImagePath else { return }
        lastImagePath = artifact.path
        latestImage = NSImage(contentsOfFile: artifact.path)
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

// MARK: - Direct Drift Plugin Runner

enum DriftPluginPlatform: String, CaseIterable, Identifiable {
    case auto
    case ios
    case react

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .ios: return "SwiftUI"
        case .react: return "React"
        }
    }
}

@MainActor
final class DriftPluginRunner: ObservableObject {
    enum State: Equatable {
        case idle
        case running
        case completed(status: String)
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    @Published var state: State = .idle
    @Published var output: String = ""
    @Published var reportPath: String?
    @Published var dataPath: String?
    @Published var walkthroughPath: String?
    @Published var startedAt: Date?
    @Published var endedAt: Date?

    private var process: Process?
    private var stdoutHandler: FileHandle?
    private var stderrHandler: FileHandle?
    /// Guards against double-finish: stop() finishes immediately and the
    /// process's terminationHandler fires shortly after — without this the
    /// second call overwrote "Stopped by user." with an exit-code failure.
    private var finished = false

    var outputLine: String {
        output
            .split(separator: "\n", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? "Starting Drift plugin..."
    }

    func run(
        projectDirectory: URL?,
        platform: DriftPluginPlatform,
        attachToServer: Bool,
        url: String,
        recordVideo: Bool
    ) {
        guard !state.isRunning else { return }
        guard let projectDirectory else {
            state = .failed("No project directory selected.")
            return
        }
        guard let script = findRunnerScript(projectDirectory: projectDirectory) else {
            state = .failed("Could not find drift_check.py. Install Drift plugin in the project or run from the Drift companion checkout.")
            return
        }

        output = ""
        reportPath = nil
        dataPath = nil
        walkthroughPath = nil
        startedAt = Date()
        endedAt = nil
        finished = false
        state = .running

        var args = [
            script.path,
            "--repo", projectDirectory.path,
            "--platform", platform.rawValue,
            "--walkthrough-data-dir", walkthroughRoot().path
        ]
        if platform == .react || platform == .auto {
            args += ["--url", url.isEmpty ? "http://127.0.0.1:3000" : url]
            if attachToServer { args.append("--no-dev-server") }
        }
        if recordVideo && platform != .react {
            args.append("--record-video")
        }

        append("$ python3 \(args.map(shellDisplay).joined(separator: " "))\n")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = args
        task.currentDirectoryURL = projectDirectory
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = errPipe
        process = task
        stdoutHandler = outPipe.fileHandleForReading
        stderrHandler = errPipe.fileHandleForReading

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.append(text) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.append(text) }
        }

        task.terminationHandler = { [weak self] process in
            Task { @MainActor in
                self?.finish(exitCode: process.terminationStatus)
            }
        }

        do {
            try task.run()
        } catch {
            finish(exitCode: -1, error: error.localizedDescription)
        }
    }

    func stop() {
        guard state.isRunning else { return }
        process?.terminate()
        finish(exitCode: 130, error: "Stopped by user.")
    }

    func openReport() {
        guard let reportPath else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: reportPath))
    }

    func copyOutput() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
    }

    private func append(_ chunk: String) {
        output += chunk
        if output.count > 80_000 {
            let idx = output.index(output.endIndex, offsetBy: -60_000)
            output = "… earlier plugin output trimmed\n" + output[idx...]
        }
        parseJSONResultIfPresent()
    }

    private func finish(exitCode: Int32, error: String? = nil) {
        guard !finished else { return }
        finished = true
        stdoutHandler?.readabilityHandler = nil
        stderrHandler?.readabilityHandler = nil
        // Drain whatever is still buffered — the final summary JSON line is
        // frequently in here when the process exits faster than the handlers.
        // Only when the process has already exited: readDataToEndOfFile blocks
        // until EOF, and on the stop() path the child may still be dying.
        if process?.isRunning != true {
            if let h = stdoutHandler {
                let rest = h.readDataToEndOfFile()
                if !rest.isEmpty { output += String(decoding: rest, as: UTF8.self) }
            }
            if let h = stderrHandler {
                let rest = h.readDataToEndOfFile()
                if !rest.isEmpty { output += String(decoding: rest, as: UTF8.self) }
            }
        }
        stdoutHandler = nil
        stderrHandler = nil
        process = nil
        endedAt = Date()
        parseJSONResultIfPresent()

        if let error {
            state = .failed(error)
        } else if exitCode == 0 {
            state = .completed(status: parsedStatus() ?? "completed")
        } else {
            let status = parsedStatus()
            if status == "needs-review" {
                state = .completed(status: "needs-review")
            } else {
                state = .failed("Drift plugin exited with code \(exitCode).")
            }
        }
    }

    /// Finds the last full line that parses as a JSON object. The previous
    /// `lastIndex(of: "{")` approach grabbed the innermost brace and broke on
    /// any nested object or interleaved stderr text.
    private func lastJSONObject() -> [String: Any]? {
        for line in output.split(separator: "\n").reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { continue }
            if let data = trimmed.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return object
            }
        }
        return nil
    }

    private func parseJSONResultIfPresent() {
        guard let object = lastJSONObject() else { return }
        if let report = object["report"] as? String { reportPath = report }
        if let dataPath = object["data"] as? String { self.dataPath = dataPath }
        if let walkthrough = object["walkthrough"] as? String { walkthroughPath = walkthrough }
    }

    private func parsedStatus() -> String? {
        lastJSONObject()?["status"] as? String
    }

    private func findRunnerScript(projectDirectory: URL) -> URL? {
        let relative = "drift.plugin/skills/drift-check/scripts/drift_check.py"
        let candidates = [
            projectDirectory.appendingPathComponent(relative),
            projectDirectory.deletingLastPathComponent().appendingPathComponent(relative),
            URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Project Directories", isDirectory: true)
                .appendingPathComponent("Drift iOS-Companion", isDirectory: true)
                .appendingPathComponent(relative),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func walkthroughRoot() -> URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("walkthrough-sessions", isDirectory: true)
    }

    private func shellDisplay(_ value: String) -> String {
        if value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }
}
