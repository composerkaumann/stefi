import Observation
import AppKit
import UniformTypeIdentifiers
import StereoCore

// SwiftUI may retain a control during removal. Its binding must outlive the list entry.
@Observable
final class MovieRow: Identifiable {
    init(candidate: MediaCandidate) {
        self.candidate = candidate
    }

    var candidate: MediaCandidate
    var checked = false
    var state = "Ready"
    var error: String?
    var output: URL?
    var timestampsCorrected = false
    var id: String { candidate.id }
}

@MainActor
@Observable
final class AppModel {
    var folder: URL?
    private(set) var addedFiles: [URL] = []
    @ObservationIgnored private var scannedPaths = Set<String>()
    @ObservationIgnored private var removedPaths = Set<String>()
    var hasInputs: Bool { folder != nil || !addedFiles.isEmpty }
    var rows: [MovieRow] = []
    var busy = false
    var scanning = false
    var cancelling = false
    var status = ""
    var fraction = 0.0
    var logText = ""
    var showLog = false
    var inspected = 0
    var alreadyReady = 0
    var showInstallHelp = false
    var installStatus = ""
    var statistics = ProcessingStats()
    var processingPhase: ProcessingPhase = .processing
    var currentDuration = 0.0
    var currentNumber = 0
    var totalJobs = 0
    var jobStarted: Date?
    var jobFinished: Date?
    var lastJobOutcome = ""
    var tools: ToolPaths? = ToolPaths.discover(custom: UserDefaults.standard.string(forKey: "ToolDirectory"))
    @ObservationIgnored private var token: CancellationToken?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var prompted = false
    @ObservationIgnored private var resumeAfterInstallation = false
    @ObservationIgnored var onIdle: (() -> Void)?

    var pending: [MovieRow] { rows.filter { $0.output == nil } }
    var selected: [MovieRow] { pending.filter(\.checked) }
    var copyCount: Int { pending.filter { AudioPolicy.canCopy($0.candidate.selected) }.count }

    func begin() {
        // Hosted Xcode unit tests must not present interactive folder/tool panels.
        guard NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !prompted else { return }
        prompted = true
        NSApp.activate()
        if tools == nil { missingToolsAlert() }
    }

    func missingToolsAlert() {
        let panel = NSAlert()
        panel.messageText = "FFmpeg is not installed"
        panel.informativeText = "SteFi needs ffmpeg and ffprobe installed on this Mac. View the Homebrew installation guide, including how to install Homebrew itself. Nothing will be installed automatically."
        panel.alertStyle = .warning
        panel.addButton(withTitle: "Installation Guide")
        panel.addButton(withTitle: "Later")
        if panel.runModal() == .alertFirstButtonReturn { showInstallHelp = true }
    }

    func checkTools() {
        tools = ToolPaths.discover(custom: UserDefaults.standard.string(forKey: "ToolDirectory"))
        guard tools != nil else {
            installStatus = "Not found yet. Complete the commands in Terminal, then check again."
            return
        }
        installStatus = "FFmpeg and ffprobe found."
        status = String(localized: "FFmpeg is ready. Open a folder or add files.")
        resumeAfterInstallation = true
        if showInstallHelp { showInstallHelp = false }
        else { installationDismissed() }
    }

    func installationDismissed() {
        guard resumeAfterInstallation else { return }
        resumeAfterInstallation = false
        if hasInputs { scan() }
    }

