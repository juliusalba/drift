import SwiftUI
import AppKit

// The Storage tab of DriftBar's menu (issue #28): what is using the disk, sorted by size,
// whether each item is safe to delete, and a Delete button that re-checks the item first.
// The measuring and deleting is done by drift.plugin/assistant/storage.py; this reads its
// JSON. References: Telegram Storage Usage (summary + bar + list), TIDE storage rows (one
// small action per row), Telegram's clear-cache sheet (say what is kept before deleting).

private typealias C = Theme.Colors
private typealias S = Theme.Spacing

// MARK: - Model

struct StorageItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var bytes: Int64
    var safety: String          // safe | check | yours
    var detail: String
    var paths: [String]
    var count: Int?
    var action: String?
}

struct StorageDisk: Codable, Equatable {
    var total: Int64
    var free: Int64
    var used: Int64
}

struct StorageScan: Codable, Equatable {
    var scanned_at: Int
    var disk: StorageDisk
    var items: [StorageItem]
    var safe_bytes: Int64
}

@MainActor
final class StorageStore: ObservableObject {
    static let shared = StorageStore()
    @Published private(set) var scan: StorageScan?
    @Published private(set) var free: Int64 = 0
    @Published private(set) var total: Int64 = 0
    @Published private(set) var deleting: Set<String> = []
    @Published var message: String?

    private let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cache/drift/assistant/storage.json")
    private var stamp: Date?
    private var timer: Timer?

    var isScanning: Bool {
        AssistantStore.shared.jobs.contains { $0.id == "drift-storage" && $0.status == .running }
    }

