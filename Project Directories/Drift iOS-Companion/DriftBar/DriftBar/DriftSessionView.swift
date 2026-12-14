import SwiftUI
import AppKit
import Combine

/// Full-screen window for a live Claude Code session.
/// Modern SaaS-style dashboard: hero status card, three-metric row,
/// phase timeline, and a collapsible raw log for power users.
struct DriftSessionView: View {
    @ObservedObject var session: DriftSession
    @ObservedObject var recorder: SessionRecorder
    @ObservedObject var liveDiff: LiveGitWatcher
    @ObservedObject var explorer: AutoExplorer
    @StateObject private var walkthrough = WalkthroughSessionStore()
    @StateObject private var pluginRunner = DriftPluginRunner()
    var projectDirectory: URL?

    @State private var tick = Date()
    @State private var showLog = false
    @State private var autoScroll = true
    @State private var pulse = false
    @State private var expandedDiffPath: String?
    @State private var expandedDiffText: String = ""
    @State private var deepCheck: Bool = false
    @State private var pluginPlatform: DriftPluginPlatform = .auto
    @State private var attachToServer: Bool = false
    @State private var recordVideo: Bool = false
    @State private var webURL: String = "http://127.0.0.1:3000"
    @State private var selectedFinding: String?
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    init(session: DriftSession, projectDirectory: URL?) {
        self.session = session
        self.recorder = session.recorder
        self.liveDiff = session.liveDiff
        self.explorer = session.explorer
        self.projectDirectory = projectDirectory
    }

