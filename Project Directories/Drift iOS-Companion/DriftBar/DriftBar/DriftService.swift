import Foundation
import Combine
import AppKit

@MainActor
final class DriftService: ObservableObject {
    @Published var latestRun: DriftRun?
    @Published var runHistory: [RunIndexEntry] = []
    @Published var isRunning = false
    @Published var currentPhase: String?
    @Published var lastError: String?
    @Published var settings = DriftSettings()

    private let settingsURL: URL
    private var reportsDir: URL?
    private var buildWatcher: BuildWatcher?
    private var sessionObservers: Set<AnyCancellable> = []

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let driftDir = appSupport.appendingPathComponent("DriftBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: driftDir, withIntermediateDirectories: true)
        settingsURL = driftDir.appendingPathComponent("settings.json")
        loadSettings()

        // Restore project path from saved settings
        if !settings.watchedProjectPath.isEmpty {
            reportsDir = URL(fileURLWithPath: settings.watchedProjectPath)
                .appendingPathComponent("drift-reports", isDirectory: true)
            loadReports()
        }

        // Mirror the shared session's live state into our @Published surface
        // so the MenuBarView header spinner ("Analyzing…") actually tracks
        // reality. DriftSessionWindowManager owns the session; we just watch.
        let session = DriftSessionWindowManager.shared.session
        session.$status
            .map { $0 == .running }
            .receive(on: RunLoop.main)
            .assign(to: \.isRunning, on: self)
            .store(in: &sessionObservers)
        session.$currentPhase
            .receive(on: RunLoop.main)
            .assign(to: \.currentPhase, on: self)
            .store(in: &sessionObservers)
    }

    // MARK: - Watching

    /// Newest build log seen for the watched project; nil until the first check.
    private var lastSeenBuildLog: Date?