    func chooseFolder() {
        guard !busy else { return }
        guard tools != nil else { missingToolsAlert(); return }
        let panel = NSOpenPanel()
        panel.title = "Choose the folder containing your videos"
        panel.prompt = "Open Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url {
            scan(folder: url, files: [], appending: false)
        }
    }

    func chooseFiles() {
        guard !busy else { return }
        guard tools != nil else { missingToolsAlert(); return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add video files")
        panel.prompt = String(localized: "Add Files")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = AudioPolicy.videoExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = addedFiles.last?.deletingLastPathComponent() ?? folder
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        scan(folder: nil, files: urls, appending: true)
    }

    func chooseTools() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a folder containing ffmpeg and ffprobe"
        panel.message = "Both executables must be in this folder. Homebrew tools are normally in /opt/homebrew/bin."
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            let candidate = ToolPaths(directory: url)
            if candidate.available {
                UserDefaults.standard.set(url.path, forKey: "ToolDirectory")
                tools = candidate
                if hasInputs { scan() }
            } else { alert("FFmpeg tools not found", "This folder must contain executable files named ffmpeg and ffprobe.") }
        }
    }

    func scan() {
        guard hasInputs else { return }
        scan(folder: folder, files: addedFiles, appending: false, rescan: true)
    }

    private func scan(folder directory: URL?, files: [URL], appending: Bool, rescan: Bool = false) {
        guard !busy else { return }
        let excluded = appending ? scannedPaths : (rescan ? removedPaths : [])
        guard let tools else {
            status = "FFmpeg and ffprobe are missing. Open the installation guide."
            missingToolsAlert()
            return
        }
        fraction = 0
        jobStarted = nil; jobFinished = nil
        busy = true; scanning = true; cancelling = false
        status = String(localized: "Scanning videos…")
        let cancellation = CancellationToken()
        token = cancellation
        let engine = CleanupEngine(tools: tools)
        activeTask = Task { [self] in
            do {
                // Only the most recent scan position matters if the UI is busy.
                let (updates, sender) = AsyncStream<(String, Int, Int)>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let worker = Task.detached(priority: .userInitiated) {
                    defer { sender.finish() }
                    return try engine.scan(folder: directory, additionalFiles: files, excluding: excluded, token: cancellation) { name, current, total in
                        sender.yield((name, current, total))
                    }
                }
                for await (name, current, total) in updates {
                    guard !cancellation.isCancelled else { continue }
                    status = "Scanning \(current)/\(total): \(name)"
                    fraction = Double(current) / Double(max(1, total))
                }
                let result = try await worker.value
                try cancellation.check()
                if appending {
                    guard !result.files.isEmpty else {
                        status = String(localized: "No new supported video files to add.")
                        finish()
                        return
                    }
                    addedFiles += result.files
                } else {
                    if !rescan { removedPaths.removeAll() }
                    folder = directory
                    addedFiles = files
                    rows = []
                    inspected = 0
                    alreadyReady = 0
                    scannedPaths.removeAll()
                    logText = ""
                    showLog = false
                }
                let imported = result.files.map { $0.standardizedFileURL.path }
                scannedPaths.formUnion(imported)
                removedPaths.subtract(imported)
                rows += result.candidates.map { MovieRow(candidate: $0) }
                inspected += result.inspected
                alreadyReady += result.ready
                status = String(localized: "\(pending.count) need cleanup · \(alreadyReady) already compatible")
                if !result.warnings.isEmpty {
                    appendLog(result.warnings.joined(separator: "\n") + "\n")
                    status += " · \(result.warnings.count) unreadable / no-audio files (see log)"
                    showLog = true
                }
            } catch {
                status = error.localizedDescription
                appendLog(status + "\n")
            }
            finish()
        }
    }

    func removeFromList(_ id: MovieRow.ID) {
        guard !busy, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let path = rows.remove(at: index).candidate.url.standardizedFileURL.path
        addedFiles.removeAll { $0.standardizedFileURL.path == path }
        scannedPaths.remove(path)
        // A rescan enumerates the folder again. Explicit imports can restore excluded files.
        if folder != nil { removedPaths.insert(path) }
        inspected = max(0, inspected - 1)
        if rows.isEmpty {
            clearAll()
        } else {
            status = String(localized: "\(pending.count) need cleanup · \(alreadyReady) already compatible")
        }
    }

    func clearAll() {
        guard !busy else { return }
        rows.removeAll()
        folder = nil
        addedFiles.removeAll()
        scannedPaths.removeAll()
        removedPaths.removeAll()
        inspected = 0
        alreadyReady = 0
        fraction = 0
        jobStarted = nil
        jobFinished = nil
        status = ""
        showLog = false
    }

    func selectAll(_ value: Bool) {
        for row in rows where row.output == nil { row.checked = value }
    }

    func run(all: Bool) {
        guard !busy, let tools else { return }
        let jobs = (all ? pending : selected).map(\.candidate)
        guard !jobs.isEmpty else { return }
        let cancellation = CancellationToken(), engine = CleanupEngine(tools: tools)
        token = cancellation; busy = true; scanning = false; cancelling = false; fraction = 0
        totalJobs = jobs.count
        activeTask = Task { [self] in
            var completed = 0, failed = 0
            // Prevent idle system sleep during an active conversion; closing the
            // laptop or manually sleeping the Mac can still suspend the work.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Converting selected video audio")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            for (position, job) in jobs.enumerated() {
                if cancellation.isCancelled { break }
                status = "\(position + 1)/\(jobs.count) · \(job.url.lastPathComponent)"
                currentNumber = position + 1; currentDuration = job.probe.duration
                statistics = ProcessingStats(); processingPhase = .processing
                jobStarted = Date(); jobFinished = nil
                lastJobOutcome = "Processing"
                if let index = rows.firstIndex(where: { $0.id == job.id }) { rows[index].timestampsCorrected = false }
                setState(job.id, "Processing…")
                do {
                    let output = try await convert(job, using: engine, token: cancellation,
                                                   position: position, count: jobs.count)
                    if let index = rows.firstIndex(where: { $0.id == job.id }) {
                        rows[index].output = output; rows[index].state = "Created & verified"
                        rows[index].checked = false; rows[index].error = nil
                    }
                    completed += 1
                    lastJobOutcome = "Created & verified"
                } catch {
                    let text = error.localizedDescription
                    lastJobOutcome = cancellation.isCancelled ? "Cancelled" : "Skipped / failed"
                    setState(job.id, cancellation.isCancelled ? "Cancelled" : "Skipped / failed", error: text)
                    appendLog(text + "\n")
                    showLog = true
                    if cancellation.isCancelled { break }
                    failed += 1
                }
            }
            if cancellation.isCancelled { status = "Stopped · \(completed) created. Originals untouched." }
            else { fraction = 1; status = "Done · \(completed) created · \(failed) skipped / failed" }
            finish()
        }
    }

    private enum JobUpdate: Sendable {
        case progress(Double)
        case statistics(ProcessingStats)
        case phase(ProcessingPhase)
        case log(String)
    }

    private func convert(_ job: MediaCandidate, using engine: CleanupEngine, token: CancellationToken,
                         position: Int, count: Int) async throws -> URL {
        // Drain callbacks before applying the result, including when conversion throws.
        let (updates, sender) = AsyncStream<JobUpdate>.makeStream()
        let worker = Task.detached(priority: .userInitiated) {
            defer { sender.finish() }
            return try engine.convert(job, allowMKV: true, token: token,
                progress: { sender.yield(.progress($0)) },
                statistics: { sender.yield(.statistics($0)) },
                phase: { sender.yield(.phase($0)) },
                log: { sender.yield(.log($0)) })
        }
        for await update in updates {
            switch update {
            case .progress(let value):
                fraction = (Double(position) + value) / Double(count)
            case .statistics(let stats):
                statistics = stats
            case .phase(let phase):
                processingPhase = phase
                if phase == .repairingTimestamps, let index = rows.firstIndex(where: { $0.id == job.id }) {
                    rows[index].timestampsCorrected = true
                }
            case .log(let text):
                appendLog(text)
            }
        }
        return try await worker.value
    }

    func stop() { cancelling = true; status = "Stopping safely…"; token?.cancel() }
    private func finish() {
        if jobStarted != nil { jobFinished = Date() }
        busy = false; scanning = false; cancelling = false; token = nil; activeTask = nil
        let action = onIdle; onIdle = nil; action?()
    }
    private func setState(_ id: String, _ value: String, error: String? = nil) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = value; rows[index].error = error
    }
    func appendLog(_ value: String) {
        logText += value
        if logText.utf8.count > 120_000 && logText.count > 120_000 { logText = String(logText.suffix(100_000)) }
    }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func saveLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SteFi.log"
        if panel.runModal() == .OK, let url = panel.url {
            do { try logText.write(to: url, atomically: true, encoding: .utf8) }
            catch { alert("Could not save log", error.localizedDescription) }
        }
    }
    private func alert(_ title: String, _ message: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = message; a.runModal()
    }
}