    // Redesigned 15 Dec 2026 (#10): title bar, header, then steps | stage | issues, with the
    // explorer, changed files and raw output below. Parts live in SessionCockpit.swift.
    var body: some View {
        VStack(spacing: 0) {
            w2TitleBar
            ScrollView {
                VStack(spacing: 12) {
                    w2Header
                    HStack(alignment: .top, spacing: 12) {
                        TrailCard(steps: trailSteps, model: DriftClaude.displayName.replacingOccurrences(of: "Claude ", with: ""),
                                  footer: trailFooter)
                            .frame(width: 300)
                        w2Stage
                        if failureNotice == nil {
                            FindingsCard(title: session.isRunning ? "Found so far" : "Issues", findings: findings,
                                         emptyText: session.isRunning ? "Nothing yet. Issues show here as Drift finds them." : "No issues found.",
                                         selected: $selectedFinding) { w2FindingsFooter }
                                .frame(width: 320)
                        }
                    }
                    .frame(height: 540)
                    .padding(.horizontal, 14)
                    VStack(spacing: Theme.Spacing.s5) {
                        if shouldShowExplorer { explorerCard }
                        if !liveDiff.changes.isEmpty {
                            liveDiffCard
                        } else if !session.filesChanged.isEmpty {
                            filesChangedCard
                        }
                        logCard
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
        }
        .background(W2.tray)
        .ignoresSafeArea(edges: .top)
        .frame(minWidth: 1100, minHeight: 640)
        .onReceive(timer) { tick = $0 }
        .onAppear {
            pulse = true
            // Only a walkthrough that began with this run belongs in this window; the newest file
            // on disk can be another project's (it showed COMPLETED for a failed run, #30).
            walkthrough.notBefore = DriftSessionWindowManager.isPreview ? nil : session.startedAt?.addingTimeInterval(-60)
            walkthrough.start()
        }
        .onDisappear { walkthrough.stop() }
    }

    // MARK: - Failure banner

    /// A plain sentence for why the run failed, for errors the person can act on (#31).
    private var failureExplanation: String? {
        guard session.status == .failed else { return nil }
        let raw = (session.lastError ?? "") + "\n" + session.output.suffix(2000)
        if raw.contains("disabled Claude subscription access") {
            return "Claude refused to run. The organization of the account Drift uses has turned off Claude Code for subscription logins, so pick another account for `claude_config_dir` in ~/.config/drift/config.json."
        }
        if raw.contains("Not logged in") || raw.contains("/login") {
            return "Claude isn't signed in on the account Drift uses. Run `claude auth login` for that account."
        }
        if raw.contains("2.1.280 or newer") { return "The Claude CLI is too old for this model. Update Claude Code." }
        return session.lastError
    }

    private func failureBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s3) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.Colors.fail)
            Text(.init(text))
                .font(Theme.Typography.base)
                .foregroundStyle(Theme.Colors.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Theme.Colors.fail.opacity(0.10)))
        .padding(.horizontal, Theme.Spacing.s5)
    }

    // MARK: - Background

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                Theme.Colors.bg,
                Theme.Colors.bgElevated.opacity(0.9),
                statusColor.opacity(0.06)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: Theme.Spacing.s3) {
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.Colors.accent)
            Text("Drift Session")
                .font(Theme.Typography.md)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.Colors.text)

            Text(session.command)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.Colors.textDim)
                .padding(.horizontal, Theme.Spacing.s2)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .fill(Theme.Colors.bgRaised)
                )

            if let name = projectDirectory?.lastPathComponent {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10))
                    Text(name)
                        .font(Theme.Typography.sm)
                }
                .foregroundStyle(Theme.Colors.textDim)
            }

            Spacer()

            exploreToolbarButton

            if session.isRunning {
                Button(action: session.cancel) {
                    Label("Cancel", systemImage: "stop.fill")
                }
                .keyboardShortcut(".", modifiers: .command)
                .controlSize(.regular)
            } else if session.status != .idle {
                Button("Close") { closeWindow() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.regular)
            }
        }
        .padding(.horizontal, Theme.Spacing.s5)
        .padding(.vertical, Theme.Spacing.s3)
        .background(.ultraThinMaterial)
    }

    // MARK: - Live cockpit

    private var liveCockpit: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s4) {
            VStack(spacing: Theme.Spacing.s4) {
                cockpitHeader
                cockpitStats
                pluginRunnerControls
                eventConsole
                bridgeActions
            }
            .frame(minWidth: 360, idealWidth: 420, maxWidth: 500, alignment: .top)

            liveVisualPane
                .frame(maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
        }
        .padding(Theme.Spacing.s4)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .fill(Theme.Colors.bgElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg)
                        .strokeBorder(Theme.Colors.border.opacity(0.75), lineWidth: 1)
                )
        )
        .padding(.horizontal, Theme.Spacing.s5)
    }

    private var cockpitHeader: some View {
        HStack(spacing: Theme.Spacing.s3) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .fill(cockpitTint.opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: "viewfinder.rectangular")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(cockpitTint)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.Spacing.s2) {
                    Text(walkthrough.latestSession?.app ?? "Live Tester")
                        .font(Theme.Typography.lg)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.Colors.text)
                        .lineLimit(1)
                    cockpitStatusBadge
                }
                Text(cockpitSubtitle)
                    .font(Theme.Typography.sm)
                    .foregroundStyle(Theme.Colors.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button { walkthrough.refresh() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("Refresh latest walkthrough session")
        }
    }

    private var cockpitStatusBadge: some View {
        let text = walkthrough.latestSession?.displayStatus ?? (session.isRunning ? "RUNNING" : "IDLE")
        return Text(text)
            .font(.system(size: 9, weight: .bold))
            .tracking(0.7)
            .foregroundStyle(cockpitTint)
            .padding(.horizontal, Theme.Spacing.s2)
            .padding(.vertical, 3)
            .background(Capsule().fill(cockpitTint.opacity(0.15)))
    }

    private var cockpitSubtitle: String {
        if let current = walkthrough.latestSession?.currentEvent {
            let screen = current.screen.isEmpty ? "Current step" : current.screen
            return "\(screen) · \(current.headline)"
        }
        if session.isRunning, let phase = session.currentPhase { return phase }
        return "Waiting for Drift walkthrough evidence."
    }

    private var cockpitTint: Color {
        guard let status = walkthrough.latestSession?.status else {
            return session.isRunning ? Theme.Colors.accent : Theme.Colors.textDim
        }
        if status == "completed" { return Theme.Colors.pass }
        if status == "failed" { return Theme.Colors.fail }
        if status == "needs-review" || status == "blocked" { return Theme.Colors.warn }
        return Theme.Colors.accent
    }

    private var cockpitStats: some View {
        let active = walkthrough.latestSession
        let events = active?.events.count ?? session.phases.count
        let shots = active?.artifacts.filter { $0.isVisual }.count ?? (recorder.currentFrame == nil ? 0 : 1)
        let logs = active?.artifacts.filter { $0.kind.contains("log") || $0.mime.contains("text") }.count ?? 0
        let problems = active?.problemEvents.count ?? 0
        return HStack(spacing: Theme.Spacing.s2) {
            cockpitStat("Events", value: events, tint: Theme.Colors.accent)
            cockpitStat("Shots", value: shots, tint: Theme.Colors.pass)
            cockpitStat("Logs", value: logs, tint: Theme.Colors.textDim)
            cockpitStat("Issues", value: problems, tint: problems > 0 ? Theme.Colors.warn : Theme.Colors.textDim)
        }
    }

    private var pluginRunnerControls: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s2) {
            HStack(spacing: Theme.Spacing.s2) {
                Picker("Platform", selection: $pluginPlatform) {
                    ForEach(DriftPluginPlatform.allCases) { platform in
                        Text(platform.label).tag(platform)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)

                Spacer()

                if pluginRunner.state.isRunning {
                    Button(role: .destructive) {
                        pluginRunner.stop()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                } else {
                    Button {
                        startPluginRunner()
                    } label: {
                        Label("Run Check", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(projectDirectory == nil)
                }
            }

            HStack(spacing: Theme.Spacing.s2) {
                Toggle("Attach", isOn: $attachToServer)
                    .toggleStyle(.checkbox)
                    .help("Use an already-running React/web server")

                Toggle("Video", isOn: $recordVideo)
                    .toggleStyle(.checkbox)
                    .disabled(pluginPlatform == .react)
                    .help("Ask iOS walkthroughs to record video")

                TextField("http://127.0.0.1:3000", text: $webURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .disabled(pluginPlatform == .ios)
            }
            .font(Theme.Typography.xs)

            pluginRunnerStatus
        }
        .padding(Theme.Spacing.s3)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .fill(Theme.Colors.bg.opacity(0.45))
        )
    }

    @ViewBuilder
    private var pluginRunnerStatus: some View {
        switch pluginRunner.state {
        case .idle:
            Text("Runs the Drift plugin directly and streams results into this cockpit.")
                .font(Theme.Typography.xs)
                .foregroundStyle(Theme.Colors.textMuted)
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(pluginRunner.outputLine)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.Colors.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .completed(let status):
            HStack(spacing: 6) {
                Image(systemName: status == "needs-review" ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(status == "needs-review" ? Theme.Colors.warn : Theme.Colors.pass)
                Text("Plugin finished: \(status)")
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textDim)
                if pluginRunner.reportPath != nil {
                    Button("Open") { pluginRunner.openReport() }
                        .controlSize(.mini)
                }
            }
        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "xmark.octagon")
                    .foregroundStyle(Theme.Colors.fail)
                Text(message)
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.fail)
                    .lineLimit(2)
            }
        }
    }

    private func startPluginRunner() {
        pluginRunner.run(
            projectDirectory: projectDirectory,
            platform: pluginPlatform,
            attachToServer: attachToServer,
            url: webURL,
            recordVideo: recordVideo
        )
    }

    private func cockpitStat(_ label: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.Colors.textMuted)
                .textCase(.uppercase)
                .tracking(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Spacing.s3)
        .padding(.vertical, Theme.Spacing.s2)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .fill(Theme.Colors.bg.opacity(0.5))
        )
    }

    private var eventConsole: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s2) {
            HStack {
                Label("AI Steps", systemImage: "list.bullet.rectangle")
                    .font(Theme.Typography.sm)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.Colors.text)
                Spacer()
                Text("live")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(session.isRunning ? Theme.Colors.accent : Theme.Colors.textMuted)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        let events = Array((walkthrough.latestSession?.events ?? []).suffix(12))
                        if events.isEmpty {
                            fallbackEventRows
                        } else {
                            ForEach(events) { event in
                                WalkthroughEventRow(event: event)
                                    .id(event.id)
                            }
                        }
                    }
                    .padding(Theme.Spacing.s2)
                }
                .frame(height: 236)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .fill(Theme.Colors.bg.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .strokeBorder(Theme.Colors.border.opacity(0.6), lineWidth: 1)
                )
                .onChange(of: walkthrough.latestSession?.events.count ?? 0) { _, _ in
                    if let id = walkthrough.latestSession?.events.last?.id {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                }
            }

            diagnosticStrip
        }
    }

    @ViewBuilder
    private var fallbackEventRows: some View {
        if session.phases.isEmpty {
            HStack(spacing: Theme.Spacing.s2) {
                Image(systemName: "circle.dotted")
                    .foregroundStyle(Theme.Colors.textMuted)
                Text("No walkthrough session yet.")
                    .font(Theme.Typography.sm)
                    .foregroundStyle(Theme.Colors.textDim)
            }
        } else {
            ForEach(Array(session.phases.suffix(6))) { phase in
                HStack(alignment: .top, spacing: Theme.Spacing.s2) {
                    Image(systemName: phase.state == .active ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(phase.state == .active ? Theme.Colors.accent : Theme.Colors.pass)
                    Text(phase.text)
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.text)
                        .lineLimit(2)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var diagnosticStrip: some View {
        let diagnostics = Array((walkthrough.latestSession?.diagnosticEvents ?? []).suffix(2))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: diagnostics.isEmpty ? "checkmark.shield" : "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(diagnostics.isEmpty ? Theme.Colors.pass : Theme.Colors.warn)
                Text(diagnostics.isEmpty ? "No console/network errors in latest session." : "\(diagnostics.count) recent diagnostic signal\(diagnostics.count == 1 ? "" : "s").")
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textDim)
                    .lineLimit(1)
            }
            if let latest = diagnostics.last {
                Text(latest.console.isEmpty ? (latest.network.isEmpty ? latest.logs : latest.network) : latest.console)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        }
    }

    private var bridgeActions: some View {
        HStack(spacing: Theme.Spacing.s2) {
            Button { walkthrough.openReport() } label: {
                Label("Report", systemImage: "doc.text")
            }
            .disabled(walkthrough.latestSession?.markdown == nil)

            Button { walkthrough.revealArtifacts() } label: {
                Label("Artifacts", systemImage: "folder")
            }
            .disabled(walkthrough.latestSession?.artifactsDir == nil)

            Button { walkthrough.copyProblemsPath() } label: {
                Label("Problems", systemImage: "ladybug")
            }
            .disabled(walkthrough.latestSession?.problems == nil)

            Spacer()

            Button { walkthrough.copyBridgeCommand(projectDirectory: projectDirectory) } label: {
                Image(systemName: "terminal")
            }
            .help("Copy the CLI command IDE agents can run")
        }
        .controlSize(.small)
    }

    private var liveVisualPane: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack {
                Label("Live App View", systemImage: "iphone.gen3")
                    .font(Theme.Typography.sm)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.Colors.text)
                if let artifact = walkthrough.latestSession?.visualArtifact {
                    Text(artifact.label)
                        .font(Theme.Typography.xs)
                        .foregroundStyle(Theme.Colors.textMuted)
                        .lineLimit(1)
                }
                Spacer()
                if session.isRunning || walkthrough.latestSession?.status == "active" {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                            .opacity(pulse ? 1 : 0.35)
                        Text("REC")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.red)
                    }
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.xl)
                    .fill(Color.black)

                if let image = walkthrough.latestImage ?? recorder.currentFrame {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(10)
                } else {
                    VStack(spacing: Theme.Spacing.s3) {
                        Image(systemName: "rectangle.dashed")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("Waiting for first screenshot")
                            .font(Theme.Typography.sm)
                            .foregroundStyle(.white.opacity(0.65))
                        Text("Drift will attach simulator or web captures here.")
                            .font(Theme.Typography.xs)
                            .foregroundStyle(.white.opacity(0.38))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.xl)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var compactSessionStrip: some View {
        HStack(spacing: Theme.Spacing.s4) {
            miniRuntimeStat(icon: statusIcon, title: statusLabel, value: elapsedString, tint: statusColor)
            miniRuntimeStat(icon: "waveform", title: "Phases", value: "\(session.phases.count)", tint: Theme.Colors.accent)
            miniRuntimeStat(icon: "wrench.and.screwdriver", title: "Tool calls", value: "\(session.toolCallCount)", tint: Theme.Colors.accentSecondary)
            miniRuntimeStat(icon: "doc.badge.gearshape", title: "Files", value: "\(max(session.filesChanged.count, liveDiff.changes.count))", tint: Theme.Colors.pass)
        }
        .padding(Theme.Spacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func miniRuntimeStat(icon: String, title: String, value: String, tint: Color) -> some View {
        HStack(spacing: Theme.Spacing.s2) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Colors.text)
                    .lineLimit(1)
                Text(title)
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Hero

    private var heroCard: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s5) {
            // Left: status icon + pulse
            ZStack {
                if session.isRunning {
                    Circle()
                        .fill(statusColor.opacity(0.25))
                        .frame(width: 80, height: 80)
                        .scaleEffect(pulse ? 1.15 : 0.9)
                        .opacity(pulse ? 0.0 : 0.6)
                        .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse)
                }
                Circle()
                    .fill(statusColor.opacity(0.18))
                    .frame(width: 72, height: 72)
                Image(systemName: statusIcon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: Theme.Spacing.s2) {
                    Text(statusTitle)
                        .font(Theme.Typography.xxl)
                        .foregroundStyle(Theme.Colors.text)
                    statusPill
                }
                Text(statusSubtitle)
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.textDim)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer()

            // Right: large elapsed timer
            VStack(alignment: .trailing, spacing: 2) {
                Text(elapsedString)
                    .font(.system(size: 36, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Colors.text)
                    .monospacedDigit()
                Text("elapsed")
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textMuted)
                    .textCase(.uppercase)
                    .tracking(1.0)
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity)
        .background(cardBackground)
    }

    private var statusPill: some View {
        Text(statusLabel.uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(statusColor)
            .padding(.horizontal, Theme.Spacing.s2)
            .padding(.vertical, 3)
            .background(Capsule().fill(statusColor.opacity(0.15)))
    }

    private var statusTitle: String {
        switch session.status {
        case .running:   return "Auditing…"
        case .succeeded: return "Audit complete"
        case .failed:    return "Audit failed"
        case .cancelled: return "Audit cancelled"
        case .idle:      return "Ready"
        }
    }

    private var statusSubtitle: String {
        if session.isRunning, let p = session.currentPhase { return p }
        if let err = session.lastError, session.status == .failed { return err }
        if session.status == .succeeded {
            let files = session.filesChanged.count
            if files > 0 {
                return "Drift made \(files) \(files == 1 ? "change" : "changes"). Review the log or the HTML report below."
            }
            return "Drift ran cleanly — no files modified. Open the HTML report for details."
        }
        if session.status == .cancelled { return "You stopped the session before it finished." }
        if session.status == .failed { return "Claude stopped before finishing. The raw output below has the details." }
        if projectDirectory != nil { return "Preparing Claude Code…" }
        return "Waiting for a project."
    }

    // MARK: - Auto-explorer (UI walker)

    private var shouldShowExplorer: Bool {
        switch explorer.state {
        case .idle: return false
        default: return true
        }
    }

    @ViewBuilder
    private var exploreToolbarButton: some View {
        switch explorer.state {
        case .exploring, .waitingForSimulator:
            Button(action: { explorer.stop() }) {
                Label("Stop walk", systemImage: "hand.raised.fill")
            }
            .controlSize(.regular)
        default:
            Button(action: startExplorer) {
                Label("Auto-walk UI", systemImage: "figure.walk.motion")
            }
            .controlSize(.regular)
            .help("Let Drift tap through every button in the running simulator")
        }
    }

    private func startExplorer() {
        guard let dir = projectDirectory else { return }
        explorer.start(projectDirectory: dir, maxSteps: 20, deepCheck: deepCheck)
    }

    private var explorerCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack(spacing: Theme.Spacing.s2) {
                Label("Tester", systemImage: "figure.walk.motion")
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.text)
                explorerStatePill
                Spacer()
                if explorer.state == .exploring {
                    Text("\(explorer.steps.count) steps")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.Colors.textDim)
                }
            }

            // Verdict summary is the headline answer: how many dead buttons
            // did we find, how many bugs? Show it as soon as there's a step,
            // so the user doesn't have to open the HTML report to see damage.
            if !explorer.steps.isEmpty {
                testerSummaryRow
            }

            switch explorer.state {
            case .unavailable(let reason):
                VStack(alignment: .leading, spacing: Theme.Spacing.s2) {
                    Text("`idb` not installed")
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.warn)
                    Text(reason)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textDim)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .failed(let msg):
                Text(msg)
                    .font(Theme.Typography.sm)
                    .foregroundStyle(Theme.Colors.fail)
            case .waitingForSimulator:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the simulator to boot before walking…")
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textDim)
                }
            default:
                if explorer.steps.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
                        Text("Drift will tap every reachable button and flag dead ones by comparing the screen before and after each tap.")
                            .font(Theme.Typography.sm)
                            .foregroundStyle(Theme.Colors.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle(isOn: $deepCheck) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Deep check (vision)")
                                    .font(Theme.Typography.sm)
                                    .foregroundStyle(Theme.Colors.text)
                                Text("Ask Claude to inspect each frame for layout bugs. ~3–5s per tap.")
                                    .font(Theme.Typography.xs)
                                    .foregroundStyle(Theme.Colors.textMuted)
                            }
                        }
                        .toggleStyle(.switch)
                    }
                } else {
                    explorerStepsGrid
                }
            }

            if let url = explorer.reportURL,
               FileManager.default.fileExists(atPath: url.path) {
                HStack {
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("View report", systemImage: "doc.richtext")
                    }
                    .controlSize(.regular)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    /// Counts per verdict — so the eyes land on "3 dead buttons" rather than
    /// scrolling 20 tiles to spot the red borders.
    private var testerSummaryRow: some View {
        let s = explorer.steps
        let responsive = s.filter { $0.verdict == .responsive }.count
        let dead = s.filter { $0.verdict == .unresponsive }.count
        let errors = s.filter { $0.verdict == .error }.count
        let bugs = s.reduce(0) { $0 + $1.bugs.count }
        return HStack(spacing: Theme.Spacing.s3) {
            testerStat(label: "Responsive", value: responsive, tint: Theme.Colors.pass)
            testerStat(label: "Dead buttons", value: dead, tint: Theme.Colors.fail)
            testerStat(label: "Errors", value: errors, tint: Theme.Colors.warn)
            testerStat(label: "Visual bugs", value: bugs, tint: Theme.Colors.warn)
        }
    }

    private func testerStat(label: String, value: Int, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text("\(value)")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(value > 0 ? tint : Theme.Colors.textMuted)
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.Colors.textDim)
                .textCase(.uppercase)
                .tracking(0.5)
        }
        .padding(.horizontal, Theme.Spacing.s3)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .fill(Theme.Colors.bg.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .strokeBorder(Theme.Colors.border.opacity(0.6), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var explorerStatePill: some View {
        let (label, color): (String, Color) = {
            switch explorer.state {
            case .idle:               return ("IDLE", Theme.Colors.textDim)
            case .unavailable:        return ("SETUP NEEDED", Theme.Colors.warn)
            case .waitingForSimulator:return ("WAITING", Theme.Colors.accent)
            case .exploring:          return ("WALKING", Theme.Colors.accent)
            case .finished:           return ("DONE", Theme.Colors.pass)
            case .failed:             return ("FAILED", Theme.Colors.fail)
            }
        }()
        Text(label)
            .font(.system(size: 9, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(color)
            .padding(.horizontal, Theme.Spacing.s2)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private var explorerStepsGrid: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: Theme.Spacing.s3) {
                ForEach(explorer.steps) { step in
                    ExplorerStepTile(step: step)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(height: 220)
    }

    // MARK: - Simulator mirror (live TV view)

    /// Only hide the mirror card once the session has fully idled with no
    /// recording ever started. During active runs or after a successful run
    /// (so users can open the MP4), keep it visible.
    private var shouldShowMirror: Bool {
        if session.isRunning { return true }
        if recorder.recordingURL != nil { return true }
        if recorder.currentFrame != nil { return true }
        return false
    }

    private var simulatorMirrorCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack(spacing: Theme.Spacing.s2) {
                Label("Simulator", systemImage: "iphone.gen3")
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.text)
                if let name = recorder.bootedDeviceName {
                    Text(name)
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textDim)
                }
                Spacer()
                mirrorStatusBadge
            }

            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .fill(Color.black.opacity(0.85))

                if let frame = recorder.currentFrame {
                    Image(nsImage: frame)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                        .overlay(alignment: .topLeading) { recordingBadge.padding(10) }
                        .overlay(alignment: .bottomTrailing) { frameCounterBadge.padding(10) }
                } else {
                    waitingForSimulatorOverlay
                }
            }
            .frame(minHeight: 360, maxHeight: 520)

            if let url = recorder.recordingURL, !session.isRunning,
               FileManager.default.fileExists(atPath: url.path) {
                HStack {
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Play recording", systemImage: "play.rectangle.fill")
                    }
                    .controlSize(.small)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Label("Reveal", systemImage: "folder")
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    @ViewBuilder
    private var mirrorStatusBadge: some View {
        switch recorder.state {
        case .idle:
            EmptyView()
        case .waitingForSimulator:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Waiting for simulator")
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textDim)
            }
        case .recording:
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                    .opacity(pulse ? 1.0 : 0.35)
                Text("REC \(Self.formatDuration(recorder.recordingSeconds))")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.red)
            }
        case .stopped:
            Text("Recording saved")
                .font(Theme.Typography.xs)
                .foregroundStyle(Theme.Colors.pass)
        case .failed(let msg):
            Text(msg)
                .font(Theme.Typography.xs)
                .foregroundStyle(Theme.Colors.fail)
                .lineLimit(1)
        }
    }

    private var recordingBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
            Text("REC")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .opacity(recorder.state == .idle || recorder.state == .waitingForSimulator ? 0 : 1)
    }

    private var frameCounterBadge: some View {
        Text("\(recorder.frameCount) frames")
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }

    private var waitingForSimulatorOverlay: some View {
        VStack(spacing: Theme.Spacing.s3) {
            Image(systemName: "iphone.gen3.slash")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.white.opacity(0.4))
            Text(recorder.state == .waitingForSimulator
                 ? "Waiting for the simulator to boot…"
                 : "No simulator mirror yet")
                .font(Theme.Typography.sm)
                .foregroundStyle(.white.opacity(0.6))
            Text("Drift records automatically once the app launches.")
                .font(Theme.Typography.xs)
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.Spacing.s5)
    }

    private static func formatDuration(_ s: TimeInterval) -> String {
        let secs = Int(s)
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }

    // MARK: - Metrics row

    private var metricsRow: some View {
        HStack(spacing: Theme.Spacing.s4) {
            MetricTile(
                icon: "waveform",
                tint: Theme.Colors.accent,
                value: "\(session.phases.count)",
                label: "Phases",
                footnote: phasesFootnote
            )
            MetricTile(
                icon: "wrench.and.screwdriver.fill",
                tint: Theme.Colors.accentSecondary,
                value: "\(session.toolCallCount)",
                label: "Tool calls",
                footnote: "Reads, edits, searches by Claude"
            )
            MetricTile(
                icon: "doc.badge.gearshape.fill",
                tint: session.filesChanged.isEmpty ? Theme.Colors.textMuted : Theme.Colors.pass,
                value: "\(session.filesChanged.count)",
                label: "Files changed",
                footnote: session.filesChanged.isEmpty ? "Nothing touched yet" : "New changes from this session"
            )
        }
    }

    private var phasesFootnote: String {
        if session.phases.isEmpty { return "Waiting for Claude's first update" }
        let active = session.phases.contains { $0.state == .active }
        if active { return "One phase in progress" }
        return "All phases resolved"
    }

    // MARK: - Phase timeline

    private var phaseTimelineCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack {
                Label("Timeline", systemImage: "list.bullet.indent")
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.text)
                Spacer()
                if session.isRunning {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("live")
                            .font(Theme.Typography.xs)
                            .foregroundStyle(Theme.Colors.textDim)
                    }
                }
            }

            if session.phases.isEmpty {
                Text(session.isRunning ? "Claude is thinking…" : "No timeline captured.")
                    .font(Theme.Typography.sm)
                    .foregroundStyle(Theme.Colors.textDim)
                    .padding(.vertical, Theme.Spacing.s3)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(session.phases.enumerated()), id: \.element.id) { idx, phase in
                        PhaseRow(
                            phase: phase,
                            isLast: idx == session.phases.count - 1,
                            now: tick
                        )
                    }
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: - Files changed

    private var filesChangedCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack {
                Label("Files changed", systemImage: "pencil.and.list.clipboard")
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.text)
                Spacer()
                Text("\(session.filesChanged.count)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Colors.pass)
                    .padding(.horizontal, Theme.Spacing.s2)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.Colors.pass.opacity(0.15)))
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(session.filesChanged.prefix(8), id: \.self) { file in
                    HStack(spacing: Theme.Spacing.s2) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.Colors.textDim)
                        Text(file)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.Colors.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if session.filesChanged.count > 8 {
                    Text("+ \(session.filesChanged.count - 8) more")
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textMuted)
                        .padding(.top, 2)
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: - Live diff pane

    private var liveDiffCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            HStack {
                Label("Live changes", systemImage: "arrow.triangle.2.circlepath")
                    .font(Theme.Typography.md)
                    .foregroundStyle(Theme.Colors.text)
                if session.isRunning {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("updating every 2s")
                            .font(Theme.Typography.xs)
                            .foregroundStyle(Theme.Colors.textDim)
                    }
                }
                Spacer()
                Text("\(liveDiff.changes.count) \(liveDiff.changes.count == 1 ? "file" : "files")")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Colors.accent)
                    .padding(.horizontal, Theme.Spacing.s2)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.Colors.accent.opacity(0.15)))
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(liveDiff.changes.prefix(12)) { change in
                    liveDiffRow(change)
                }
                if liveDiff.changes.count > 12 {
                    Text("+ \(liveDiff.changes.count - 12) more")
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textMuted)
                        .padding(.top, 2)
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    @ViewBuilder
    private func liveDiffRow(_ change: LiveGitWatcher.Change) -> some View {
        let isExpanded = expandedDiffPath == change.path
        VStack(alignment: .leading, spacing: 0) {
            Button(action: { toggleExpanded(change) }) {
                HStack(spacing: Theme.Spacing.s2) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textDim)
                        .frame(width: 12)
                    Image(systemName: iconName(for: change.path))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.textDim)
                    Text(change.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.Colors.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if change.additions > 0 {
                        Text("+\(change.additions)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.Colors.pass)
                    }
                    if change.deletions > 0 {
                        Text("-\(change.deletions)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.Colors.fail)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .fill(change.isNew ? Theme.Colors.accent.opacity(0.1) : Color.clear)
                )
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(expandedDiffText.isEmpty ? "Loading…" : expandedDiffText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Theme.Colors.text.opacity(0.85))
                        .textSelection(.enabled)
                        .padding(Theme.Spacing.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .fill(Theme.Colors.bg.opacity(0.5))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(Theme.Colors.border, lineWidth: 1)
                )
                .padding(.leading, 24)
                .padding(.top, 4)
                .padding(.bottom, 6)
            }
        }
    }

    private func toggleExpanded(_ change: LiveGitWatcher.Change) {
        if expandedDiffPath == change.path {
            expandedDiffPath = nil
            expandedDiffText = ""
            return
        }
        expandedDiffPath = change.path
        expandedDiffText = ""
        liveDiff.diff(for: change.path) { text in
            // Drop stale completions if the user expanded a different row
            // before this one returned.
            if expandedDiffPath == change.path {
                expandedDiffText = text
            }
        }
        liveDiff.clearNewFlag(for: change.path)
    }

    private func iconName(for path: String) -> String {
        if path.hasSuffix(".swift") { return "swift" }
        if path.hasSuffix(".json") || path.hasSuffix(".plist") { return "curlybraces" }
        if path.hasSuffix(".md") { return "doc.text" }
        return "doc"
    }

    // MARK: - Raw log (collapsible)

    private var logCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s3) {
            Button(action: { withAnimation(.easeInOut(duration: 0.2)) { showLog.toggle() } }) {
                HStack {
                    Label("Raw output", systemImage: "terminal")
                        .font(Theme.Typography.md)
                        .foregroundStyle(Theme.Colors.text)
                    Text("(from \(DriftClaude.displayName))")
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textMuted)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textDim)
                        .rotationEffect(.degrees(showLog ? 90 : 0))
                }
            }
            .buttonStyle(.plain)

            if showLog {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(session.output.isEmpty ? "No output yet." : session.output)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .foregroundStyle(Theme.Colors.text.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Theme.Spacing.s3)
                            .id("output")
                    }
                    .frame(height: 320)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .fill(Theme.Colors.bg.opacity(0.5))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.md)
                            .strokeBorder(Theme.Colors.border, lineWidth: 1)
                    )
                    .onChange(of: session.output) { _, _ in
                        guard autoScroll else { return }
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("output", anchor: .bottom)
                        }
                    }
                }

                HStack(spacing: Theme.Spacing.s2) {
                    Toggle("Auto-scroll", isOn: $autoScroll)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(Theme.Typography.sm)
                        .foregroundStyle(Theme.Colors.textDim)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.output, forType: .string)
                    } label: {
                        Label("Copy log", systemImage: "doc.on.clipboard")
                    }
                    .controlSize(.small)
                    .disabled(session.output.isEmpty)

                    if let url = latestReportURL() {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("Open HTML report", systemImage: "doc.richtext")
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if let url = latestReportURL() {
                HStack {
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open HTML report", systemImage: "doc.richtext")
                    }
                    .controlSize(.regular)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(Theme.Spacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: - Shared styling

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.lg)
            .fill(Theme.Colors.bgElevated)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg)
                    .strokeBorder(Theme.Colors.border.opacity(0.8), lineWidth: 1)
            )
            .themeShadow(Theme.ShadowStyle.sm)
    }

    private var statusColor: Color {
        switch session.status {
        case .running:   return Theme.Colors.accent
        case .succeeded: return Theme.Colors.pass
        case .failed:    return Theme.Colors.fail
        case .cancelled: return Theme.Colors.warn
        case .idle:      return Theme.Colors.textDim
        }
    }

    private var statusIcon: String {
        switch session.status {
        case .running:   return "waveform.badge.magnifyingglass"
        case .succeeded: return "checkmark.circle.fill"
        case .failed:    return "exclamationmark.triangle.fill"
        case .cancelled: return "stop.circle.fill"
        case .idle:      return "circle"
        }
    }

    private var statusLabel: String {
        switch session.status {
        case .running:   return "Running"
        case .succeeded: return "Done"
        case .failed:    return "Failed"
        case .cancelled: return "Cancelled"
        case .idle:      return "Idle"
        }
    }

    private var elapsedString: String {
        let _ = tick
        let seconds = Int(session.elapsed)
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Actions

    private func closeWindow() {
        DriftSessionWindowManager.shared.close()
    }

    private func latestReportURL() -> URL? {
        guard let dir = projectDirectory else { return nil }
        let reports = dir.appendingPathComponent("drift-reports", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: reports,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let runDirs = entries.filter {
            $0.hasDirectoryPath && $0.lastPathComponent.hasPrefix("run-")
        }
        let latest = runDirs.max(by: { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        })
        guard let runDir = latest else { return nil }
        let html = runDir.appendingPathComponent("report.html")
        return FileManager.default.fileExists(atPath: html.path) ? html : nil
    }
}

// MARK: - Metric tile

private struct MetricTile: View {
    let icon: String
    let tint: Color
    let value: String
    let label: String
    let footnote: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s2) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.md)
                        .fill(tint.opacity(0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                }
                Spacer()
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Colors.text)
                    .monospacedDigit()
            }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.Colors.text)
                .textCase(.uppercase)
                .tracking(0.5)
            Text(footnote)
                .font(Theme.Typography.xs)
                .foregroundStyle(Theme.Colors.textMuted)
                .lineLimit(1)
        }
        .padding(Theme.Spacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.lg)
                .fill(Theme.Colors.bgElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.lg)
                        .strokeBorder(Theme.Colors.border.opacity(0.8), lineWidth: 1)
                )
        )
    }
}

