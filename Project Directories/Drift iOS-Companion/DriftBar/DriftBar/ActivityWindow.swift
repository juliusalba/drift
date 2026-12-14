import SwiftUI
import AppKit
import Charts

// Drift's activity dashboard (issue #19): job analytics from the job history and what
// Drift itself did. Numbers come from drift.plugin/assistant/stats.py (stats-<days>d.json).
// Layout borrows n8n Insights (one KPI strip that picks the chart, then a breakdown) and
// Fingerprint's "compared to the previous period" line, in DriftBar's own tokens.

private typealias C = Theme.Colors
private typealias S = Theme.Spacing

// MARK: - Model

struct StatsTotals: Codable, Equatable {
    var finished: Int
    var passed: Int
    var failed: Int
    var stopped: Int
    var pass_rate: Double?
    var median_minutes: Double?
    var agent_hours: Double
}

struct StatsDay: Codable, Equatable, Identifiable {
    var date: String
    var passed: Int
    var failed: Int
    var stopped: Int
    var agent_hours: Double
    var id: String { date }
    var day: Date { ISO8601DateFormatter.dayOnly.date(from: date) ?? Date() }
}

struct StatsProject: Codable, Equatable, Identifiable {
    var project: String
    var finished: Int
    var passed: Int
    var failed: Int
    var stopped: Int
    var pass_rate: Double?
    var median_minutes: Double?
    var agent_hours: Double
    var id: String { project }
}

struct StatsJob: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var status: String
    var detail: String?
    var reason: String?
    var kind: String?
    var ended: Int?
    var seconds: Int?
    var project: String?
}

struct StatsDrift: Codable, Equatable {
    var rankings: Int
    var ranking_tokens: Int
    var sessions: Int
    var sessions_ok: Int
    var session_tokens: Int
    var session_hours: Double
    var cleaned_jobs: Int
    var cleaned_worktrees: Int
    var stopped_servers: Int
}

struct StatsActivity: Codable, Equatable, Identifiable {
    var at: Int
    var kind: String
    var summary: String?
    var ok: Bool?
    var title: String?
    var tokens: Int?
    var seconds: Double?
    var count: Int?
    var id: String { "\(at)-\(kind)-\(title ?? summary ?? "")" }
}

struct StatsKind: Codable, Equatable, Identifiable {
    var kind: String
    var count: Int
    var id: String { kind }
}

struct StatsRepeatTest: Codable, Equatable, Identifiable {
    var test: String
    var count: Int
    var id: String { test }
}

struct StatsWhy: Codable, Equatable {
    var kinds: [StatsKind]
    var repeat_failing_tests: [StatsRepeatTest]
    var failures_with_logs: Int
}

struct Stats: Codable, Equatable {
    var why: StatsWhy?
    var generated_at: Int
    var days: Int
    var totals: StatsTotals
    var previous: StatsTotals
    var series: [StatsDay]
    var projects: [StatsProject]
    var slowest: [StatsJob]
    var failures: [StatsJob]
    var drift: StatsDrift
    var activity: [StatsActivity]
    var history_since: Int
}

extension ISO8601DateFormatter {
    static let dayOnly: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        f.timeZone = .current
        return f
    }()
}

// MARK: - Store

@MainActor
final class ActivityStore: ObservableObject {
    static let shared = ActivityStore()
    @Published var days = 7 { didSet { load(run: true) } }
    @Published private(set) var stats: Stats?
    @Published private(set) var loading = false

    private var statsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/drift/assistant/stats-\(days)d.json")
    }

    /// Show the cached file at once, then rebuild it (stats.py takes well under a second).
    func load(run: Bool) {
        read()
        guard run, !loading else { return }
        loading = true
        let script = AssistantStore.shared.assistantDir.appendingPathComponent("stats.py").path
        let days = self.days
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [script, "--days", "\(days)"]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            await MainActor.run {
                self.loading = false
                self.read()
            }
        }
    }

    private func read() {
        guard let d = try? Data(contentsOf: statsURL),
              let s = try? JSONDecoder().decode(Stats.self, from: d) else { return }
        if s != stats { stats = s }
    }
}

// MARK: - Window

@MainActor
final class ActivityWindowManager: NSObject, NSWindowDelegate {
    static let shared = ActivityWindowManager()
    private var window: NSWindow?

    func show() {
        ActivityStore.shared.load(run: true)
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 760),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Drift Activity"
        w.minSize = NSSize(width: 760, height: 560)
        w.contentView = NSHostingView(rootView: ActivityView(store: ActivityStore.shared))
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.setFrameAutosaveName("DriftActivity")
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {}
}

