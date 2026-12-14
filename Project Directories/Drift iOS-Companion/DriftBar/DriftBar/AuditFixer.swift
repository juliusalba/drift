import Foundation

/// Hands an audit report to Claude Code headless (`claude -p`) and applies fixes in-place.
/// The user sees streamed output and a final summary; files are edited on disk directly.
@MainActor
final class AuditFixer: ObservableObject {
    @Published var isRunning = false
    @Published var log: String = ""
    @Published var lastExitCode: Int32?
    @Published var filesChanged: [String] = []
    @Published var lastReportURL: URL?
    @Published var lastRunStats: RunStats?

    struct RunStats {
        let before: Int
        let after: Int
        let filesChanged: Int
        let elapsed: TimeInterval
        var fixed: Int { max(0, before - after) }
    }

    enum FixerError: Error, LocalizedError {
        case claudeNotFound
        case noViolations
        case themeMissing
        case dirtyGit(String)
        var errorDescription: String? {
            switch self {
            case .claudeNotFound:
                return "Claude CLI not found on PATH. Install from https://claude.com/code."
            case .noViolations:
                return "No violations to fix."
            case .themeMissing:
                return "Theme.swift not found in project. Click \"Initialize design system\" first — Claude can't reference tokens that don't exist."
            case .dirtyGit(let summary):
                return "Git working tree has uncommitted changes (\(summary)). Commit or stash first — the fixer writes over files and git is your undo."
            }
        }
    }

    /// Global flag so BuildWatcher can skip auto-audit while a fix is running
    /// (avoids after-capture rebuild re-firing the audit).
    @MainActor static var isActive: Bool = false

    private var process: Process?

    func cancel() {
        process?.terminate()
        process = nil
        isRunning = false
        append("\n⏹ cancelled by user")
    }

    func run(report: AuditEngine.Report, in projectDirectory: URL) async throws {
        // Reentrancy guard — the UI button disable was the only thing
        // preventing two concurrent claude processes editing the same files.
        guard !isRunning else { return }
        guard !report.violations.isEmpty else { throw FixerError.noViolations }

        // Mark running for the whole span including the BEFORE capture (an
        // xcodebuild that can take minutes) so cancel() has a live target and
        // BuildWatcher's isActive check holds.
        isRunning = true
        log = ""
        filesChanged = []
        lastExitCode = nil
        Self.isActive = true
        defer {
            isRunning = false
            Self.isActive = false
        }

        // Pre-flight checks shell out / walk the project tree — keep them off
        // the main actor.
        let preflight = await Task.detached {
            (claude: try? Self.findClaude(),
             initialized: DesignSystemInitializer.isInitialized(in: projectDirectory),
             dirty: Self.gitDirtySummary(in: projectDirectory),
             isGitRepo: Self.isGitRepo(in: projectDirectory))
        }.value
        guard let claude = preflight.claude else { throw FixerError.claudeNotFound }
        guard preflight.initialized else { throw FixerError.themeMissing }
        if let dirty = preflight.dirty { throw FixerError.dirtyGit(dirty) }
        if !preflight.isGitRepo {
            append("⚠️ not a git repo — fixes have NO undo. Consider git init first.\n")
        }

        let startedAt = Date()
        let beforeReport = report
        let prompt = Self.buildPrompt(report: report, projectDir: projectDirectory)

        // Optional: capture BEFORE screenshot if drift.capture.json is configured.
        let captureConfig = SimulatorCapture.loadConfig(in: projectDirectory)
        var beforeShot: URL?
        var afterShot: URL?
        if let cfg = captureConfig {
            append("📸 capturing BEFORE screenshot (\(cfg.deviceName))…\n")
            let shotsDir = projectDirectory
                .appendingPathComponent("drift-reports", isDirectory: true)
                .appendingPathComponent("_captures", isDirectory: true)
            let beforeURL = shotsDir.appendingPathComponent("before-\(UUID().uuidString.prefix(6)).png")
            do {
                let r = try await SimulatorCapture.captureScreenshot(
                    config: cfg,
                    projectDir: projectDirectory,
                    outputURL: beforeURL,
                    onLog: { [weak self] s in Task { @MainActor in self?.append(s) } }
                )
                beforeShot = r.imageURL
                append("  ✓ before.png (\(String(format: "%.1fs", r.elapsed)))\n")
            } catch {
                append("  ⚠️ before capture skipped: \(error.localizedDescription)\n")
            }
        }
        append("▶ running claude -p  (project: \(projectDirectory.lastPathComponent))\n")
        append("  violations: \(report.count)\n\n")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: claude)
        // The prompt goes via stdin, NOT argv — a large violation list blows
        // past ARG_MAX (~1MB) and posix_spawn fails with E2BIG.
        // Tool access is scoped to file editing — no unattended shell.
        task.arguments = [
            "-p",
            "--model", DriftClaude.model,
            "--allowedTools", "Read,Edit,Write,Glob,Grep",
            "--output-format", "text"
        ]
        let stdinPipe = Pipe()
        task.standardInput = stdinPipe
        task.currentDirectoryURL = projectDirectory
        var env = ClaudeCLI.environment(projectDirectory: projectDirectory)
        env["CLAUDE_CODE_ACTION"] = "drift-audit-fix"
        task.environment = env