// MARK: - Explorer step tile

private struct ExplorerStepTile: View {
    let step: AutoExplorer.Step

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            thumbnail
            HStack(spacing: 4) {
                Text("Step \(step.index + 1)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.Colors.text)
                Spacer()
                verdictPill
            }
            Text(step.targetLabel ?? step.action)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.Colors.textDim)
                .lineLimit(2)
                .frame(maxWidth: 140, alignment: .leading)
            if !step.bugs.isEmpty {
                Text("\(step.bugs.count) bug\(step.bugs.count == 1 ? "" : "s")")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.Colors.warn)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Theme.Colors.warn.opacity(0.15))
                    )
            }
        }
        .frame(width: 140)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let url = step.screenshotPath,
           let img = NSImage(contentsOf: url) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 140, height: 160)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .strokeBorder(verdictColor, lineWidth: 2)
                )
        } else {
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .fill(Color.black.opacity(0.2))
                .frame(width: 140, height: 160)
                .overlay(
                    Image(systemName: "xmark.octagon")
                        .foregroundStyle(Theme.Colors.textDim)
                )
        }
    }

    private var verdictColor: Color {
        switch step.verdict {
        case .responsive:   return Theme.Colors.pass
        case .unresponsive: return Theme.Colors.fail
        case .error:        return Theme.Colors.warn
        case .navigation:   return Theme.Colors.accent
        case .unknown:      return Theme.Colors.border
        }
    }

    private var verdictPill: some View {
        let (label, color): (String, Color) = {
            switch step.verdict {
            case .responsive:   return ("OK", Theme.Colors.pass)
            case .unresponsive: return ("DEAD", Theme.Colors.fail)
            case .error:        return ("ERR", Theme.Colors.warn)
            case .navigation:   return ("NAV", Theme.Colors.accent)
            case .unknown:      return ("?",   Theme.Colors.textDim)
            }
        }()
        return Text(label)
            .font(.system(size: 8, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

// MARK: - Phase row

private struct PhaseRow: View {
    let phase: DriftSession.Phase
    let isLast: Bool
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s3) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(dotColor.opacity(0.2))
                        .frame(width: 22, height: 22)
                    Image(systemName: dotIcon)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(dotColor)
                }
                if !isLast {
                    Rectangle()
                        .fill(Theme.Colors.border)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(phase.text)
                    .font(Theme.Typography.base)
                    .foregroundStyle(Theme.Colors.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(durationLabel)
                    .font(Theme.Typography.xs)
                    .foregroundStyle(Theme.Colors.textMuted)
            }
            .padding(.bottom, isLast ? 0 : Theme.Spacing.s3)

            Spacer()
        }
    }

    private var dotColor: Color {
        switch phase.state {
        case .active:    return Theme.Colors.accent
        case .completed: return Theme.Colors.pass
        case .failed:    return Theme.Colors.fail
        }
    }

    private var dotIcon: String {
        switch phase.state {
        case .active:    return "circle.fill"
        case .completed: return "checkmark"
        case .failed:    return "xmark"
        }
    }

    private var durationLabel: String {
        let end = phase.endedAt ?? now
        let secs = max(0, Int(end.timeIntervalSince(phase.startedAt)))
        let suffix = phase.state == .active ? " (running)" : ""
        if secs < 60 { return "\(secs)s\(suffix)" }
        return "\(secs / 60)m \(secs % 60)s\(suffix)"
    }
}

