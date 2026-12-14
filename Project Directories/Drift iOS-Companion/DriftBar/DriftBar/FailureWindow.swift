import SwiftUI
import AppKit

// Why a job failed (issue #23): the reason read from its log by `job-failure` (no model),
// the failing tests and error lines, the end of the log, and three actions: open the log,
// rerun only what failed (no tokens), and a Claude fix session with a focused brief (#22).

private typealias C = Theme.Colors
private typealias S = Theme.Spacing

struct FailureSummary: Codable {
    var reason: String?
    var kind: String?
    var errors: [FailureError]?
    var failing_tests: [String]?
    var excerpt: String?
    var rerun: String?
    var artifacts: [String]?
}

struct FailureError: Codable, Hashable {
    var file: String
    var line: Int
    var message: String
}

struct JobRecord {
    var id: String
    var title: String
    var status: String
    var detail: String
    var started: Int
    var ended: Int
    var cwd: String
    var log: String?
    var cmd: String?
    var failure: FailureSummary?

    /// The newest history line for this job id, with its failure summary if one was kept.
    static func load(id: String) -> JobRecord? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/agent-jobs-history.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var found: [String: Any]?
        for line in text.split(separator: "\n") {
            guard line.contains("\"\(id)\""),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["id"] as? String == id else { continue }
            found = obj
        }
        guard let o = found else { return nil }
        var rec = JobRecord(
            id: id, title: o["title"] as? String ?? id, status: o["status"] as? String ?? "",
            detail: o["detail"] as? String ?? "", started: o["started"] as? Int ?? 0,
            ended: o["ended"] as? Int ?? 0, cwd: o["cwd"] as? String ?? "",
            log: (o["log"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            cmd: (o["cmd"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        if let f = o["failure"] as? String, !f.isEmpty, let d = try? Data(contentsOf: URL(fileURLWithPath: f)) {
            rec.failure = try? JSONDecoder().decode(FailureSummary.self, from: d)
        }
        return rec
    }
}

@MainActor
final class FailureWindowManager {
    static let shared = FailureWindowManager()
    private var windows: [String: NSWindow] = [:]

    func show(jobID: String, fallbackTitle: String, fallbackDetail: String) {
        if let w = windows[jobID] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let rec = JobRecord.load(id: jobID)
            ?? JobRecord(id: jobID, title: fallbackTitle, status: "fail", detail: fallbackDetail,
                         started: 0, ended: 0, cwd: "", log: nil, cmd: nil, failure: nil)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 640),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Why it failed: \(rec.title)"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: FailureView(rec: rec))
        w.center()
        windows[jobID] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct FailureView: View {
    let rec: JobRecord
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S.s4) {
                header
                reasonCard
                if let tests = rec.failure?.failing_tests, !tests.isEmpty {
                    listCard("Failing tests", tests.prefix(20).map { $0 })
                }
                if let errs = rec.failure?.errors, !errs.isEmpty {
                    errorsCard(errs)
                }
                if let ex = rec.failure?.excerpt, !ex.isEmpty {
                    excerptCard(ex)
                }
                actions
                if let m = message {
                    Text(m).font(.system(size: 12)).foregroundStyle(C.textDim)
                }
            }
            .padding(S.s5)
        }
        .background(C.bg)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: S.s1) {
            Text(rec.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(C.text)
            Text(meta)
                .font(.system(size: 12))
                .foregroundStyle(C.textDim)
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let k = rec.failure?.kind { parts.append(kindLabel(k)) }
        if !rec.cwd.isEmpty { parts.append((rec.cwd as NSString).lastPathComponent) }
        if rec.ended > 0 { parts.append(relative(Date(timeIntervalSince1970: TimeInterval(rec.ended)))) }
        if rec.started > 0, rec.ended > rec.started {
            parts.append("ran " + ActivityView.minutes(Double(rec.ended - rec.started) / 60))
        }
        return parts.joined(separator: " · ")
    }

    private func kindLabel(_ k: String) -> String {
        switch k {
        case "build": return "Build error"
        case "test": return "Test failure"
        case "typecheck": return "Type error"
        case "lint": return "Lint error"
        case "crash": return "Crash"
        case "timeout": return "Timed out"
        case "install": return "Install error"
        default: return "Failure"
        }
    }

    private var reasonCard: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            Text(rec.failure?.reason ?? rec.detail)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(C.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if rec.failure == nil {
                Text(rec.log == nil
                     ? "No log was kept for this job. It ran before 13 Dec 2026 or without `job run`, so only its last status line is known."
                     : "The log was kept, but no failure summary was written for it.")
                    .font(.system(size: 12))
                    .foregroundStyle(C.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(S.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card(tint: C.fail))
    }

    private func listCard(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: S.s2) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(C.text)
            ForEach(items, id: \.self) { t in
                Text(t).font(.system(size: 12, design: .monospaced)).foregroundStyle(C.text).textSelection(.enabled)
            }
        }
        .padding(S.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card(tint: nil))
    }

    private func errorsCard(_ errs: [FailureError]) -> some View {
        VStack(alignment: .leading, spacing: S.s2) {
            Text("Errors").font(.system(size: 13, weight: .semibold)).foregroundStyle(C.text)
            ForEach(errs, id: \.self) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Button("\((e.file as NSString).lastPathComponent):\(e.line)") { openFile(e.file) }
                        .buttonStyle(.link)
                        .font(.system(size: 12, design: .monospaced))
                        .help(e.file)
                    Text(e.message).font(.system(size: 12)).foregroundStyle(C.textDim).textSelection(.enabled)
                }
            }
        }
        .padding(S.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card(tint: nil))
    }

    private func excerptCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: S.s2) {
            Text("From the log").font(.system(size: 13, weight: .semibold)).foregroundStyle(C.text)
            ScrollView(.horizontal) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(C.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .frame(maxHeight: 260)
        }
        .padding(S.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card(tint: nil))
    }

    private var actions: some View {
        HStack(spacing: S.s2) {
            if let log = rec.log {
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: log)) }
            }
            if let r = rec.failure?.rerun, !rec.cwd.isEmpty {
                Button("Rerun what failed") { start(["--rerun-job", rec.id], "Rerunning only what failed. It shows under Running.") }
                    .help(r)
            }
            Spacer()
            Button("Fix with Claude") { start(["--fix-job", rec.id], "Started a fix session with the failure brief. It shows under Running.") }
                .buttonStyle(.borderedProminent)
                .disabled(rec.cwd.isEmpty)
                .help(rec.cwd.isEmpty
                      ? "This job's folder wasn't recorded, so Drift doesn't know where to work."
                      : "Starts a Claude session that reads only the failing files and proves the fix with the narrowed rerun.")
        }
        .controlSize(.regular)
    }

    private func start(_ args: [String], _ note: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [AssistantStore.shared.assistantDir.appendingPathComponent("run.py").path] + args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); message = note } catch { message = "Couldn't start it: \(error.localizedDescription)" }
    }

    private func openFile(_ path: String) {
        let full = path.hasPrefix("/") ? path : (rec.cwd as NSString).appendingPathComponent(path)
        NSWorkspace.shared.open(URL(fileURLWithPath: full))
    }

    private func card(tint: Color?) -> some View {
        RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            .fill(tint.map { $0.opacity(0.08) } ?? C.bgElevated)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .stroke(tint.map { $0.opacity(0.35) } ?? C.border, lineWidth: 0.5))
    }
}