        let stdout = Pipe(); let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError  = stderr
        process = task

        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.append(s) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.append(s) }
        }

        do {
            try task.run()
        } catch {
            append("\n✘ failed to launch claude: \(error.localizedDescription)")
            throw error
        }

        // Feed the prompt through stdin off the main actor (a >64KB write
        // blocks until the child consumes it).
        let promptData = Data(prompt.utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            stdinPipe.fileHandleForWriting.write(promptData)
            try? stdinPipe.fileHandleForWriting.close()
        }

        await withCheckedContinuation { cont in
            task.terminationHandler = { p in
                // Drain anything still buffered (the DRIFT_FIX_SUMMARY line
                // frequently lands here) before removing the handlers.
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                let outRest = stdout.fileHandleForReading.readDataToEndOfFile()
                let errRest = stderr.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async {
                    if !outRest.isEmpty { self.append(String(decoding: outRest, as: UTF8.self)) }
                    if !errRest.isEmpty { self.append(String(decoding: errRest, as: UTF8.self)) }
                    self.lastExitCode = p.terminationStatus
                    self.process = nil
                    self.append("\n\(p.terminationStatus == 0 ? "✓" : "✘") exit \(p.terminationStatus)\n")
                    cont.resume()
                }
            }
        }

        // Post-run: rescan + git diff off the main actor (full project walk +
        // potentially large diff), then build the HTML report.
        let postRun = await Task.detached {
            (changed: Self.gitChangedFiles(in: projectDirectory),
             after: AuditEngine().scan(directory: projectDirectory),
             diff: Self.gitDiff(in: projectDirectory))
        }.value
        self.filesChanged = postRun.changed
        if !postRun.changed.isEmpty {
            append("changed: \(postRun.changed.count) file(s)\n")
            postRun.changed.prefix(20).forEach { append("  • \($0)\n") }
        }
        let afterReport = postRun.after
        let gitDiff = postRun.diff

        // Optional: capture AFTER screenshot (rebuilds the app so the fixes are visible).
        if let cfg = captureConfig {
            append("📸 capturing AFTER screenshot (rebuilding)…\n")
            let shotsDir = projectDirectory
                .appendingPathComponent("drift-reports", isDirectory: true)
                .appendingPathComponent("_captures", isDirectory: true)
            let afterURL = shotsDir.appendingPathComponent("after-\(UUID().uuidString.prefix(6)).png")
            do {
                let r = try await SimulatorCapture.captureScreenshot(
                    config: cfg,
                    projectDir: projectDirectory,
                    outputURL: afterURL,
                    onLog: { [weak self] s in Task { @MainActor in self?.append(s) } }
                )
                afterShot = r.imageURL
                append("  ✓ after.png (\(String(format: "%.1fs", r.elapsed)))\n")
            } catch {
                append("  ⚠️ after capture skipped: \(error.localizedDescription)\n")
            }
        }

        let finishedAt = Date()
        do {
            let url = try AuditReportBuilder.build(AuditReportBuilder.Input(
                before: beforeReport,
                after: afterReport,
                changedFiles: self.filesChanged,
                gitDiff: gitDiff,
                projectDirectory: projectDirectory,
                fixerLog: self.log,
                startedAt: startedAt,
                finishedAt: finishedAt,
                beforeShot: beforeShot,
                afterShot: afterShot
            ))
            self.lastReportURL = url
            self.lastRunStats = RunStats(
                before: beforeReport.count,
                after: afterReport.count,
                filesChanged: self.filesChanged.count,
                elapsed: finishedAt.timeIntervalSince(startedAt)
            )
            self.append("📄 report: \(url.path)\n")
        } catch {
            self.append("⚠️ report build failed: \(error.localizedDescription)\n")
        }
    }

    private func append(_ s: String) { log += s }

    // MARK: - Prompt assembly

    private static func buildPrompt(report: AuditEngine.Report, projectDir: URL) -> String {
        var lines: [String] = []
        lines.append("# Drift design-audit fix request")
        lines.append("")
        lines.append("You are enforcing the project's design system. The canonical tokens live in `drift.theme.json` at the project root and are codified as Swift in `Theme.swift`. Every flagged location below must be replaced with the suggested Theme token (or equivalent) without changing visual intent.")
        lines.append("")
        lines.append("## Rules")
        lines.append("- Edit files in-place using the Edit tool. Do NOT ask for confirmation.")
        lines.append("- Do not touch Theme.swift itself.")
        lines.append("- Preserve existing indentation and surrounding code exactly.")
        lines.append("- If a suggestion is ambiguous (e.g., .opacity(0.37) has no clean tier), pick the nearest Theme token and add a one-line `// note:` only if behavior could shift.")
        lines.append("- After editing, do NOT run builds or tests — Drift will rescan automatically.")
        lines.append("- Skip any violation that would require restructuring (e.g., splitting an expression) — log it and move on.")
        lines.append("")
        lines.append("## Violations (\(report.count) total, across \(report.byFile.count) files)")
        lines.append("")
        for (file, items) in report.byFile.sorted(by: { $0.key < $1.key }) {
            lines.append("### \(file) — \(items.count)")
            lines.append("")
            for v in items {
                lines.append("- `\(v.file.path):\(v.line):\(v.column)` **\(v.kind.label)** — `\(v.snippet.trimmingCharacters(in: .whitespaces))` → \(v.suggestion)")
            }
            lines.append("")
        }
        lines.append("## When done")
        lines.append("Print a single summary line: `DRIFT_FIX_SUMMARY files=N edits=M skipped=K`")
        return lines.joined(separator: "\n")
    }

    // MARK: - Utilities

    nonisolated private static func findClaude() throws -> String {
        guard let path = ClaudeCLI.find() else { throw FixerError.claudeNotFound }
        return path
    }

    /// True when the directory is inside a git work tree.
    nonisolated private static func isGitRepo(in dir: URL) -> Bool {
        let git = Process()
        git.launchPath = "/usr/bin/env"
        git.arguments = ["git", "-C", dir.path, "rev-parse", "--is-inside-work-tree"]
        let pipe = Pipe()
        git.standardOutput = pipe
        git.standardError = Pipe()
        do { try git.run() } catch { return false }
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        return git.terminationStatus == 0
    }

    /// Returns a short summary string if the working tree is dirty, else nil.
    /// Silently returns nil if the project isn't a git repo (can't enforce).
    nonisolated private static func gitDirtySummary(in dir: URL) -> String? {
        let git = Process()
        git.launchPath = "/usr/bin/env"
        git.arguments = ["git", "-C", dir.path, "status", "--porcelain"]
        let outPipe = Pipe(); let errPipe = Pipe()
        git.standardOutput = outPipe
        git.standardError = errPipe
        do { try git.run() } catch { return nil }
        // Read before waitUntilExit — hundreds of dirty files exceed the
        // 64KB pipe buffer and deadlock.
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { return nil }   // not a git repo
        let lines = out.split(separator: "\n").filter { !$0.isEmpty }
        if lines.isEmpty { return nil }
        return "\(lines.count) modified file\(lines.count == 1 ? "" : "s")"
    }

    nonisolated private static func gitDiff(in dir: URL) -> String {
        let git = Process()
        git.launchPath = "/usr/bin/env"
        git.arguments = ["git", "-C", dir.path, "diff", "HEAD", "--no-color", "--unified=3"]
        let pipe = Pipe()
        git.standardOutput = pipe
        git.standardError = Pipe()
        do { try git.run() } catch { return "" }
        // Read before waitUntilExit — full diffs routinely exceed 64KB.
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        git.waitUntilExit()
        return out
    }

    nonisolated private static func gitChangedFiles(in dir: URL) -> [String] {
        let git = Process()
        git.launchPath = "/usr/bin/env"
        git.arguments = ["git", "-C", dir.path, "status", "--porcelain"]
        let pipe = Pipe()
        git.standardOutput = pipe
        do { try git.run() } catch { return [] }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        git.waitUntilExit()
        return out.split(separator: "\n").compactMap { line -> String? in
            // Porcelain is `XY<space>path` — don't trim before slicing or the
            // first character of the filename gets eaten on " M path" lines.
            guard line.count > 3 else { return nil }
            var path = String(line.dropFirst(3))
            if let range = path.range(of: " -> ") {
                path = String(path[range.upperBound...])
            }
            return path.isEmpty ? nil : path
        }
    }
}