// MARK: - View

struct ActivityView: View {
    @ObservedObject var store: ActivityStore
    @State private var metric: Metric = .jobs

    enum Metric: String, CaseIterable { case jobs, passRate, median, hours, drift }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S.s5) {
                header
                if let s = store.stats {
                    kpiStrip(s)
                    chartCard(s)
                    HStack(alignment: .top, spacing: S.s4) {
                        projectsCard(s).frame(maxWidth: .infinity)
                        driftCard(s).frame(maxWidth: .infinity)
                    }
                    HStack(alignment: .top, spacing: S.s4) {
                        jobsCard("Latest failures", s.failures, showDuration: false).frame(maxWidth: .infinity)
                        whyCard(s).frame(maxWidth: .infinity)
                    }
                    jobsCard("Slowest jobs", s.slowest, showDuration: true)
                    Text("Job history since \(Self.date(s.history_since)). Times run from a job's start to its result; jobs that never reported a result count as stopped and add no time. Drift's own Claude calls run on your subscription. The token counts show what they used from the plan.")
                        .font(.system(size: 11))
                        .foregroundStyle(C.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(store.loading ? "Reading the job history" : "No job history yet.")
                        .font(.system(size: 13))
                        .foregroundStyle(C.textDim)
                        .padding(.top, S.s8)
                }
            }
            .padding(S.s6)
        }
        .background(C.bg)
        .animation(Theme.Motion.standard, value: store.stats)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: S.s3) {
            Image(nsImage: DriftGlyph.image(.idle, pointSize: 22))
                .renderingMode(.template)
                .foregroundStyle(C.accent)
            Text("Activity")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(C.text)
            if store.loading { ProgressView().controlSize(.small) }
            Spacer()
            Picker("", selection: $store.days) {
                Text("24 hours").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
        }
    }

    // MARK: KPI strip

    private func kpiStrip(_ s: Stats) -> some View {
        let t = s.totals, p = s.previous
        return HStack(spacing: 0) {
            kpi(.jobs, "Jobs finished", "\(t.finished)",
                delta(Double(t.finished), Double(p.finished)) ?? "\(t.failed) failed, \(t.stopped) stopped", s)
            divider
            kpi(.passRate, "Passed", t.pass_rate.map { "\(Int(($0 * 100).rounded()))%" } ?? "–",
                deltaPoints(t.pass_rate, p.pass_rate) ?? "\(t.passed) of \(t.passed + t.failed) with a result", s)
            divider
            kpi(.median, "Median job time", t.median_minutes.map(Self.minutes) ?? "–",
                delta(t.median_minutes, p.median_minutes) ?? "Half the jobs finish faster", s)
            divider
            kpi(.hours, "Agent hours", String(format: "%.1f", t.agent_hours),
                delta(t.agent_hours, p.agent_hours) ?? "Start to result, added up", s)
            divider
            kpi(.drift, "Drift sessions", "\(s.drift.sessions)",
                s.drift.sessions == 0 ? "None started yet" : "\(s.drift.sessions_ok) finished well", s)
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
    }

    private var divider: some View {
        Rectangle().fill(C.border).frame(width: 0.5).padding(.vertical, S.s3)
    }

    private func kpi(_ m: Metric, _ label: String, _ value: String, _ sub: String, _ s: Stats) -> some View {
        let selected = metric == m
        return Button {
            withAnimation(Theme.Motion.standard) { metric = m }
        } label: {
            VStack(alignment: .leading, spacing: S.s1) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(C.textDim)
                Text(value)
                    .font(.system(size: 24, weight: .semibold).monospacedDigit())
                    .foregroundStyle(C.text)
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(S.s4)
            .overlay(alignment: .bottom) {
                Rectangle().fill(selected ? C.accent : .clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// nil when there is no earlier period to compare with (the caller shows a breakdown).
    private func delta(_ now: Double?, _ before: Double?) -> String? {
        guard let now, let before, before > 0 else { return nil }
        let pct = Int(((now - before) / before * 100).rounded())
        if pct == 0 { return "Same as the period before" }
        return "\(pct > 0 ? "+" : "")\(pct)% on the period before"
    }

    private func deltaPoints(_ now: Double?, _ before: Double?) -> String? {
        guard let now, let before else { return nil }
        let pts = Int(((now - before) * 100).rounded())
        if pts == 0 { return "Same as the period before" }
        return "\(pts > 0 ? "+" : "")\(pts) points on the period before"
    }

    // MARK: Chart

    private func chartCard(_ s: Stats) -> some View {
        VStack(alignment: .leading, spacing: S.s3) {
            HStack {
                Text(chartTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(C.text)
                Spacer()
                if metric == .jobs || metric == .passRate {
                    legend(C.pass, "Passed"); legend(C.fail, "Failed"); legend(C.textMuted, "Stopped")
                }
            }
            chart(s).frame(height: 200)
        }
        .padding(S.s4)
        .background(cardBackground)
    }

    private var chartTitle: String {
        switch metric {
        case .jobs, .passRate: return "Jobs per day"
        case .median, .hours: return "Agent hours per day"
        case .drift: return "Agent hours per day"
        }
    }

    @ViewBuilder private func chart(_ s: Stats) -> some View {
        switch metric {
        case .jobs, .passRate:
            Chart {
                ForEach(s.series) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Jobs", d.passed))
                        .foregroundStyle(C.pass)
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Jobs", d.failed))
                        .foregroundStyle(C.fail)
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Jobs", d.stopped))
                        .foregroundStyle(C.textMuted)
                }
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: s.days > 14 ? 5 : 1)) { _ in
                AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
        default:
            Chart(s.series) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Hours", d.agent_hours))
                    .foregroundStyle(C.accent)
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: s.days > 14 ? 5 : 1)) { _ in
                AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text).font(.system(size: 11)).foregroundStyle(C.textDim)
        }
        .padding(.leading, S.s2)
    }

    // MARK: Projects

    private func projectsCard(_ s: Stats) -> some View {
        card("By project") {
            VStack(spacing: 0) {
                HStack {
                    Text("Project").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Jobs").frame(width: 44, alignment: .trailing)
                    Text("Passed").frame(width: 56, alignment: .trailing)
                    Text("Median").frame(width: 62, alignment: .trailing)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(C.textDim)
                .padding(.bottom, S.s2)
                ForEach(s.projects) { p in
                    Divider().opacity(0.4)
                    HStack {
                        Text(p.project).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(p.finished)").frame(width: 44, alignment: .trailing)
                        Text(p.pass_rate.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                            .foregroundStyle(rateColor(p.pass_rate))
                            .frame(width: 56, alignment: .trailing)
                        Text(p.median_minutes.map(Self.minutes) ?? "–").frame(width: 62, alignment: .trailing)
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(C.text)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func rateColor(_ r: Double?) -> Color {
        guard let r else { return C.textDim }
        return r >= 0.8 ? C.pass : r >= 0.6 ? C.warn : C.fail
    }

    // MARK: Drift

    private func driftCard(_ s: Stats) -> some View {
        card("What Drift did") {
            VStack(alignment: .leading, spacing: S.s3) {
                Text(driftLine(s.drift))
                    .font(.system(size: 12))
                    .foregroundStyle(C.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if s.activity.isEmpty {
                    Text("Nothing yet in this period.")
                        .font(.system(size: 12)).foregroundStyle(C.textDim)
                }
                ForEach(s.activity.prefix(10)) { a in
                    HStack(alignment: .top, spacing: S.s2) {
                        Image(systemName: icon(a))
                            .font(.system(size: 11))
                            .foregroundStyle(a.ok == false ? C.fail : C.accent)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.title ?? a.summary ?? a.kind.capitalized)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(C.text)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(activityMeta(a))
                                .font(.system(size: 11))
                                .foregroundStyle(C.textDim)
                        }
                    }
                }
            }
        }
    }

    private func driftLine(_ d: StatsDrift) -> String {
        var parts = ["\(d.rankings) rankings"]
        parts.append("\(d.sessions) sessions started")
        if d.cleaned_jobs + d.cleaned_worktrees + d.stopped_servers > 0 {
            parts.append("\(d.cleaned_jobs) old jobs and \(d.cleaned_worktrees) worktrees cleared")
        }
        let used = d.ranking_tokens + d.session_tokens
        return parts.joined(separator: ", ") + ". \(Self.tokens(used)) from the subscription plan."
    }

    private func icon(_ a: StatsActivity) -> String {
        switch a.kind {
        case "rank": return "list.number"
        case "session": return a.ok == false ? "xmark.circle" : "play.circle"
        case "cleanup": return "sparkles"
        case "repair": return "wrench.and.screwdriver"
        default: return "circle"
        }
    }

    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM tokens", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(Int((Double(n) / 1_000).rounded()))k tokens" }
        return "\(n) tokens"
    }

    private func activityMeta(_ a: StatsActivity) -> String {
        var parts = [Self.when(a.at)]
        if let s = a.seconds, s > 0 { parts.append(Self.minutes(s / 60)) }
        if let t = a.tokens, t > 0 { parts.append(Self.tokens(t)) }
        if a.kind == "session", let sum = a.summary { parts.append(sum) }
        return parts.joined(separator: " · ")
    }

    // MARK: Job lists

    private func jobsCard(_ title: String, _ jobs: [StatsJob], showDuration: Bool) -> some View {
        card(title) {
            VStack(spacing: 0) {
                if jobs.isEmpty {
                    Text("None in this period.").font(.system(size: 12)).foregroundStyle(C.textDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(jobs.prefix(showDuration ? 6 : 8)) { j in
                    if j.id != jobs.first?.id { Divider().opacity(0.4) }
                    HStack(alignment: .top, spacing: S.s2) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(j.title).font(.system(size: 12, weight: .medium)).foregroundStyle(C.text).lineLimit(1)
                            Text(showDuration ? (j.project ?? "") : (j.reason ?? j.detail ?? j.status))
                                .font(.system(size: 11)).foregroundStyle(C.textDim).lineLimit(2)
                        }
                        Spacer(minLength: S.s2)
                        Text(showDuration ? Self.minutes(Double(j.seconds ?? 0) / 60) : Self.when(j.ended ?? 0))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(C.textDim)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !showDuration {
                            FailureWindowManager.shared.show(jobID: j.id, fallbackTitle: j.title, fallbackDetail: j.detail ?? "")
                        }
                    }
                    .help(showDuration ? "" : "Why it failed")
                }
            }
        }
    }

    // MARK: Why

    private func whyCard(_ s: Stats) -> some View {
        card("Why jobs failed") {
            VStack(alignment: .leading, spacing: S.s3) {
                if let why = s.why, !why.kinds.isEmpty {
                    let total = max(1, why.kinds.reduce(0) { $0 + $1.count })
                    ForEach(why.kinds) { k in
                        HStack(spacing: S.s2) {
                            Text(kindLabel(k.kind)).font(.system(size: 12)).foregroundStyle(C.text)
                                .frame(width: 120, alignment: .leading)
                            GeometryReader { g in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(k.kind == "stopped" || k.kind == "no log" ? C.textMuted : C.fail)
                                    .frame(width: max(4, g.size.width * CGFloat(k.count) / CGFloat(total)))
                            }
                            .frame(height: 8)
                            Text("\(k.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(C.textDim)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                    if !why.repeat_failing_tests.isEmpty {
                        Text("Tests that failed more than once")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(C.text).padding(.top, S.s1)
                        ForEach(why.repeat_failing_tests) { t in
                            HStack {
                                Text(t.test).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                                Spacer()
                                Text("\(t.count)×").font(.system(size: 11).monospacedDigit()).foregroundStyle(C.textDim)
                            }
                        }
                    }
                    let failed = s.totals.failed + s.totals.stopped
                    Text(why.failures_with_logs == 0
                         ? "None of these \(failed) kept a log: they ran before `job run` (13 Dec). New failures show the reason, the failing tests and the log."
                         : "\(why.failures_with_logs) of \(failed) kept a log. Click a failure to see why.")
                        .font(.system(size: 11)).foregroundStyle(C.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No failures in this period.").font(.system(size: 12)).foregroundStyle(C.textDim)
                }
            }
        }
    }

    private func kindLabel(_ k: String) -> String {
        switch k {
        case "build": return "Build errors"
        case "test": return "Test failures"
        case "typecheck": return "Type errors"
        case "lint": return "Lint errors"
        case "crash": return "Crashes"
        case "timeout": return "Timeouts"
        case "install": return "Install errors"
        case "stopped": return "Never finished"
        case "no log": return "No log kept"
        default: return "Other"
        }
    }

    // MARK: Bits

    private func card<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: S.s3) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(C.text)
            content()
        }
        .padding(S.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            .fill(C.bgElevated)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).stroke(C.border, lineWidth: 0.5))
            .themeShadow(.sm)
    }

    static func minutes(_ m: Double) -> String {
        if m < 1 { return "\(Int((m * 60).rounded())) s" }
        if m < 90 { return "\(Int(m.rounded())) min" }
        return String(format: "%.1f h", m / 60)
    }

    static func when(_ t: Int) -> String {
        relative(Date(timeIntervalSince1970: TimeInterval(t)))
    }

    static func date(_ t: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }
}
