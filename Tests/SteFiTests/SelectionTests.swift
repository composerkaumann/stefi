import SwiftUI
import Observation
import Testing
import XCTest
import StereoCore
@testable import SteFi

final class SelectionTests: XCTestCase {
    private func candidate() throws -> MediaCandidate {
        let probe = try JSONDecoder().decode(MediaProbe.self, from: Data(#"{"streams":[{"index":0,"codec_type":"audio","codec_name":"dts","channels":2,"sample_rate":"48000"}]}"#.utf8))
        let url = URL(fileURLWithPath: #filePath)
        return MediaCandidate(url: url, probe: probe, stamp: try FileStamp.read(url))
    }

    func testRowsStartUnchecked() throws {
        XCTAssertFalse(MovieRow(candidate: try candidate()).checked)
    }

    func testExplicitSelectionAndClearing() async throws {
        let candidate = try candidate()
        await MainActor.run {
            let model = AppModel()
            model.rows = [MovieRow(candidate: candidate)]
            XCTAssertEqual(model.pending.count, 1)
            XCTAssertTrue(model.selected.isEmpty)
            model.selectAll(true)
            XCTAssertEqual(model.selected.count, 1)
            model.selectAll(false)
            XCTAssertTrue(model.selected.isEmpty)
            model.rows[0].checked = true
            model.rows[0].output = candidate.url
            XCTAssertTrue(model.selected.isEmpty, "Completed outputs cannot be selected for processing again")
        }
    }

    func testScanAndRescanClearSelection() async throws {
        guard let tools = ToolPaths.discover() else { throw XCTSkip("FFmpeg required for scan integration test") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stefi-selection-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try ProcessRunner.run(tools.ffmpeg, ["-v", "error", "-n", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=5.1", "-t", "0.2", "-c:a", "ac3", root.appendingPathComponent("movie.mkv").path], token: CancellationToken())
        XCTAssertEqual(result.status, 0, result.stderr)
        let model = await MainActor.run { AppModel() }
        await MainActor.run { model.folder = root; model.scan() }
        try await waitUntilIdle(model)
        await MainActor.run {
            XCTAssertEqual(model.rows.count, 1)
            XCTAssertTrue(model.selected.isEmpty)
            model.selectAll(true)
            XCTAssertEqual(model.selected.count, 1)
            model.scan()
        }
        try await waitUntilIdle(model)
        await MainActor.run {
            XCTAssertEqual(model.rows.count, 1)
            XCTAssertTrue(model.selected.isEmpty, "Rescan must not restore previous selections")
        }
    }

    func testSelectedAndAllStartImmediatelyIncludingMKVOutput() async throws {
        guard let tools = ToolPaths.discover() else { throw XCTSkip("FFmpeg required for processing integration test") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("stefi-start-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["1 Movie.mkv", "2 Movie.webm"]
        var sources: [URL] = []
        var originals: [Data] = []
        for name in names {
            let source = root.appendingPathComponent(name)
            let result = try ProcessRunner.run(tools.ffmpeg, ["-v", "error", "-n", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=5.1",
                "-t", "0.2", "-c:a", name.hasSuffix("webm") ? "libopus" : "ac3", source.path], token: CancellationToken())
            XCTAssertEqual(result.status, 0, result.stderr)
            sources.append(source); originals.append(try Data(contentsOf: source))
        }
        let model = await MainActor.run { AppModel() }
        await MainActor.run { model.folder = root; model.scan() }
        try await waitUntilIdle(model)
        await MainActor.run {
            XCTAssertEqual(model.rows.count, 2)
            model.rows[0].checked = true
            model.run(all: false)
            XCTAssertTrue(model.busy, "Process Selected starts directly without a confirmation panel")
        }
        try await waitUntilIdle(model)
        let firstOutput = root.appendingPathComponent("1 Movie.st.mkv")
        let firstBytes = try Data(contentsOf: firstOutput)
        await MainActor.run {
            XCTAssertNotNil(model.rows[0].output)
            XCTAssertNil(model.rows[1].output, "Unselected files must not be processed by Process Selected")
            XCTAssertTrue(model.selected.isEmpty)
            XCTAssertTrue(model.rows[1].candidate.requiresMKV)
            model.run(all: true)
            XCTAssertTrue(model.busy, "Process All also starts directly, including automatic .st.mkv output")
        }
        try await waitUntilIdle(model)
        await MainActor.run {
            XCTAssertTrue(model.rows.allSatisfy { $0.output != nil && $0.error == nil })
            model.run(all: false)
            XCTAssertFalse(model.busy, "An empty selection still does nothing")
        }
        XCTAssertTrue(FileSafety.exists(root.appendingPathComponent("2 Movie.st.mkv")))
        XCTAssertEqual(try Data(contentsOf: firstOutput), firstBytes, "Completed output is not processed again")
        for (index, source) in sources.enumerated() { XCTAssertEqual(try Data(contentsOf: source), originals[index]) }
    }

    private func waitUntilIdle(_ model: AppModel) async throws {
        for _ in 0..<100 {
            if await MainActor.run(body: { !model.busy }) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        await MainActor.run { model.stop() }
        XCTFail("Scan timed out")
    }
}

@Test @MainActor
func processingUpdatesDoNotInvalidateMovieRows() {
    let model = AppModel()
    withObservationTracking {
        _ = model.rows
        _ = model.selected
    } onChange: {
        Issue.record("An unrelated processing update invalidated the movie list")
    }
    model.statistics = ProcessingStats(frame: 42)
    model.fraction = 0.5
    model.appendLog("Progress")
    #expect(model.logText == "Progress")
}

@Test @MainActor
func emptyScanFinishesBeforeIdleCallback() async throws {
    let model = AppModel()
    model.tools = ToolPaths(directory: FileManager.default.temporaryDirectory)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    model.folder = folder
    await withCheckedContinuation { continuation in
        model.onIdle = {
            #expect(!model.busy)
            #expect(!model.scanning)
            continuation.resume()
        }
        model.scan()
    }
    #expect(model.rows.isEmpty)
}

@Test(.enabled(if: ToolPaths.discover() != nil))
@MainActor func fileImportsAppendDeduplicateAndRescan() async throws {
    let tools = try #require(ToolPaths.discover())
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let nested = root.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("film.mkv")
    let second = nested.appendingPathComponent("film.mkv")
    let third = nested.appendingPathComponent("another.mkv")
    let result = try await Task.detached {
        try ProcessRunner.run(tools.ffmpeg, ["-v", "error", "-f", "lavfi", "-i",
            "anullsrc=r=48000:cl=5.1", "-t", "0.2", "-c:a", "ac3", first.path], token: CancellationToken())
    }.value
    try #require(result.status == 0)
    try FileManager.default.copyItem(at: first, to: second)
    try FileManager.default.copyItem(at: first, to: third)
    let model = AppModel()
    model.tools = tools
    func waitForScan() async throws {
        for _ in 0..<200 {
            if !model.busy { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        model.stop()
        Issue.record("Scan timed out")
    }
    #expect(!model.hasInputs)
    model.addFiles([second, second, third, nested])
    try await waitForScan()
    #expect(model.rows.map(\.id) == [second.path, third.path])
    model.selectAll(true)
    model.addFiles([third, first])
    try await waitForScan()
    #expect(model.selected.count == 2)
    #expect(model.inspected == 3)
    #expect(model.rows.map(\.id) == [second.path, third.path, first.path])
    model.scan()
    try await waitForScan()
    #expect(model.rows.count == 3)
    #expect(model.selected.isEmpty)
    let batch = AppModel()
    batch.tools = tools
    batch.folder = root
    await withCheckedContinuation { continuation in
        batch.onIdle = { continuation.resume() }
        batch.scan()
    }
    #expect(batch.rows.map { $0.candidate.url.standardizedFileURL } == [first.standardizedFileURL])
    await withCheckedContinuation { continuation in
        batch.onIdle = { continuation.resume() }
        batch.addFiles([first, second])
    }
    #expect(batch.rows.map { $0.candidate.url.standardizedFileURL } == [first.standardizedFileURL, second.standardizedFileURL])
    #expect(batch.inspected == 2)
    let original = try Data(contentsOf: first)
    let firstID = try #require(batch.rows.first?.id)
    batch.selectAll(true)
    batch.removeFromList(firstID)
    #expect(batch.selected.map(\.id) == [second.path])
    await withCheckedContinuation { continuation in
        batch.onIdle = { continuation.resume() }
        batch.scan()
        batch.clearAll()
        batch.removeFromList(second.path)
        #expect(batch.hasInputs && batch.rows.count == 1)
    }
    #expect(batch.rows.map(\.id) == [second.path])
    await withCheckedContinuation { continuation in
        batch.onIdle = { continuation.resume() }
        batch.addFiles([first])
    }
    #expect(batch.rows.count == 2)
    batch.clearAll()
    #expect(!batch.hasInputs && batch.rows.isEmpty && batch.inspected == 0)
    #expect(try Data(contentsOf: first) == original)
    #expect(try Data(contentsOf: second) == original)
    model.removeFromList(second.path)
    model.scan()
    try await waitForScan()
    #expect(model.rows.map(\.id) == [third.path, first.path])
    model.removeFromList(first.path)
    model.removeFromList(third.path)
    #expect(!model.hasInputs && model.rows.isEmpty)
}

@Test @MainActor
func clearingRenderedRowsLeavesAnInteractiveEmptyWindow() async throws {
    let model = AppModel()
    let url = URL(fileURLWithPath: #filePath)
    let stamp = try FileStamp.read(url)
    let json = #"{"streams":[{"index":1,"codec_type":"audio","codec_name":"ac3","channels":6},{"index":2,"codec_type":"audio","codec_name":"aac","channels":2}]}"#
    let probe = try JSONDecoder().decode(MediaProbe.self, from: Data(json.utf8))
    func row(_ name: String) -> MovieRow {
        MovieRow(candidate: MediaCandidate(url: url.appendingPathComponent(name), probe: probe, stamp: stamp))
    }
    model.tools = ToolPaths(directory: url)
    model.folder = url
    let first = row("first.mkv")
    let second = row("second.mkv")
    model.rows = [first, second]
    let host = NSHostingView(rootView: ContentView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    @Bindable var retained = first
    let check = $retained.checked
    let track = $retained.candidate.selectedIndex
    model.removeFromList(first.id)
    window.layoutIfNeeded()
    check.wrappedValue = true
    track.wrappedValue = 2
    #expect(!second.checked && second.candidate.selectedIndex == 1)
    model.clearAll()
    await Task.yield()
    window.layoutIfNeeded()
    #expect(check.wrappedValue && track.wrappedValue == 2)
    #expect(!model.hasInputs && model.rows.isEmpty && model.status.isEmpty)
    #expect(window.contentView === host)
    model.rows = [row("first.mkv")]
    window.layoutIfNeeded()
    #expect(model.selected.isEmpty)
    model.removeFromList(first.id)
    window.layoutIfNeeded()
    #expect(model.rows.isEmpty)
}