private struct WalkthroughEventRow: View {
    let event: WalkthroughEvent

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s2) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 22, height: 22)
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if !event.screen.isEmpty {
                        Text(event.screen)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Colors.text)
                            .lineLimit(1)
                    }
                    Text(event.status.isEmpty ? event.type : event.status)
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tint.opacity(0.12)))
                }

                Text(event.headline)
                    .font(Theme.Typography.sm)
                    .foregroundStyle(Theme.Colors.text)
                    .lineLimit(2)

                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(Theme.Typography.xs)
                        .foregroundStyle(Theme.Colors.textMuted)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private var tint: Color {
        if event.status == "passed" || event.status == "completed" { return Theme.Colors.pass }
        if event.status == "failed" || event.status == "blocked" { return Theme.Colors.fail }
        if event.status == "needs-review" { return Theme.Colors.warn }
        if event.type == "summary" { return Theme.Colors.accentSecondary }
        return Theme.Colors.accent
    }

    private var icon: String {
        if event.type == "summary" { return "checkmark.seal" }
        if event.type == "finding" || event.type == "design-review" { return "exclamationmark.triangle" }
        if event.type == "screen_capture" { return "camera" }
        if event.type.contains("tap") || event.type == "action" { return "hand.tap" }
        if event.status == "failed" || event.status == "blocked" { return "xmark" }
        return "circle"
    }
}

