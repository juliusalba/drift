import Foundation
import AppKit
import UserNotifications

// The Drift assistant inside DriftBar (issues #12-#15): live jobs from `job`, the ranked
// list from drift.plugin/assistant/prioritize.py, and the cleanup plan. All work is done
// by the Python scripts so agents can run the same thing (`today.py`); this file reads
// their JSON and starts them.

// MARK: - Models

struct AgentJob: Identifiable, Equatable {
    enum Status: String { case running, ok, fail, stopped, stale }
    let id: String
    var status: Status
    var title: String
    var detail: String
    var started: Date
    var updated: Date

    /// "3/6 Speed tests" -> 0.5, for a filled bar instead of a moving one.
    var stepFraction: Double? {
        guard let m = detail.firstMatch(of: #/^(\d+)\s*/\s*(\d+)\b/#),
              let n = Double(m.1), let total = Double(m.2), total > 0 else { return nil }
        return min(max(n / total, 0), 1)
    }
}

struct RankedAction: Codable, Equatable {
    var type: String
    var label: String?
    var prompt: String?
    var command: String?
    var url: String?
    var cwd: String?
}

struct RankedItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var repo: String?
    var why: String
    var rule: Int?
    var kind: String
    var urgency: String
    var effort_min: Int
    var action: RankedAction
    var sources: [String]?
}

struct StartedRun: Codable, Equatable {
    var job: String
    var at: Int
}

struct Ranking: Codable, Equatable {
    var ranked_at: Int?
    var summary: String?
    var items: [RankedItem]?
    var started: [String: StartedRun]?
    var error: String?
    var error_at: Int?
}

struct CleanupStep: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var count: Int
    var safe: Bool
    var detail: String
}

struct CleanupPlan: Codable, Equatable {
    var planned_at: Int
    var steps: [CleanupStep]
}

// MARK: - Store

@MainActor
final class AssistantStore: ObservableObject {
    static let shared = AssistantStore()
    @Published private(set) var jobs: [AgentJob] = []
    @Published private(set) var ranking: Ranking?
    @Published private(set) var cleanup: CleanupPlan?
    @Published private(set) var dismissed: [String] = []
    @Published var lastMessage: String?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var jobsDir: URL { home.appendingPathComponent(".local/state/agent-jobs") }
    private var stateDir: URL { home.appendingPathComponent(".cache/drift/assistant") }
    private var seen: [String: AgentJob] = [:]
    private var firstRead = true
    private var timer: Timer?
    private var autoTimer: Timer?
    private var fileStamps: [String: Date] = [:]
    private var started = false

    /// Finished jobs stay in the list this long.
    static let finishedLinger: TimeInterval = 12 * 3600

    var running: [AgentJob] { jobs.filter { $0.status == .running } }
    var failed: [AgentJob] {
        jobs.filter { ($0.status == .fail || $0.status == .stopped) && Date().timeIntervalSince($0.updated) < Self.finishedLinger }
    }
    var recentDone: [AgentJob] {
        jobs.filter { $0.status == .ok && Date().timeIntervalSince($0.updated) < 3600 }
    }
    var isRanking: Bool { jobs.contains { $0.id == "drift-today" && $0.status == .running } }
    var isPlanningCleanup: Bool { jobs.contains { $0.id == "drift-cleanup" && $0.status == .running } }

    var visibleItems: [RankedItem] {
        (ranking?.items ?? []).filter { !dismissed.contains($0.title) }
    }