    func start() {
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // A missing or six-hour-old scan is redone when the tab opens.
        if scan == nil || Date().timeIntervalSince1970 - Double(scan?.scanned_at ?? 0) > 6 * 3600 {
            rescan()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        if let st = try? FileManager.default.attributesOfFileSystem(forPath: "/System/Volumes/Data") {
            free = (st[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            total = (st[.systemSize] as? NSNumber)?.int64Value ?? 0
        }
        let m = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
        guard m != stamp, let data = try? Data(contentsOf: file) else { return }
        stamp = m
        scan = try? JSONDecoder().decode(StorageScan.self, from: data)
    }

    func rescan() {
        guard !isScanning else { return }
        run(["scan"]) { _, _ in }
    }

    func delete(_ item: StorageItem) {
        deleting.insert(item.id)
        run(["delete", item.id]) { [weak self] ok, out in
            self?.deleting.remove(item.id)
            self?.message = out.isEmpty ? (ok ? "Deleted \(item.title)." : "Could not delete \(item.title).") : out
            self?.tick()
        }
    }

    func reveal(_ item: StorageItem) {
        let urls = item.paths.prefix(10).map { URL(fileURLWithPath: $0) }
        NSWorkspace.shared.activateFileViewerSelecting(Array(urls))
    }

    private func run(_ args: [String], done: @escaping (Bool, String) -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [AssistantStore.shared.assistantDir.appendingPathComponent("storage.py").path] + args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let last = out.split(separator: "\n").last.map(String.init) ?? ""
            Task { @MainActor in done(proc.terminationStatus == 0, last) }
        }
        do { try p.run() } catch { done(false, "Could not start storage.py: \(error.localizedDescription)") }
    }
}

// MARK: - View

struct StorageView: View {
    @ObservedObject var store: StorageStore
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var confirming: String?
    @State private var expanded: String?
    /// Debug captures only (`--storage-window <mode> confirm`): open the first safe row's confirmation.
    var confirmFirstSafe = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S.s4) {
                summary
                if let msg = store.message {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(C.textDim)
                        .padding(.horizontal, S.s1)
                }
                list
            }
            .padding(.horizontal, 14)
            .padding(.vertical, S.s3)
        }
        .onAppear {
            store.start()
            if confirmFirstSafe { confirming = store.scan?.items.first { $0.safety == "safe" }?.id }
        }
        .onDisappear { store.stop() }
    }

    // MARK: Summary

    private var summary: some View {
        let total = max(store.total, 1)
        let usedFrac = Double(total - store.free) / Double(total)
        let safe = store.scan?.safe_bytes ?? 0
        let safeFrac = min(Double(safe) / Double(total), usedFrac)
        return VStack(alignment: .leading, spacing: S.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Self.size(store.free)) free")
                    .font(.system(size: 22, weight: .semibold).monospacedDigit())
                    .foregroundStyle(store.free < 50_000_000_000 ? C.fail : C.text)
                Text("of \(Self.size(store.total))")
                    .font(.system(size: 12))
                    .foregroundStyle(C.textDim)
                Spacer()
                if store.isScanning {
                    ProgressView().controlSize(.small)
                    Text(assistant.jobs.first { $0.id == "drift-storage" }?.detail ?? "Measuring")
                        .font(.system(size: 11))
                        .foregroundStyle(C.textDim)
                        .lineLimit(1)
                } else {
                    Button { store.rescan() } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .help("Measure everything again (takes a few minutes)")
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(C.bgRaised)
                    Capsule().fill(C.textDim.opacity(0.55))
                        .frame(width: g.size.width * usedFrac)
                    Capsule().fill(C.pass)
                        .frame(width: g.size.width * safeFrac)
                        .offset(x: g.size.width * (usedFrac - safeFrac))
                }
            }
            .frame(height: 6)
            HStack(spacing: S.s3) {
                if safe > 0 {
                    legend(C.pass, "\(Self.size(safe)) safe to delete")
                }
                if let s = store.scan {
                    Text("Scanned \(Self.ago(s.scanned_at))")
                        .font(.system(size: 11))
                        .foregroundStyle(C.textMuted)
                }
            }
        }
        .padding(S.s3)
        .background(RoundedRectangle(cornerRadius: 10).fill(C.bgElevated))
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(C.textDim)
        }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        if let items = store.scan?.items, !items.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Divider().opacity(0.5).padding(.leading, S.s3) }
                    row(item)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(C.bgElevated))
        } else if store.scan != nil {
            Text("Nothing large to clean up.")
                .font(.system(size: 12))
                .foregroundStyle(C.textDim)
                .padding(.horizontal, S.s1)
        } else {
            Text("Measuring what is using the disk. The first scan takes a few minutes.")
                .font(.system(size: 12))
                .foregroundStyle(C.textDim)
                .padding(.horizontal, S.s1)
        }
    }

    private func row(_ item: StorageItem) -> some View {
        let open = confirming == item.id
        let busy = store.deleting.contains(item.id)
        let showDetail = open || expanded == item.id
        return VStack(alignment: .leading, spacing: S.s2) {
            HStack(alignment: .center, spacing: S.s3) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(C.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        badge(item.safety)
                        Text(Self.size(item.bytes))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(C.textDim)
                    }
                }
                Spacer(minLength: S.s2)
                if busy {
                    ProgressView().controlSize(.small)
                } else if item.safety == "yours" {
                    Button("Show") { store.reveal(item) }
                        .controlSize(.small)
                } else if !open {
                    Button("Delete") { withAnimation(.easeOut(duration: 0.15)) { confirming = item.id } }
                        .controlSize(.small)
                }
            }
            if showDetail {
                Text(item.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(C.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if open && !busy {
                HStack(spacing: S.s2) {
                    Button("Cancel") { withAnimation(.easeOut(duration: 0.15)) { confirming = nil } }
                        .controlSize(.small)
                    Spacer()
                    Button {
                        confirming = nil
                        store.delete(item)
                    } label: {
                        Text("Delete \(Self.size(item.bytes))").font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(C.fail)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, S.s3)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        // Click a row for what it is and what deleting it means; the button stays the one action.
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) { expanded = expanded == item.id ? nil : item.id }
        }
        .contextMenu {
            Button("Show in Finder") { store.reveal(item) }
        }
    }

    private func badge(_ safety: String) -> some View {
        let (label, color): (String, Color) = switch safety {
        case "safe": ("Safe", C.pass)
        case "check": ("Check first", C.warn)
        default: ("Yours", C.textDim)
        }
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    // MARK: Formatting

    /// Decimal units like Finder, rounded the way Finder shows them: 193 GB, 33.9 GB, 570 MB.
    static func size(_ bytes: Int64) -> String {
        let b = Double(bytes)
        if b >= 1e12 { return String(format: "%.1f TB", b / 1e12).replacingOccurrences(of: ".0 TB", with: " TB") }
        if b >= 1e11 { return String(format: "%.0f GB", b / 1e9) }
        if b >= 1e9 { return String(format: "%.1f GB", b / 1e9) }
        return String(format: "%.0f MB", b / 1e6)
    }

    static func ago(_ t: Int) -> String {
        let s = Int(Date().timeIntervalSince1970) - t
        if s < 90 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
}