// MARK: - Window manager

@MainActor
final class DriftSessionWindowManager: NSObject, NSWindowDelegate {
    static let shared = DriftSessionWindowManager()

    private var window: NSWindow?
    /// Package-internal so DriftService can observe status/phase and keep the
    /// menu bar header in sync without racing against this window's lifecycle.
    let session = DriftSession()

    /// Opens the session window and starts the given slash command.
    /// If a run is already in progress the existing window is brought forward.
    /// Debug captures only (`--session-preview running|done|failed <folder>`): the window filled
    /// with sample phases and no Claude run, so each state can be screenshotted.
    /// Set by `preview`: the window then shows the newest walkthrough on disk, whatever its age.
    static var isPreview = false

    func preview(state: String, projectDirectory: URL) {
        Self.isPreview = true
        let now = Date()
        session.command = "/drift-check"
        session.startedAt = now.addingTimeInterval(-72)
        session.phases = [
            .init(text: "Build the app", startedAt: now.addingTimeInterval(-72), endedAt: now.addingTimeInterval(-24), state: .completed),
            .init(text: "Open it on the simulator", startedAt: now.addingTimeInterval(-24), endedAt: now.addingTimeInterval(-15), state: .completed),
            .init(text: "Walk the screens", startedAt: now.addingTimeInterval(-15), endedAt: state == "running" ? nil : now, state: state == "running" ? .active : .completed),
        ]
        session.toolCallCount = 23
        switch state {
        case "failed":
            session.phases = []
            session.toolCallCount = 0
            session.startedAt = now.addingTimeInterval(-17)
            session.endedAt = now
            session.output = "Your organization has disabled Claude subscription access for Claude Code · Use an Anthropic API key instead, or ask your admin to enable access"
            session.lastError = "Claude stopped with exit code 1"
            session.status = .failed
        case "done":
            session.phases += [
                .init(text: "Check tokens in the code", startedAt: now, endedAt: now.addingTimeInterval(38), state: .completed),
                .init(text: "Write the report", startedAt: now, endedAt: now.addingTimeInterval(11), state: .completed),
            ]
            session.endedAt = now
            session.status = .succeeded
        default:
            session.currentPhase = "Walking the screens"
            session.status = .running
        }
        start(slashCommand: "/drift-check", projectDirectory: projectDirectory, run: false)
    }