    func start() {
        guard !started else { return }
        started = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        readJobs()
        readFiles(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.readJobs()
                self?.readFiles(force: false)
            }
        }
        // Snapshot every 30 minutes (no tokens); ranking only runs when the state changed
        // and the last one is older than auto_rank_minutes (config, default 2 h).
        refresh(auto: true)
        autoTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(auto: true) }
        }
    }

    // MARK: Actions

    func refresh(force: Bool = false, auto: Bool = false) {
        guard !isRanking else { return }
        var args = ["refresh"]
        if force { args.append("--force") }
        if auto { args.append("--auto") }
        runScript("today.py", args)
    }

    func planCleanup() {
        guard !isPlanningCleanup else { return }
        runScript("today.py", ["cleanup-plan"])
    }

    func applyCleanup(_ step: CleanupStep) {
        guard ["jobs", "worktrees", "logs"].contains(step.id) else { return }
        let jobID = "drift-clean-\(step.id)"
        // Report through `job` so it shows like every other task.
        runShell("""
        "$HOME/.agents/bin/job" start \(jobID) "Drift cleanup: \(step.id)" "Running" --pid $$
        out=$(/usr/bin/python3 "\(assistantDir.path)/cleanup.py" apply \(step.id) 2>&1); rc=$?
        last=$(print -r -- "$out" | tail -1)
        if [[ $rc == 0 ]]; then "$HOME/.agents/bin/job" done \(jobID) ok "$last"; else "$HOME/.agents/bin/job" done \(jobID) fail "$last"; fi
        /usr/bin/python3 "\(assistantDir.path)/cleanup.py" plan --no-gh >/dev/null 2>&1
        """)
    }

    func perform(_ item: RankedItem) {
        switch item.action.type {
        case "session":
            runScript("run.py", ["--item", item.id])
            lastMessage = "Started \"\(item.title)\". It shows under Running."
        case "open":
            if let s = item.action.url, let url = URL(string: s) { NSWorkspace.shared.open(url) }
        case "command":
            guard let cmd = item.action.command else { return }
            openInTerminal(cmd)
        default:
            break
        }
    }

    func dismiss(_ item: RankedItem) {
        dismissed.append(item.title)
        let url = stateDir.appendingPathComponent("dismissed.json")
        if let data = try? JSONSerialization.data(withJSONObject: Array(dismissed.suffix(80)), options: .prettyPrinted) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func forget(_ job: AgentJob) {
        if job.status != .ok && job.status != .fail { recordHistory(job, source: "forget") }
        try? FileManager.default.removeItem(at: jobsDir.appendingPathComponent(job.id))
        readJobs()
    }

    func openLog(for job: AgentJob) {
        let runDir = stateDir.appendingPathComponent("runs/\(job.id)")
        let result = runDir.appendingPathComponent("result.md")
        if FileManager.default.fileExists(atPath: result.path) {
            NSWorkspace.shared.open(result)
        } else if FileManager.default.fileExists(atPath: runDir.path) {
            NSWorkspace.shared.open(runDir)
        }
    }

    func startedRun(for item: RankedItem) -> AgentJob? {
        guard let s = ranking?.started?[item.id] else { return nil }
        return jobs.first { $0.id == s.job }
    }

    func hasLog(_ job: AgentJob) -> Bool {
        FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("runs/\(job.id)").path)
    }

    // MARK: Plumbing

    var assistantDir: URL {
        let candidates = [
            home.appendingPathComponent("Project Directories/Drift iOS-Companion/drift.plugin/assistant"),
            home.appendingPathComponent(".claude/plugins/marketplaces/drift-local/drift.plugin/assistant"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("today.py").path) }
            ?? candidates[0]
    }

    private func runScript(_ script: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [assistantDir.appendingPathComponent(script).path] + args
        p.currentDirectoryURL = assistantDir
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { lastMessage = "Could not start \(script): \(error.localizedDescription)" }
    }

    private func runShell(_ script: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private func openInTerminal(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        lastMessage = err == nil ? "Opened in Terminal." : "Copied the command. Paste it in Terminal."
    }

    private func readFiles(force: Bool) {
        func changed(_ name: String) -> URL? {
            let url = stateDir.appendingPathComponent(name)
            let m = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            if !force, m == fileStamps[name] { return nil }
            fileStamps[name] = m
            return m == nil ? nil : url
        }
        let dec = JSONDecoder()
        if let u = changed("priorities.json"), let d = try? Data(contentsOf: u) {
            ranking = try? dec.decode(Ranking.self, from: d)
        }
        if let u = changed("cleanup.json"), let d = try? Data(contentsOf: u) {
            cleanup = try? dec.decode(CleanupPlan.self, from: d)
        }
        if let u = changed("dismissed.json"), let d = try? Data(contentsOf: u),
           let list = try? JSONSerialization.jsonObject(with: d) as? [String] {
            dismissed = list
        }
    }

    private func readJobs() {
        let files = (try? FileManager.default.contentsOfDirectory(at: jobsDir, includingPropertiesForKeys: nil)) ?? []
        var now: [AgentJob] = []
        let t = Date()
        for url in files where !url.lastPathComponent.hasPrefix(".") {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var f: [String: String] = [:]
            for line in text.split(separator: "\n") {
                guard let eq = line.firstIndex(of: "=") else { continue }
                f[String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
            var status = AgentJob.Status(rawValue: f["status"] ?? "") ?? .running
            let updated = Date(timeIntervalSince1970: Double(f["updated"] ?? "") ?? 0)
            let pid = Int32(f["pid"] ?? "") ?? 0
            if status == .running {
                if pid > 0, kill(pid, 0) != 0, errno == ESRCH {
                    status = .stopped  // its process ended without `job done`
                } else if pid == 0, t.timeIntervalSince(updated) > 6 * 3600 {
                    status = .stale    // no pid, silent for 6 h: abandoned
                }
            }
            now.append(AgentJob(
                id: url.lastPathComponent, status: status,
                title: f["title"] ?? url.lastPathComponent, detail: f["detail"] ?? "",
                started: Date(timeIntervalSince1970: Double(f["started"] ?? "") ?? 0),
                updated: updated))
        }
        now.sort { a, b in
            if (a.status == .running) != (b.status == .running) { return a.status == .running }
            return a.updated > b.updated
        }
        if !firstRead { notifyChanges(now) }
        firstRead = false
        seen = Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0) })
        if now != jobs { jobs = now }
    }

    // Same notifications Agent Jobs posted: one per job, each update replaces the last.
    private func notifyChanges(_ now: [AgentJob]) {
        for job in now {
            let old = seen[job.id]
            switch (old?.status, job.status) {
            case (nil, .running), (.ok?, .running), (.fail?, .running), (.stopped?, .running):
                post(job, "▶ \(job.title)", job.detail, sound: false)
            case (.running?, .running) where old?.detail != job.detail:
                post(job, "⏳ \(job.title)", job.detail, sound: false)
            case (let o, .ok) where o != .ok:
                post(job, "✓ \(job.title)", job.detail, sound: true)
            case (let o, .fail) where o != .fail:
                post(job, "✗ \(job.title)", job.detail, sound: true)
            case (.running?, .stopped):
                recordHistory(job, source: "driftbar")
                post(job, "■ \(job.title) stopped", "Its process ended without reporting a result.", sound: true)
            default:
                break
            }
        }
    }

    /// Jobs that end without `job done` still belong in the history (#18).
    private func recordHistory(_ job: AgentJob, source: String) {
        let url = home.appendingPathComponent(".local/state/agent-jobs-history.jsonl")
        let started = Int(job.started.timeIntervalSince1970)
        let ended = Int(Date().timeIntervalSince1970)
        let row: [String: Any] = [
            "id": job.id, "status": job.status == .stale ? "stale" : "stopped", "title": job.title,
            "detail": job.detail, "started": started, "ended": ended,
            "seconds": started > 0 ? ended - started : NSNull(), "cwd": "",
            "host": ProcessInfo.processInfo.hostName, "source": source,
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: row) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func post(_ job: AgentJob, _ title: String, _ body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        content.threadIdentifier = "agent-jobs"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "job-\(job.id)", content: content, trigger: nil))
    }
}
