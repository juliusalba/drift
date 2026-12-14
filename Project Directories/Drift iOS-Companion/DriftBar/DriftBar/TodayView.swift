import SwiftUI
import AppKit

// The Today tab of DriftBar's menu (issue #15): what is running, what to do next (ranked
// by Claude), what failed, and what can be cleaned up. Reads AssistantStore.

private typealias C = Theme.Colors
private typealias S = Theme.Spacing

/// Fill for primary buttons: deep in both modes so white text stays readable
/// (the dark-mode accent #7AA7FF is for text and marks, too pale behind white).
private let actionFill = Color(nsColor: NSColor(name: nil) { a in
    a.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
        ? NSColor(srgbRed: 0x2F / 255, green: 0x5F / 255, blue: 0xD0 / 255, alpha: 1)
        : NSColor(srgbRed: 0x3D / 255, green: 0x59 / 255, blue: 0x96 / 255, alpha: 1)
})

struct TodayView: View {
    @ObservedObject var store: AssistantStore
    @State private var showAllRunning = false
    @State private var showCleanup = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S.s4) {
                summary
                if let msg = store.lastMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(C.textDim)
                        .padding(.horizontal, S.s1)
                        .transition(.opacity)
                }
                runningSection
                nextSection
                if !store.failed.isEmpty { failedSection }
                cleanupSection
            }
            .padding(.horizontal, S.s3)
            .padding(.vertical, S.s3)
        }
        .animation(Theme.Motion.standard, value: store.jobs)
        .animation(Theme.Motion.standard, value: store.visibleItems)
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            if let s = store.ranking?.summary, !s.isEmpty {
                Text(s)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(C.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.isRanking {
                Text("Reading your jobs, repos and pull requests")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(C.text)
            } else {
                Text("No ranking yet.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(C.text)
            }
            HStack(spacing: S.s2) {
                if store.isRanking {
                    ProgressView().controlSize(.mini)
                    Text(store.jobs.first { $0.id == "drift-today" }?.detail ?? "Ranking")
                        .font(.system(size: 11))
                        .foregroundStyle(C.textDim)
                } else {
                    Text(rankedAgo)
                        .font(.system(size: 11))
                        .foregroundStyle(C.textDim)
                    if let err = store.ranking?.error, (store.ranking?.error_at ?? 0) > (store.ranking?.ranked_at ?? 0) {
                        Text("Last ranking failed")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(C.fail)
                            .help(err)
                    }
                }
                Spacer()
                Button {
                    store.refresh(force: NSEvent.modifierFlags.contains(.option))
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .disabled(store.isRanking)
                .help("Take a fresh snapshot. Claude ranks again only if something changed (hold Option to rank anyway).")
            }
        }
        .padding(S.s3)
        .background(card)
    }

    private var rankedAgo: String {
        guard let t = store.ranking?.ranked_at else { return "Not ranked yet" }
        return "Ranked " + relative(Date(timeIntervalSince1970: TimeInterval(t)))
    }

    // MARK: Running

    private var runningSection: some View {
        let jobs = store.running
        let shown = showAllRunning ? jobs : Array(jobs.prefix(4))
        return VStack(alignment: .leading, spacing: S.s2) {
            sectionHeader("Running", count: jobs.count)
            if jobs.isEmpty {
                emptyLine("Nothing is running.")
            } else {
                VStack(spacing: 0) {
                    ForEach(shown) { job in
                        JobLine(job: job, store: store)
                        if job.id != shown.last?.id { Divider().opacity(0.4) }
                    }
                }
                .background(card)
                if jobs.count > 4 {
                    Button(showAllRunning ? "Show fewer" : "Show all \(jobs.count)") {
                        withAnimation(Theme.Motion.standard) { showAllRunning.toggle() }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                }
            }
        }
    }

    // MARK: Next up

    private var nextSection: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            sectionHeader("Next up", count: store.visibleItems.count)
            if store.visibleItems.isEmpty {
                emptyLine(store.isRanking ? "Ranking now" : "Nothing ranked. Press Refresh.")
            } else {
                ForEach(store.visibleItems) { item in
                    ItemCard(item: item, store: store)
                }
            }
        }
    }

    // MARK: Failed

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            sectionHeader("Failed or stopped", count: store.failed.count)
            VStack(spacing: 0) {
                ForEach(store.failed.prefix(6)) { job in
                    JobLine(job: job, store: store)
                        .onTapGesture {
                            FailureWindowManager.shared.show(jobID: job.id, fallbackTitle: job.title, fallbackDetail: job.detail)
                        }
                        .help("Why it failed")
                    if job.id != store.failed.prefix(6).last?.id { Divider().opacity(0.4) }
                }
            }
            .background(card)
        }
    }

    // MARK: Cleanup

    private var cleanupSection: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            HStack {
                sectionHeader("Cleanup", count: nil)
                Spacer()
                if store.isPlanningCleanup {
                    ProgressView().controlSize(.mini)
                    Text("Checking").font(.system(size: 11)).foregroundStyle(C.textDim)
                } else {
                    Button(store.cleanup == nil ? "Check what can go" : "Check again") { store.planCleanup() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .medium))
                }
            }
            if let plan = store.cleanup {
                VStack(spacing: 0) {
                    ForEach(plan.steps) { step in
                        CleanupLine(step: step, store: store)
                        if step.id != plan.steps.last?.id { Divider().opacity(0.4) }
                    }
                }
                .background(card)
                Text("Checked \(relative(Date(timeIntervalSince1970: TimeInterval(plan.planned_at)))). Branches and code are never deleted.")
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
            } else {
                emptyLine("Finds old jobs, worktrees whose work has landed, idle dev servers and forgotten changes.")
            }
        }
    }

    // MARK: Bits

    private func sectionHeader(_ title: String, count: Int?) -> some View {
        HStack(spacing: S.s2) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(C.text)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(C.textDim)
            }
        }
        .padding(.horizontal, S.s1)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(C.textDim)
            .padding(S.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            .fill(C.bgElevated)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).stroke(C.border, lineWidth: 0.5))
            .themeShadow(.sm)
    }
}