    func start(slashCommand: String, projectDirectory: URL, run: Bool = true) {
        dismissMenuBarPopover()

        if window == nil {
            let view = DriftSessionView(session: session, projectDirectory: projectDirectory)
            let host = NSHostingView(rootView: view)
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "Drift Session — \(projectDirectory.lastPathComponent)"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.contentView = host
            w.minSize = NSSize(width: 1100, height: 640)
            // The redesign is a light window with a dark stage; it keeps that look in dark mode (#10).
            w.appearance = NSAppearance(named: .aqua)
            w.center()
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.backgroundColor = NSColor.windowBackgroundColor
            window = w
        } else {
            let view = DriftSessionView(session: session, projectDirectory: projectDirectory)
            window?.contentView = NSHostingView(rootView: view)
            window?.title = "Drift Session — \(projectDirectory.lastPathComponent)"
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if run, !session.isRunning {
            session.run(slashCommand: slashCommand, projectDirectory: projectDirectory)
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if session.isRunning { session.cancel() }
        window = nil
    }

    private func dismissMenuBarPopover() {
        for win in NSApp.windows {
            let typeName = String(describing: type(of: win))
            if typeName.contains("StatusBar") || typeName.contains("MenuBarExtra") {
                win.close()
            }
        }
    }
}

// MARK: - Redesigned window: the session mapped onto SessionCockpit's parts (#10)

extension DriftSessionView {
    private var projectName: String { projectDirectory?.lastPathComponent ?? "this project" }
    private var problems: [WalkthroughEvent] { walkthrough.latestSession?.problemEvents ?? [] }
    private var visualShots: [WalkthroughArtifact] { (walkthrough.latestSession?.artifacts ?? []).filter { $0.isVisual } }
    private var commandLabel: String {
        switch session.command {
        case "/drift-check", "/drift:check": "Design check"
        case "/drift-fix", "/drift:fix": "Design fix"
        case "/drift-loop", "/drift:loop": "Check and fix loop"
        default: session.command.isEmpty ? "Drift session" : session.command
        }
    }

    // MARK: Title bar

    var w2TitleBar: some View {
        HStack(spacing: 10) {
            Image(nsImage: DriftGlyph.image(.idle)).renderingMode(.template).resizable()
                .frame(width: 15, height: 15).foregroundStyle(W2.accent)
            Text(projectName).font(.system(size: 13)).foregroundStyle(W2.muted).lineLimit(1)
            Text("/").font(.system(size: 13)).foregroundStyle(W2.faint)
            Text(commandLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(W2.ink).lineLimit(1)
            Spacer(minLength: 12)
            W2Pill(kind: pillKind, text: pillText)
            if !session.isRunning, failureNotice == nil {
                exploreToolbarButton.buttonStyle(W2ButtonStyle())
            }
            if session.isRunning {
                Button(action: session.cancel) { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(W2ButtonStyle())
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                if failureNotice == nil, walkthrough.latestSession?.markdown != nil {
                    Button { walkthrough.openReport() } label: { Label("Open report", systemImage: "doc.text") }
                        .buttonStyle(W2ButtonStyle())
                }
                if session.status == .succeeded, !problems.isEmpty, let dir = projectDirectory {
                    Button {
                        DriftSessionWindowManager.shared.start(slashCommand: "/drift-fix", projectDirectory: dir)
                    } label: { Label("Fix \(problems.count) issue\(problems.count == 1 ? "" : "s")", systemImage: "sparkles") }
                        .buttonStyle(W2ButtonStyle(dark: true))
                }
                if session.status != .idle {
                    Button("Close") { closeWindow() }.buttonStyle(W2ButtonStyle()).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(.leading, 86).padding(.trailing, 14)
        .frame(height: 52)
    }

    private var pillKind: W2Pill.Kind {
        switch session.status {
        case .running: .running
        case .failed: .fail
        case .succeeded: problems.isEmpty ? .done : .warn
        case .cancelled, .idle: .idle
        }
    }

    private var pillText: String {
        switch session.status {
        case .running: "Running · \(elapsedString)"
        case .failed: "Stopped after \(elapsedString)"
        case .succeeded: problems.isEmpty ? "Passed in \(elapsedString)" : "Finished in \(elapsedString)"
        case .cancelled: "Stopped"
        case .idle: "Ready"
        }
    }

    // MARK: Header

    var w2Header: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle).font(.system(size: 22, weight: .semibold)).tracking(-0.3).foregroundStyle(W2.ink)
                Text(headerLede).font(.system(size: 13)).foregroundStyle(W2.muted).lineLimit(1)
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                if failureNotice == nil, !visualShots.isEmpty { W2Chip(icon: "iphone", text: "\(visualShots.count) screens") }
                W2Chip(icon: "wrench.and.screwdriver", text: "\(session.toolCallCount) tool calls")
                W2Chip(icon: "person.crop.circle", text: accountLabel)
            }
        }
        .padding(.horizontal, 24).padding(.top, 2)
    }

    /// The login this repo's runs use (its .claude-account, #32), by its email when known.
    private var accountLabel: String {
        let dir = session.usedConfigDir ?? ClaudeCLI.configDir(for: projectDirectory)
        if let email = ClaudeCLI.accountEmail(configDir: dir) { return email }
        return (dir ?? "").isEmpty ? "~/.claude" : "~/" + ((dir ?? "") as NSString).lastPathComponent
    }

    /// The other login for a one-off run: personal for a RealP repo, RealP otherwise.
    private var otherLogin: (dir: String, email: String) {
        let home = NSHomeDirectory()
        let current = ClaudeCLI.configDir(for: projectDirectory) ?? ""
        let other = current.hasSuffix(".claude-work") ? home + "/.claude-personal" : home + "/.claude-work"
        return (other, ClaudeCLI.accountEmail(configDir: other) ?? "~/" + (other as NSString).lastPathComponent)
    }

    private var headerTitle: String {
        let n = problems.count, screens = visualShots.count
        switch session.status {
        case .idle: return "Ready to check \(projectName)"
        case .running: return "Checking \(projectName) against its design"
        case .cancelled: return "Check stopped"
        case .failed: return session.toolCallCount == 0 ? "This check didn't start" : "This check stopped with an error"
        case .succeeded:
            if screens == 0 { return n == 0 ? "Check finished" : "\(n) issue\(n == 1 ? "" : "s") found" }
            return n == 0 ? "No issues on \(screens) screens" : "\(n) issue\(n == 1 ? "" : "s") on \(screens) screens"
        }
    }

    private var headerLede: String {
        switch session.status {
        case .idle: return "Choose what to check, then run it."
        case .running: return session.currentPhase ?? "Starting Claude"
        case .cancelled: return "You stopped it. Nothing else runs until you start it again."
        case .failed: return failureNotice?.title ?? "Claude stopped before the check finished."
        case .succeeded:
            return problems.isEmpty ? "Every screen Drift visited matched the design."
                : "Pick an issue to see where it is. Fix opens a branch and checks those screens again."
        }
    }

    // MARK: Steps

    private func durationText(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s)s" : "\(s / 60):" + String(format: "%02d", s % 60)
    }

    private var trailSteps: [TrailStep] {
        var steps: [TrailStep] = session.phases.enumerated().map { i, p in
            let state: TrailStep.State
            switch p.state {
            case .completed: state = .done
            case .failed: state = .failed
            case .active: state = session.isRunning ? .running : (session.status == .failed ? .failed : .warn)
            }
            let end = p.endedAt ?? (session.isRunning ? tick : session.endedAt ?? tick)
            return TrailStep(id: "phase-\(i)", title: p.text, state: state, time: durationText(end.timeIntervalSince(p.startedAt)))
        }
        if let i = steps.lastIndex(where: { $0.state == .running }) {
            steps[i].status = "Working"
            steps[i].subs = walkthroughSubs
        }
        if steps.isEmpty {
            if session.isRunning {
                steps = [TrailStep(id: "start", title: "Start Claude", state: .running, time: elapsedString, status: "Starting")]
            } else if session.status == .failed {
                steps = [TrailStep(id: "start", title: "Start Claude", state: .failed, time: elapsedString,
                                   status: failureNotice?.refused == true ? "Refused" : "Failed")]
            }
        }
        return steps
    }

    /// The latest walkthrough events, as sub-steps of the running step.
    private var walkthroughSubs: [TrailSub] {
        let events = Array((walkthrough.latestSession?.events ?? []).suffix(5))
        return events.enumerated().map { i, e in
            let what = [e.screen, e.action].filter { !$0.isEmpty }.joined(separator: ": ")
            return TrailSub(id: e.id, title: what.isEmpty ? e.type : what,
                            detail: e.status.isEmpty ? nil : e.status,
                            state: i == events.count - 1 ? .current : .done)
        }
    }

    private var trailFooter: String {
        switch session.status {
        case .running: "\(elapsedString) so far"
        case .idle: "Runs on your Claude subscription"
        default: "Took \(elapsedString)"
        }
    }

    // MARK: Issues

    private var findings: [Finding] {
        problems.map { e in
            let high = e.status == "failed" || ["high", "critical", "error"].contains(e.severity.lowercased())
            let title = [e.actual, e.action, e.recommendation].first { !$0.isEmpty } ?? e.type
            let detail = e.expected.isEmpty ? e.recommendation : "The design asks for \(e.expected)."
            var loc: String?
            if !e.file.isEmpty {
                loc = (e.file as NSString).lastPathComponent + (e.line.isEmpty ? "" : ":\(e.line)")
            } else if !e.screen.isEmpty {
                loc = e.screen
            }
            return Finding(id: e.id, severity: high ? .high : .medium, title: title,
                           detail: detail == title ? "" : detail, location: loc)
        }
    }

    /// Report, artifacts and the issues file, as small buttons that fit the 320 pt card.
    private var w2FindingsFooter: some View {
        HStack(spacing: 6) {
            Button { walkthrough.openReport() } label: { Label("Report", systemImage: "doc.text") }
                .disabled(walkthrough.latestSession?.markdown == nil)
            Button { walkthrough.revealArtifacts() } label: { Label("Files", systemImage: "folder") }
                .disabled(walkthrough.latestSession?.artifactsDir == nil)
                .help("Show the captures and logs in Finder")
            Spacer(minLength: 0)
            Button { walkthrough.copyProblemsPath() } label: { Image(systemName: "doc.on.doc") }
                .disabled(walkthrough.latestSession?.problems == nil)
                .help("Copy the path of the issues file")
            Button { walkthrough.copyBridgeCommand(projectDirectory: projectDirectory) } label: { Image(systemName: "terminal") }
                .help("Copy the command an IDE agent can run")
        }
        .buttonStyle(W2ButtonStyle())
        .controlSize(.small)
    }

    // MARK: Stage

    @ViewBuilder var w2Stage: some View {
        StageCard(title: stageTitle, trailing: stageTrailing, live: session.isRunning) {
            if let notice = failureNotice {
                Spacer(minLength: 0)
                StageNoticeCard(title: notice.title, message: notice.message, raw: notice.raw) {
                    if notice.refused {
                        let other = otherLogin
                        NoticeChoice(title: "Run once with \(other.email)",
                                     detail: "This repo keeps its own login for later runs",
                                     icon: "person.crop.circle", primary: true) {
                            // A one-off, like `claude as personal`: the session uses it at launch only (#32).
                            session.accountOverride = other.dir
                            rerun()
                        }
                    }
                    NoticeChoice(title: "Run again", icon: "arrow.clockwise", primary: !notice.refused) { rerun() }
                    NoticeChoice(title: "Show this repo's login file", detail: ".claude-account, or none for your personal login", icon: "doc") {
                        revealAccountFile()
                    }
                }
                .padding(.horizontal, 24)
                Spacer(minLength: 0)
            } else if let img = walkthrough.latestImage {
                Spacer(minLength: 0)
                HStack(alignment: .center, spacing: 18) {
                    DeviceShot(image: img, height: 390)
                    if let f = calloutFinding {
                        StageCallout(kind: f.severity == .high ? "Must fix" : "Worth fixing", title: f.title, detail: f.detail)
                    }
                }
                Spacer(minLength: 0)
                if !shotItems.isEmpty { ShotStrip(items: shotItems) }
            } else if session.isRunning {
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text("Waiting for the first capture").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(hex: 0xF1F2F4))
                    Text("Screens show here as Drift opens them.").font(.system(size: 12)).foregroundStyle(W2.stageText)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                setupCard
                Spacer(minLength: 0)
            }
        }
    }

    private var stageTitle: String {
        if failureNotice != nil { return "Nothing ran" }
        if session.isRunning {
            let size = walkthrough.latestImage?.size ?? .zero
            return size.width > size.height ? "Live in the browser" : "Live on the simulator"
        }
        return walkthrough.latestImage == nil ? "Run options" : "Last capture"
    }

    private var stageTrailing: String? {
        guard failureNotice == nil, let screen = walkthrough.latestSession?.currentEvent?.screen, !screen.isEmpty else { return nil }
        return visualShots.isEmpty ? screen : "\(screen) · \(visualShots.count) captured"
    }

    private var calloutFinding: Finding? {
        if let id = selectedFinding, let f = findings.first(where: { $0.id == id }) { return f }
        return findings.last
    }

    private var shotItems: [ShotItem] {
        let shots = Array(visualShots.suffix(8))
        return shots.enumerated().map { i, a in
            var label = a.label.isEmpty ? ((a.path as NSString).lastPathComponent as NSString).deletingPathExtension : a.label
            for prefix in ["web-", "ios-"] where label.hasPrefix(prefix) { label.removeFirst(prefix.count) }
            let hits = problems.filter { !$0.screenshotLabel.isEmpty && ($0.screenshotLabel == a.label || a.path.hasSuffix($0.screenshotLabel)) }
            let result: ShotItem.Result = hits.contains { $0.status == "failed" } ? .fail : (hits.isEmpty ? .ok : .issue)
            return ShotItem(id: a.path, path: a.path, label: label, result: result, current: i == shots.count - 1)
        }
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Check \(projectName)").font(.system(size: 15, weight: .semibold)).foregroundStyle(W2.ink)
            Text("Drift builds the app, opens each screen and compares it with the design.")
                .font(.system(size: 12.5)).foregroundStyle(W2.text).fixedSize(horizontal: false, vertical: true)
            Picker("Platform", selection: $pluginPlatform) {
                ForEach(DriftPluginPlatform.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            HStack(spacing: 14) {
                Toggle("Use a running server", isOn: $attachToServer).toggleStyle(.checkbox)
                Toggle("Record video", isOn: $recordVideo).toggleStyle(.checkbox).disabled(pluginPlatform == .react)
            }
            .font(.system(size: 12)).foregroundStyle(W2.text)
            TextField("http://127.0.0.1:3000", text: $webURL)
                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                .disabled(pluginPlatform == .ios)
            HStack {
                Spacer()
                if pluginRunner.state.isRunning {
                    Button { pluginRunner.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(W2ButtonStyle())
                } else {
                    Button { startPluginRunner() } label: { Label("Run check", systemImage: "play.fill") }
                        .buttonStyle(W2ButtonStyle(dark: true))
                        .disabled(projectDirectory == nil)
                }
            }
            pluginRunnerStatus
        }
        .padding(20)
        .frame(width: 420)
        .background(RoundedRectangle(cornerRadius: 16).fill(W2.card).shadow(color: .black.opacity(0.5), radius: 24, y: 16))
        .environment(\.colorScheme, .light)
    }

    // MARK: Failure

    struct FailureNotice {
        let title: String
        let message: String
        let raw: String?
        let refused: Bool
    }

    var failureNotice: FailureNotice? {
        guard session.status == .failed else { return nil }
        let tail = String(session.output.suffix(2000))
        let raw = (session.lastError ?? "") + "\n" + tail
        let lastLine = tail.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces)
        if raw.contains("disabled Claude subscription access") {
            return FailureNotice(
                title: "Your organization turned off Claude Code for subscription logins",
                message: "This repo runs on \(accountLabel), and its organization refused the run. Your other login is a subscription too.",
                raw: lastLine, refused: true)
        }
        if raw.contains("Not logged in") || raw.contains("/login") {
            return FailureNotice(title: "Claude isn't signed in",
                                 message: "Drift's account \(accountLabel) has no Claude login. Sign in with `claude auth login` for that account, then run again.",
                                 raw: lastLine, refused: false)
        }
        if raw.contains("2.1.280 or newer") {
            return FailureNotice(title: "The Claude CLI is too old for this model",
                                 message: "Update Claude Code, then run again.", raw: lastLine, refused: false)
        }
        return FailureNotice(title: "Claude stopped before the check finished",
                             message: session.lastError ?? "It exited without saying why. The raw output below has the details.",
                             raw: lastLine, refused: false)
    }

    /// Shows the .claude-account file that sets this repo's login, or the repo folder when it has none.
    private func revealAccountFile() {
        var dir = projectDirectory?.standardizedFileURL
        while let d = dir, d.path != "/" {
            let f = d.appendingPathComponent(".claude-account")
            if FileManager.default.fileExists(atPath: f.path) {
                NSWorkspace.shared.activateFileViewerSelecting([f]); return
            }
            dir = d.deletingLastPathComponent()
        }
        if let p = projectDirectory { NSWorkspace.shared.activateFileViewerSelecting([p]) }
    }

    private func rerun() {
        guard let dir = projectDirectory else { return }
        let command = session.command.isEmpty ? "/drift-check" : session.command
        DriftSessionWindowManager.shared.start(slashCommand: command, projectDirectory: dir)
    }
}

