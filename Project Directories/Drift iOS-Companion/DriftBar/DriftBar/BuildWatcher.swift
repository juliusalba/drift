import Foundation
import Combine

/// Watches DerivedData for Xcode build completions and drift-reports for new results.
final class BuildWatcher: ObservableObject {
    @Published var lastBuildTime: Date?
    @Published var lastReportTime: Date?

    private var derivedDataSource: DispatchSourceFileSystemObject?
    private var reportsSource: DispatchSourceFileSystemObject?
    private var derivedDataFD: Int32 = -1
    private var reportsFD: Int32 = -1

    private let onBuildCompleted: () -> Void
    private let onReportsChanged: () -> Void

    // Real debounce state: each FS event reschedules a single pending work
    // item, so the callback fires once, after activity actually settles —
    // the old `Thread.sleep(2)` fired mid-build, repeatedly, and blocked a
    // GCD utility thread for the duration.
    private let debounceQueue = DispatchQueue(label: "driftbar.buildwatcher.debounce")
    private var buildDebounce: DispatchWorkItem?
    private var reportsDebounce: DispatchWorkItem?

    init(onBuildCompleted: @escaping () -> Void, onReportsChanged: @escaping () -> Void) {
        self.onBuildCompleted = onBuildCompleted
        self.onReportsChanged = onReportsChanged
    }

    deinit {
        stop()
    }

    // MARK: - DerivedData Watching

    /// Modification date of the newest Xcode build log for the project at `path`: the
    /// DerivedData folders named after its .xcodeproj / .xcworkspace (or the folder itself).
    nonisolated static func newestBuildLog(forProject path: String) -> Date? {
        guard !path.isEmpty else { return nil }
        let fm = FileManager.default
        let top = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        var names = Set(top.filter { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
            .map { ($0 as NSString).deletingPathExtension })
        names.insert((path as NSString).lastPathComponent)
        let dd = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"
        let folders = ((try? fm.contentsOfDirectory(atPath: dd)) ?? [])
            .filter { f in names.contains { f.hasPrefix($0 + "-") } }
        var newest: Date?
        for f in folders {
            let logs = dd + "/" + f + "/Logs/Build"
            for log in (try? fm.contentsOfDirectory(atPath: logs)) ?? [] where log.hasSuffix(".xcactivitylog") {
                if let m = (try? fm.attributesOfItem(atPath: logs + "/" + log))?[.modificationDate] as? Date,
                   m > (newest ?? .distantPast) {
                    newest = m
                }
            }
        }
        return newest
    }

    func watchDerivedData() {
        let derivedData = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"

        guard FileManager.default.fileExists(atPath: derivedData) else { return }

        derivedDataFD = open(derivedData, O_EVTONLY)
        guard derivedDataFD >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: derivedDataFD,
            eventMask: [.write, .rename],
            queue: .global(qos: .utility)
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.debounceQueue.async {
                self.buildDebounce?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    DispatchQueue.main.async {
                        self?.lastBuildTime = Date()
                        self?.onBuildCompleted()
                    }
                }
                self.buildDebounce = work
                self.debounceQueue.asyncAfter(deadline: .now() + 2.0, execute: work)
            }
        }

        source.setCancelHandler { [weak self] in
            if let fd = self?.derivedDataFD, fd >= 0 {
                close(fd)
                self?.derivedDataFD = -1
            }
        }

        source.resume()
        derivedDataSource = source
    }

    // MARK: - Reports Directory Watching

    func watchReports(at path: String) {
        stopReportsWatch()

        let reportsPath = (path as NSString).appendingPathComponent("drift-reports")

        // Create directory if it doesn't exist
        try? FileManager.default.createDirectory(
            atPath: reportsPath,
            withIntermediateDirectories: true
        )

        reportsFD = open(reportsPath, O_EVTONLY)
        guard reportsFD >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: reportsFD,
            eventMask: [.write, .rename],
            queue: .global(qos: .utility)
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.debounceQueue.async {
                self.reportsDebounce?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    DispatchQueue.main.async {
                        self?.lastReportTime = Date()
                        self?.onReportsChanged()
                    }
                }
                self.reportsDebounce = work
                self.debounceQueue.asyncAfter(deadline: .now() + 1.0, execute: work)
            }
        }

        source.setCancelHandler { [weak self] in
            if let fd = self?.reportsFD, fd >= 0 {
                close(fd)
                self?.reportsFD = -1
            }
        }

        source.resume()
        reportsSource = source
    }

    // MARK: - Lifecycle

    private func stopReportsWatch() {
        reportsSource?.cancel()
        reportsSource = nil
    }

    func stop() {
        derivedDataSource?.cancel()
        derivedDataSource = nil
        stopReportsWatch()
    }
}