// MARK: - Rows

private struct JobLine: View {
    let job: AgentJob
    @ObservedObject var store: AssistantStore
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: S.s2) {
            statusMark.frame(width: 14, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(C.text)
                    .lineLimit(1)
                Text(job.detail.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
                    .lineLimit(2)
                if let f = job.stepFraction {
                    ProgressView(value: f).progressViewStyle(.linear).tint(C.accent).padding(.top, 2)
                }
            }
            Spacer(minLength: S.s2)
            VStack(alignment: .trailing, spacing: 2) {
                Text(job.status == .running ? elapsed(since: job.started) : relative(job.updated))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(C.textDim)
                if hover {
                    HStack(spacing: S.s2) {
                        if store.hasLog(job) {
                            Button { store.openLog(for: job) } label: { Image(systemName: "doc.text") }
                                .help("Open what Claude reported")
                        }
                        if job.status != .running {
                            Button { store.forget(job) } label: { Image(systemName: "xmark") }
                                .help("Remove from the list")
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
            }
        }
        .padding(.horizontal, S.s3)
        .padding(.vertical, S.s2)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    @ViewBuilder private var statusMark: some View {
        switch job.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(C.pass).font(.system(size: 12))
        case .fail:
            Image(systemName: "xmark.circle.fill").foregroundStyle(C.fail).font(.system(size: 12))
        case .stopped:
            Image(systemName: "stop.circle.fill").foregroundStyle(C.warn).font(.system(size: 12))
        case .stale:
            Image(systemName: "questionmark.circle").foregroundStyle(C.textDim).font(.system(size: 12))
        }
    }
}

private struct ItemCard: View {
    let item: RankedItem
    @ObservedObject var store: AssistantStore
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.s2) {
            HStack(alignment: .firstTextBaseline, spacing: S.s2) {
                Circle().fill(urgencyColor).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(C.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(item.why)
                .font(.system(size: 12))
                .foregroundStyle(C.textDim)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { withAnimation(Theme.Motion.standard) { expanded.toggle() } }
            if expanded, item.action.type == "session", let prompt = item.action.prompt {
                Text(prompt)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(C.textDim)
                    .textSelection(.enabled)
                    .padding(S.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(C.bgRaised))
            }
            HStack(spacing: S.s2) {
                Text(meta)
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
                    .lineLimit(1)
                Spacer(minLength: S.s2)
                Button { store.dismiss(item) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
                    .help("Not now. Drift leaves it out until it gets worse.")
                if let job = store.startedRun(for: item) {
                    runState(job)
                } else if item.action.type != "none" {
                    Button(actionLabel) { store.perform(item) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(actionFill)
                        .help(actionHelp)
                }
            }
        }
        .padding(S.s3)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .fill(C.bgElevated)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).stroke(C.border, lineWidth: 0.5))
                .themeShadow(.sm)
        )
    }

    @ViewBuilder private func runState(_ job: AgentJob) -> some View {
        HStack(spacing: 4) {
            if job.status == .running { ProgressView().controlSize(.mini) }
            Text(job.status == .running ? "Running" : job.status == .ok ? "Done" : "Failed")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(job.status == .ok ? C.pass : job.status == .running ? C.textDim : C.fail)
            if store.hasLog(job), job.status != .running {
                Button("Report") { store.openLog(for: job) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let r = item.repo, !r.isEmpty { parts.append(r.split(separator: "/").last.map(String.init) ?? r) }
        parts.append("about \(item.effort_min) min")
        return parts.joined(separator: " · ")
    }

    private var urgencyColor: Color {
        switch item.urgency {
        case "now": return C.fail
        case "today": return C.warn
        default: return C.accent
        }
    }

    private var actionLabel: String {
        switch item.action.type {
        case "session": return "Start"
        case "open": return "Open"
        case "command": return "Run"
        default: return "Do it"
        }
    }

    private var actionHelp: String {
        switch item.action.type {
        case "session": return "Start a Claude session in \(item.repo ?? "the repo") with this brief. It shows under Running."
        case "open": return item.action.url ?? ""
        case "command": return "Opens Terminal with: \(item.action.command ?? "")"
        default: return ""
        }
    }
}

private struct CleanupLine: View {
    let step: CleanupStep
    @ObservedObject var store: AssistantStore

    var body: some View {
        HStack(alignment: .top, spacing: S.s2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(step.count == 0 ? C.textDim : C.text)
                Text(step.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(C.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: S.s2)
            if step.safe, step.count > 0 {
                let busy = store.jobs.contains { $0.id == "drift-clean-\(step.id)" && $0.status == .running }
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Clean") { store.applyCleanup(step) }
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, S.s3)
        .padding(.vertical, S.s2)
    }
}

// MARK: - Time

func relative(_ date: Date) -> String {
    let s = Int(Date().timeIntervalSince(date))
    if s < 60 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 86400 { return "\(s / 3600) h ago" }
    return "\(s / 86400) d ago"
}

func elapsed(since date: Date) -> String {
    let s = max(0, Int(Date().timeIntervalSince(date)))
    if s < 3600 { return String(format: "%d:%02d", s / 60, s % 60) }
    return "\(s / 3600) h \((s % 3600) / 60) m"
}