    func startWatching() {
        guard buildWatcher == nil else { return }

        buildWatcher = BuildWatcher(
            onBuildCompleted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.settings.autoRunOnBuild, !AuditFixer.isActive else { return }
                    // DerivedData changes for every project and whenever a folder is created or
                    // deleted. Only a new build log of the watched project counts as a build (#29).
                    let path = self.settings.watchedProjectPath
                    let since = self.lastSeenBuildLog
                    let newest = await Task.detached(priority: .utility) {
                        BuildWatcher.newestBuildLog(forProject: path)
                    }.value
                    guard let newest, newest > (since ?? .distantPast) else { return }
                    self.lastSeenBuildLog = newest
                    guard since != nil else { return }  // first look only sets the baseline
                    // After a build: the local audit only. A Drift check opens a window and uses
                    // Claude, so it runs only when clicked.
                    AuditStore.shared.autoScanIfConfigured(path: path)
                }
            },
            onReportsChanged: { [weak self] in
                Task { @MainActor in
                    self?.loadReports()
                }
            }
        )

        buildWatcher?.watchDerivedData()

        if !settings.watchedProjectPath.isEmpty {
            buildWatcher?.watchReports(at: settings.watchedProjectPath)
        }
    }

    // MARK: - Settings

    func loadSettings() {
        guard let data = try? Data(contentsOf: settingsURL),
              let loaded = try? JSONDecoder().decode(DriftSettings.self, from: data) else { return }
        settings = loaded
    }

    func saveSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: settingsURL)
    }

    // MARK: - Project Selection

    func selectProject() {
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Select your iOS project folder"
        panel.prompt = "Select"
        panel.level = .floating
        // Start in the user's home (not Desktop) so macOS doesn't prompt for Desktop TCC.
        // If they already picked a project once, re-open at its parent.
        if !settings.watchedProjectPath.isEmpty {
            let parent = URL(fileURLWithPath: settings.watchedProjectPath).deletingLastPathComponent()
            panel.directoryURL = parent
        } else {
            panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        }

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.setProjectPath(url.path)
            }
        }
    }

    func setProjectPath(_ path: String) {
        // Validate path exists and is a directory
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            lastError = "Invalid project path: \(path)"
            return
        }

        settings.watchedProjectPath = path
        reportsDir = URL(fileURLWithPath: path).appendingPathComponent("drift-reports", isDirectory: true)
        clearScreenshotCache()
        saveSettings()
        loadReports()
        buildWatcher?.watchReports(at: path)
    }

    // MARK: - Screenshot Discovery

    // Screenshot cache to avoid repeated disk I/O
    private var screenshotCache: [String: NSImage?] = [:]

    /// Scan the project directory for simulator screenshots and match them to screens.
    /// Results are cached per screen name.
    func findScreenshot(for screenName: String) -> NSImage? {
        if let cached = screenshotCache[screenName] {
            return cached
        }

        guard !settings.watchedProjectPath.isEmpty else { return nil }
        let projectDir = settings.watchedProjectPath

        let candidates = [
            "drift-reports/\(latestRun?.id ?? "")/screens/\(screenName).png",
            "drift-reports/\(latestRun?.id ?? "")/screens/\(screenName.lowercased()).png",
            "sim_\(screenName.lowercased().replacingOccurrences(of: "view", with: "")).png",
            "sim_\(screenName.lowercased()).png",
            "\(screenName).png",
            "\(screenName.lowercased()).png",
            "Screenshots/\(screenName).png",
        ]

        for candidate in candidates {
            let path = (projectDir as NSString).appendingPathComponent(candidate)
            if FileManager.default.fileExists(atPath: path),
               let img = NSImage(contentsOfFile: path) {
                screenshotCache[screenName] = img
                return img
            }
        }

        // `cache[key] = nil` would REMOVE the key (no negative caching) — use
        // updateValue so misses are cached too and we stop re-probing the disk
        // on every popover render.
        screenshotCache.updateValue(nil, forKey: screenName)
        return nil
    }

    /// Clear screenshot cache (call when project changes or reports reload).
    func clearScreenshotCache() {
        screenshotCache.removeAll()
    }

    /// Get all screenshot files from the project directory.
    func allScreenshotPaths() -> [String: String] {
        guard !settings.watchedProjectPath.isEmpty else { return [:] }
        let dir = settings.watchedProjectPath
        var result: [String: String] = [:]

        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [:] }
        for file in files where file.hasSuffix(".png") && file.hasPrefix("sim_") {
            // "sim_home.png" → key "home"
            let name = file
                .replacingOccurrences(of: "sim_", with: "")
                .replacingOccurrences(of: ".png", with: "")
            result[name] = (dir as NSString).appendingPathComponent(file)
        }

        return result
    }

    // MARK: - Reports

    func loadReports() {
        guard let dir = reportsDir else { return }

        let indexURL = dir.appendingPathComponent("index.json")
        if let data = try? Data(contentsOf: indexURL),
           let index = try? JSONDecoder().decode(RunIndex.self, from: data) {
            runHistory = index.runs
        } else {
            scanForRuns(in: dir)
        }

        if let latest = runHistory.sorted(by: { $0.timestamp > $1.timestamp }).first {
            loadRun(id: latest.id)
        }
    }

    private func scanForRuns(in dir: URL) {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            runHistory = []
            return
        }

        var found: [RunIndexEntry] = []
        for entry in entries where entry.lastPathComponent.hasPrefix("run-") {
            let dataURL = entry.appendingPathComponent("data.json")
            guard let data = try? Data(contentsOf: dataURL),
                  let run = try? JSONDecoder().decode(DriftRun.self, from: data) else { continue }
            found.append(RunIndexEntry(
                id: run.id,
                projectName: run.projectName,
                timestamp: run.timestamp,
                overallScore: run.summary.overallScore,
                totalScreens: run.summary.totalScreens,
                passingScreens: run.summary.passingScreens,
                status: run.summary.status.rawValue,
                iterations: run.summary.totalIterations
            ))
        }
        runHistory = found.sorted { $0.timestamp > $1.timestamp }
    }

    func loadRun(id: String) {
        guard let dir = reportsDir else { return }
        let paths = [
            dir.appendingPathComponent(id).appendingPathComponent("data.json"),
            dir.appendingPathComponent("run-\(id)").appendingPathComponent("data.json"),
        ]
        for path in paths {
            if let data = try? Data(contentsOf: path),
               let run = try? JSONDecoder().decode(DriftRun.self, from: data) {
                latestRun = run
                return
            }
        }
    }

    // MARK: - Sample Data (for testing UI without real reports)

    func loadSampleData() {
        latestRun = DriftRun(
            id: "run-001",
            projectName: settings.watchedProjectPath.isEmpty
                ? "SampleApp"
                : URL(fileURLWithPath: settings.watchedProjectPath).lastPathComponent,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            summary: RunSummary(
                overallScore: 0.87,
                totalScreens: 6,
                passingScreens: 4,
                reviewScreens: 2,
                criticalIssues: 0,
                majorIssues: 3,
                autoFixed: 5,
                totalIterations: 3,
                status: .acceptable
            ),
            screens: [
                DriftScreen(name: "HomeView", score: 0.95, filePath: "TLSCompanion/Views/HomeView.swift", discrepancies: []),
                DriftScreen(name: "LibraryView", score: 0.92, filePath: "TLSCompanion/Views/LibraryView.swift", discrepancies: []),
                DriftScreen(name: "SettingsView", score: 0.91, filePath: "TLSCompanion/Views/SettingsView.swift", discrepancies: []),
                DriftScreen(name: "OnboardingView", score: 0.78, filePath: "TLSCompanion/Views/OnboardingView.swift", discrepancies: [
                    Discrepancy(type: .color, severity: .major, element: "CTA Button", expected: "#377CC8", actual: "#3A7BC8", fixHint: ".foregroundColor(Color(hex: \"#377CC8\"))", status: .fixed, confidence: 0.85),
                    Discrepancy(type: .spacing, severity: .major, element: "Header padding", expected: "16pt", actual: "12pt", fixHint: ".padding(.top, 16)", status: .fixed, confidence: 0.9),
                    Discrepancy(type: .typography, severity: .minor, element: "Subtitle font", expected: "SF Pro Medium 14", actual: "SF Pro Regular 14", fixHint: ".font(.system(size: 14, weight: .medium))", status: .open, confidence: 0.72),
                ]),
                DriftScreen(name: "ShopView", score: 0.72, filePath: "TLSCompanion/Views/ShopView.swift", discrepancies: [
                    Discrepancy(type: .layout, severity: .major, element: "Card stack", expected: "Horizontal scroll", actual: "Vertical list", fixHint: nil, status: .open, confidence: 0.65),
                    Discrepancy(type: .spacing, severity: .minor, element: "Bottom CTA margin", expected: "24pt", actual: "20pt", fixHint: ".padding(.bottom, 24)", status: .fixed, confidence: 0.88),
                ]),
            ],
            iterations: [
                Iteration(number: 1, score: 0.71, delta: 0, fixed: 0, regressions: 0, timestamp: nil),
                Iteration(number: 2, score: 0.82, delta: 0.11, fixed: 3, regressions: 0, timestamp: nil),
                Iteration(number: 3, score: 0.87, delta: 0.05, fixed: 2, regressions: 0, timestamp: nil),
            ]
        )
    }

    // MARK: - Run Drift Check

    // MARK: - Fix Actions

    /// Copy a fix hint code snippet to clipboard.
    func copyFix(_ discrepancy: Discrepancy) {
        guard let hint = discrepancy.fixHint else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hint, forType: .string)
    }

    /// Open Claude Code with a prompt to fix a specific discrepancy.
    func fixWithClaude(screen: DriftScreen, discrepancy: Discrepancy) {
        let projectPath = settings.watchedProjectPath
        guard !projectPath.isEmpty else {
            lastError = "No project selected"
            return
        }

        var prompt = "In the file \(screen.filePath), fix the \(discrepancy.type.rawValue) issue on the \(discrepancy.element) element. "
        prompt += "Expected: \(discrepancy.expected). Actual: \(discrepancy.actual). "
        if let hint = discrepancy.fixHint {
            prompt += "Suggested fix: \(hint). "
        }
        prompt += "Only change the visual property, don't modify any business logic."

        openClaudeWithPrompt(prompt, in: projectPath)
    }

    /// Fix all open issues on a screen via Claude Code.
    func fixAllWithClaude(screen: DriftScreen) {
        let projectPath = settings.watchedProjectPath
        guard !projectPath.isEmpty else { return }

        let openIssues = screen.discrepancies.filter { $0.status == .open }
        guard !openIssues.isEmpty else { return }

        var prompt = "In \(screen.filePath), fix these design issues (visual properties only, no business logic changes):\n"
        for (i, disc) in openIssues.enumerated() {
            prompt += "\(i + 1). \(disc.type.rawValue) on \(disc.element): expected \(disc.expected), actual \(disc.actual)"
            if let hint = disc.fixHint {
                prompt += " — suggested: \(hint)"
            }
            prompt += "\n"
        }

        openClaudeWithPrompt(prompt, in: projectPath)
    }

    /// Single-quote a string for POSIX shells. Closes the quote, emits an
    /// escaped quote, reopens — safe for paths containing `'`, `$`, backticks.
    nonisolated static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escape a string for embedding inside an AppleScript double-quoted
    /// literal. Backslashes first, then quotes.
    nonisolated static func appleScriptQuote(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Write prompt to a temp file and open Claude Code via Terminal to avoid escaping issues.
    private func openClaudeWithPrompt(_ prompt: String, in projectPath: String) {
        // Write prompt to a temp file to avoid shell escaping issues.
        // Unique name — a fixed one let concurrent fix invocations clobber
        // each other.
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("drift_fix_prompt-\(UUID().uuidString.prefix(8)).txt")
        do {
            try prompt.write(to: tmpFile, atomically: true, encoding: .utf8)
        } catch {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            lastError = "Fix prompt copied to clipboard."
            return
        }

        let shellCmd = "cd \(Self.shellQuote(projectPath)) && claude \"$(cat \(Self.shellQuote(tmpFile.path)))\""

        let appleScript = """
        tell application "Terminal"
            activate
            do script "\(Self.appleScriptQuote(shellCmd))"
        end tell
        """

        var error: NSDictionary?
        if let scriptObj = NSAppleScript(source: appleScript) {
            scriptObj.executeAndReturnError(&error)
            if error != nil {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                lastError = "Couldn't open Terminal. Fix prompt copied to clipboard."
            }
        }
    }

    // MARK: - Run Drift Check

    /// Primary Run path: opens the full-screen Drift Session window and streams
    /// `claude -p /drift-check` output live. Self-heals prereqs — auto-initializes
    /// the design system if Theme.swift / drift.theme.json are missing, so the
    /// slash command never has to bail out with "please click that button first".
    func runDriftCheck() {
        guard !settings.watchedProjectPath.isEmpty else {
            lastError = "No project selected. Open Settings first."
            return
        }
        let projectURL = URL(fileURLWithPath: settings.watchedProjectPath)

        // Open the session window first so the user sees an immediate response to
        // their click. The design-system auto-init enumerates the project tree
        // (can take >100ms on large repos) — push it onto a detached task so the
        // menu bar popover doesn't stall. `/drift-check` also self-heals if the
        // theme files are missing, so this init is a fast-path, not a hard barrier.
        DriftSessionWindowManager.shared.start(
            slashCommand: "/drift-check",
            projectDirectory: projectURL
        )

        Task.detached { [weak self] in
            let needsInit = !DesignSystemInitializer.isInitialized(in: projectURL)
            guard needsInit else { return }
            do {
                _ = try DesignSystemInitializer.initialize(in: projectURL)
            } catch {
                await MainActor.run { [weak self] in
                    self?.lastError = "Auto-init warning: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Legacy escape hatch: opens Claude Code in Terminal for an interactive session.
    /// Kept for power users who want TUI + ^C; surfaced via a secondary menu item.
    func runDriftCheckInTerminal() {
        guard !isRunning else { return }
        guard !settings.watchedProjectPath.isEmpty else {
            lastError = "No project selected. Open Settings first."
            return
        }

        let projectPath = settings.watchedProjectPath

        // Write a .command script to a stable location and `open` it — Terminal executes .command
        // files natively without the AppleScript Automation permission dance.
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("drift-run-\(UUID().uuidString.prefix(6)).command")
        let script = """
        #!/bin/zsh
        # Path is shell-quoted at generation time — never expanded by zsh.
        PROJECT_DIR=\(Self.shellQuote(projectPath))
        cd "$PROJECT_DIR" || exit 1
        clear

        # Locate the claude CLI. Modern installs are native executables (or
        # scripts with their own shebang) — exec it directly; wrapping it in a
        # hand-picked node binary broke every non-JS install.
        CLAUDE_BIN=$(command -v claude 2>/dev/null)
        if [ -z "$CLAUDE_BIN" ]; then
          for cand in "$HOME/.local/bin/claude" "/opt/homebrew/bin/claude" "/usr/local/bin/claude" "$HOME/.claude/local/claude"; do
            if [ -x "$cand" ]; then CLAUDE_BIN="$cand"; break; fi
          done
        fi
        if [ -z "$CLAUDE_BIN" ]; then
          echo "⚠️  claude CLI not found. Install from https://claude.com/code"
          echo "Press any key to close…"
          read -k1; exit 1
        fi

        # Nice header shown in Terminal before Claude Code takes over.
        printf '\\033[1;38;5;105m'
        cat <<'BANNER'

        ╭──────────────────────────────────────────────────────────────╮
        │                                                              │
        │   ██████╗ ██████╗ ██╗███████╗████████╗                       │
        │   ██╔══██╗██╔══██╗██║██╔════╝╚══██╔══╝                       │
        │   ██║  ██║██████╔╝██║█████╗     ██║                          │
        │   ██║  ██║██╔══██╗██║██╔══╝     ██║                          │
        │   ██████╔╝██║  ██║██║██║        ██║                          │
        │   ╚═════╝ ╚═╝  ╚═╝╚═╝╚═╝        ╚═╝                          │
        │                                                              │
        │   Design QA supervisor session                               │
        │                                                              │
        ╰──────────────────────────────────────────────────────────────╯

        BANNER
        printf '\\033[0m'

        echo ""
        echo "  Model:       \(DriftClaude.displayName)"
        echo "  Auth:        Claude subscription (OAuth)"
        echo "  Permissions: dangerously-skip  (edits + shell without prompts)"
        echo "  Project:     $PROJECT_DIR"
        echo "  CLI:         $CLAUDE_BIN"
        echo ""
        echo "  Starting with /drift-check — runs the full audit + fix loop."
        echo "  Other useful commands once the session is live:"
        echo "    /drift-audit    scan only (no edits)"
        echo "    /drift-fix      fix violations using Theme tokens"
        echo "    /drift-report   open the latest HTML report"
        echo ""
        echo "  ──────────────────────────────────────────────────────────"
        echo ""

        # Force OAuth (Claude subscription) login — never API billing.
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL
        unset CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX

        exec "$CLAUDE_BIN" \\
          --model \(DriftClaude.model) \\
          --dangerously-skip-permissions \\
          "/drift-check"
        """
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            lastError = "Couldn't write run script: \(error.localizedDescription)"
            return
        }

        // `open` with Terminal.app as the handler. Doesn't require automation permission.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Terminal", scriptURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = Pipe()
        do {
            try proc.run()
            currentPhase = "Claude Code starting with /drift-check…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.currentPhase = nil
            }
        } catch {
            lastError = "Couldn't launch Terminal: \(error.localizedDescription)"
        }
    }
}
