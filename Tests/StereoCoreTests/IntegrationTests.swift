import Testing
import XCTest
import CryptoKit
@testable import StereoCore

private final class StatsRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stats: [ProcessingStats] = []
    private var phases: [ProcessingPhase] = []
    func append(_ value: ProcessingStats) { lock.lock(); defer { lock.unlock() }; stats.append(value) }
    func append(_ value: ProcessingPhase) { lock.lock(); defer { lock.unlock() }; phases.append(value) }
    func result() -> ([ProcessingStats], [ProcessingPhase]) { lock.lock(); defer { lock.unlock() }; return (stats, phases) }
}

final class IntegrationTests: XCTestCase {
    var root: URL!
    var tools: ToolPaths!
    var engine: CleanupEngine!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("stereo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        guard let found = ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]) else {
            throw XCTSkip("Install FFmpeg/ffprobe or set STEREO_TEST_TOOLS to run real-media tests.")
        }
        tools = found; engine = CleanupEngine(tools: found)
    }
    override func tearDownWithError() throws { if let root { try FileManager.default.removeItem(at: root) } }
    func run(_ args: [String]) throws -> ProcessResult {
        let r = try ProcessRunner.run(tools.ffmpeg, args, token: CancellationToken())
        guard r.status == 0 else { throw CleanupError.message(r.stderr) }
        return r
    }
    func generate(_ name: String, codec: String = "aac", channels: Int = 2, rate: Int = 48000) throws -> URL {
        let url = root.appendingPathComponent(name)
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=\(rate):duration=1", "-map", "0:v", "-map", "1:a",
                     "-c:v", "mpeg4", "-c:a", codec, "-ac", String(channels), "-strict", "-2", url.path])
        return url
    }
    func candidate(_ url: URL) throws -> MediaCandidate {
        MediaCandidate(url: url, probe: try engine.probe(url, token: CancellationToken()), stamp: try FileStamp.read(url))
    }
    func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 4 * 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().description
    }

    /// Simulate the specific first-pass FFmpeg failure, then use the real
    /// installed FFmpeg for retries and stream hashing.
    func retryEngine(firstError: String = "[vost#0:0/copy @ 0x123] Non-monotonic DTS; previous: 1180, current: 1120; Error submitting a packet to the muxer: Invalid argument",
                     retryError: String? = nil) throws -> CleanupEngine {
        let dir = root.appendingPathComponent("shim-tools-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let body = """
        #!/bin/sh
        for stefi_arg do
            if [ "$stefi_arg" = '-xerror' ]; then
                printf '%s\\n' \(quote(firstError)) >&2
                exit 234
            fi
        done
        \(retryError.map { "printf '%s\\n' " + quote($0) + " >&2" } ?? "")
        exec \(quote(tools.ffmpeg.path)) "$@"
        """
        let ffmpeg = dir.appendingPathComponent("ffmpeg")
        try body.write(to: ffmpeg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ffmpeg.path)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("ffprobe"), withDestinationURL: tools.ffprobe)
        return CleanupEngine(tools: ToolPaths(directory: dir))
    }
    func packetHash(_ url: URL, stream: String) throws -> Data {
        try run(["-v", "error", "-i", url.path, "-map", stream, "-c", "copy", "-f", "hash", "-hash", "sha256", "-"]).stdout
    }

    func testScanIsNonrecursiveAndExcludesReadyFiles() throws {
        _ = try generate("ready.MP4")
        _ = try generate("Dolby's movie.mkv", codec: "ac3", channels: 6)
        let sub = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Dolby's movie.mkv"), to: sub.appendingPathComponent("hidden.mkv"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.mkv"), withDestinationURL: root.appendingPathComponent("Dolby's movie.mkv"))
        let result = try engine.scan(root, token: CancellationToken())
        XCTAssertEqual(result.inspected, 2)
        XCTAssertEqual(result.ready, 1)
        XCTAssertEqual(result.candidates.map { $0.url.lastPathComponent }, ["Dolby's movie.mkv"])
    }

    func testSingleMonoFilesAreExcludedAndUntouched() throws {
        var originals: [(URL, String)] = []
        for codec in ["aac", "mp3", "flac"] {
            let source = try generate("Mono \(codec).mkv", codec: codec, channels: 1)
            originals.append((source, try digest(source)))
        }
        let result = try engine.scan(root, token: CancellationToken())
        XCTAssertEqual(result.inspected, 3)
        XCTAssertEqual(result.ready, 3)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertTrue(result.warnings.isEmpty)
        for (source, before) in originals {
            XCTAssertEqual(try digest(source), before)
            XCTAssertFalse(FileSafety.exists(AudioPolicy.outputURL(source)))
        }
    }

    func testCompatibleDefaultMonoIsCopiedAndDolbyMonoIsEncoded() throws {
        let sub = root.appendingPathComponent("captions.srt")
        try "1\n00:00:00,000 --> 00:00:00,800\nMono preservation\n".write(to: sub, atomically: true, encoding: .utf8)
        for codec in ["aac", "ac3"] {
            let source = root.appendingPathComponent("Mono plus surround \(codec).mkv")
            let rate = codec == "ac3" ? 48000 : 44100
            _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                         "-f", "lavfi", "-i", "anoisesrc=sample_rate=\(rate):duration=1", "-i", sub.path,
                         "-map", "0:v", "-map", "1:a", "-map", "1:a", "-map", "2:s",
                         "-c:v", "mpeg4", "-c:s", "srt", "-c:a:0", "ac3", "-ac:a:0", "6",
                         "-c:a:1", codec, "-ac:a:1", "1", "-disposition:a:0", "0", "-disposition:a:1", "default", source.path])
            let before = try digest(source)
            let c = try candidate(source)
            XCTAssertEqual(c.selected.index, 2)
            XCTAssertFalse(c.warning)
            let output = try engine.convert(c, allowMKV: false, token: CancellationToken())
            let p = try engine.probe(output, token: CancellationToken())
            XCTAssertEqual(p.audio.count, 1)
            XCTAssertEqual(p.audio.first?.channels, codec == "ac3" ? 2 : 1)
            XCTAssertEqual(p.audio.first?.codec, "aac")
            XCTAssertEqual(p.audio.first?.rate, rate)
            XCTAssertFalse(AudioPolicy.needsCleanup(p))
            if codec == "aac" {
                XCTAssertEqual(try packetHash(source, stream: "0:a:1"), try packetHash(output, stream: "0:a:0"))
            }
            XCTAssertEqual(try packetHash(source, stream: "0:v:0"), try packetHash(output, stream: "0:v:0"))
            XCTAssertEqual(try packetHash(source, stream: "0:s:0"), try packetHash(output, stream: "0:s:0"))
            XCTAssertEqual(try digest(source), before)
        }
    }

    func testDTSStereoActuallyBecomesAACAt44100AndOriginalNeverChanges() throws {
        let source = try generate("DTS stereo.mkv", codec: "dca", rate: 44100)
        let before = try digest(source)
        let output = try engine.convert(try candidate(source), allowMKV: false, token: CancellationToken())
        let probe = try engine.probe(output, token: CancellationToken())
        XCTAssertEqual(probe.audio.count, 1)
        XCTAssertEqual(probe.audio.first?.codec, "aac")
        XCTAssertEqual(probe.audio.first?.channels, 2)
        XCTAssertEqual(probe.audio.first?.rate, 44100)
        XCTAssertEqual(try packetHash(source, stream: "0:v:0"), try packetHash(output, stream: "0:v:0"))
        XCTAssertEqual(try digest(source), before)
        let outputBefore = try digest(output)
        XCTAssertThrowsError(try engine.convert(try candidate(source), allowMKV: false, token: CancellationToken()))
        XCTAssertEqual(try digest(output), outputBefore)
    }

    func testRealFFmpegPublishesStatisticsAndVerificationPhases() throws {
        let source = try generate("progress.mkv", codec: "ac3", channels: 6)
        let recorder = StatsRecorder()
        _ = try engine.convert(try candidate(source), allowMKV: false, token: CancellationToken(),
                               statistics: { recorder.append($0) }, phase: { recorder.append($0) })
        let (stats, phases) = recorder.result()
        XCTAssertFalse(stats.isEmpty)
        XCTAssertTrue(try XCTUnwrap(stats.last).ended)
        XCTAssertGreaterThan(try XCTUnwrap(stats.last?.seconds), 0)
        XCTAssertGreaterThan(try XCTUnwrap(stats.last?.bytes), 0)
        XCTAssertEqual(phases, [.processing, .verifying, .publishing])
    }

    func testCopyKeepsAACSubtitlesAttachmentAndChapters() throws {
        let source = root.appendingPathComponent("DTS and AAC.mkv")
        let sub = root.appendingPathComponent("captions.srt")
        let meta = root.appendingPathComponent("chapters.ffmeta")
        let attachment = root.appendingPathComponent("notes.txt")
        try "1\n00:00:00,000 --> 00:00:00,800\nSubtitle test\n".write(to: sub, atomically: true, encoding: .utf8)
        try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=1000\ntitle=Chapter One\n".write(to: meta, atomically: true, encoding: .utf8)
        try "attachment test".write(to: attachment, atomically: true, encoding: .utf8)
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=48000:duration=1", "-i", sub.path, "-i", meta.path,
                     "-map", "0:v", "-map", "1:a", "-map", "1:a", "-map", "2:s", "-map", "2:s",
                     "-map_metadata", "3", "-map_chapters", "3", "-c:v", "mpeg4", "-c:a:0", "dca", "-strict", "-2",
                     "-c:a:1", "aac", "-ac", "2", "-c:s", "srt", "-disposition:a:0", "0", "-disposition:a:1", "default",
                     "-attach", attachment.path, "-metadata:s:t:0", "mimetype=text/plain", source.path])
        let c = try candidate(source)
        XCTAssertEqual(c.selected.index, 2)
        let output = try engine.convert(c, allowMKV: false, token: CancellationToken())
        XCTAssertEqual(try packetHash(source, stream: "0:a:1"), try packetHash(output, stream: "0:a:0"))
        XCTAssertEqual(try packetHash(source, stream: "0:s:0"), try packetHash(output, stream: "0:s:0"))
        let p = try engine.probe(output, token: CancellationToken())
        XCTAssertEqual(p.streams.filter { $0.codec_type == "subtitle" }.count, 2)
        XCTAssertEqual(p.streams.filter { $0.codec_type == "attachment" }.count, 1)
        XCTAssertEqual(p.chapters?.count, 1)
    }

    func testWebMRequiresExplicitMKVApproval() throws {
        let source = root.appendingPathComponent("surround.webm")
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=48000:duration=1", "-map", "0:v", "-map", "1:a",
                     "-c:v", "libvpx-vp9", "-c:a", "libopus", "-ac", "6", source.path])
        let c = try candidate(source)
        XCTAssertThrowsError(try engine.convert(c, allowMKV: false, token: CancellationToken()))
        XCTAssertFalse(FileSafety.exists(c.outputURL))
        let output = try engine.convert(c, allowMKV: true, token: CancellationToken())
        XCTAssertEqual(output.lastPathComponent, "surround.st.mkv")
        XCTAssertEqual(try engine.probe(output, token: CancellationToken()).audio.first?.rate, 48000)
    }

    func testCancelDuringFFmpegRemovesOnlyOwnedTemporaryFiles() throws {
        let source = try generate("cancel.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source), before = try digest(source), token = CancellationToken()
        XCTAssertThrowsError(try engine.convert(c, allowMKV: false, token: token, log: { text in
            if text.contains("Input #0") { token.cancel() }
        }))
        XCTAssertFalse(FileSafety.exists(c.outputURL))
        XCTAssertEqual(try digest(source), before)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".stereo-cleanup-") })
    }

    func testExclusivePublishProtectsFilesAndDanglingSymlinks() throws {
        let tmp = root.appendingPathComponent("temp"), target = root.appendingPathComponent("target")
        try Data("new".utf8).write(to: tmp)
        try Data("existing".utf8).write(to: target)
        XCTAssertThrowsError(try FileSafety.publish(tmp, to: target))
        XCTAssertEqual(try String(contentsOf: target), "existing")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: root.appendingPathComponent("missing").path)
        XCTAssertTrue(FileSafety.exists(link))
        XCTAssertThrowsError(try FileSafety.publish(tmp, to: link))
        let fresh = root.appendingPathComponent("fresh")
        try FileSafety.publish(tmp, to: fresh)
        XCTAssertEqual(try String(contentsOf: fresh), "new")
    }

    func testSourceChangedSinceScanIsRefused() throws {
        let source = try generate("changed.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source)
        let handle = try FileHandle(forWritingTo: source)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([0])); try handle.close()
        XCTAssertThrowsError(try engine.convert(c, allowMKV: false, token: CancellationToken()))
        XCTAssertFalse(FileSafety.exists(c.outputURL))
    }

    func testVerifiedResultIsRetainedWhenPublicationFails() throws {
        let source = try generate("publication collision.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source)
        XCTAssertThrowsError(try engine.convert(c, allowMKV: false, token: CancellationToken(), phase: { phase in
            if phase == .publishing { try? Data("another writer".utf8).write(to: c.outputURL) }
        })) { error in
            XCTAssertTrue(error.localizedDescription.contains("Completed and verified file kept at:"))
        }
        XCTAssertEqual(try String(contentsOf: c.outputURL), "another writer")
        let scratch = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".stereo-cleanup-") }
        XCTAssertEqual(scratch.count, 1)
        let retained = try XCTUnwrap(scratch.first).appendingPathComponent("output.mkv")
        try CleanupEngine.validate(engine.probe(retained, token: CancellationToken()), against: c)
    }

    func testRealMediaOnMountedSMBShare() throws {
        guard let path = ProcessInfo.processInfo.environment["STEFI_SMB_TEST_ROOT"] else {
            throw XCTSkip("Set STEFI_SMB_TEST_ROOT for a real-media test on a mounted share")
        }
        let localRoot = root!
        let shareTest = URL(fileURLWithPath: path).appendingPathComponent(".stefi-media-test-\(UUID())")
        try FileManager.default.createDirectory(at: shareTest, withIntermediateDirectories: false)
        root = shareTest
        defer { root = localRoot; try? FileManager.default.removeItem(at: shareTest) }
        let source = try generate("DTS on SMB.mkv", codec: "dca", rate: 44100)
        let before = try digest(source)
        let c = try candidate(source)
        let output = try engine.convert(c, allowMKV: false, token: CancellationToken())
        let p = try engine.probe(output, token: CancellationToken())
        XCTAssertEqual(p.audio.count, 1)
        XCTAssertEqual(p.audio.first?.codec, "aac")
        XCTAssertEqual(p.audio.first?.channels, 2)
        XCTAssertEqual(p.audio.first?.rate, 44100)
        XCTAssertEqual(try digest(source), before)
        XCTAssertEqual(try packetHash(source, stream: "0:v:0"), try packetHash(output, stream: "0:v:0"))
        let resultBefore = try digest(output)
        XCTAssertThrowsError(try engine.convert(c, allowMKV: false, token: CancellationToken()))
        XCTAssertEqual(try digest(output), resultBefore)
        print("SMB real-media conversion, original hash, video copy and output collision protection: PASS")
    }

    func testTimestampRetryKeepsVideoAndSubtitlesAndConvertsAudio() throws {
        let sub = root.appendingPathComponent("timestamps.srt")
        try "1\n00:00:00,000 --> 00:00:00,800\nTimestamp test\n".write(to: sub, atomically: true, encoding: .utf8)
        let source = root.appendingPathComponent("timestamp test.mkv")
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=48000:duration=1", "-i", sub.path,
                     "-map", "0:v", "-map", "1:a", "-map", "2:s", "-c:v", "mpeg4", "-c:a", "ac3", "-ac", "6", "-c:s", "srt", source.path])
        let before = try digest(source), c = try candidate(source), recorder = StatsRecorder()
        let output = try retryEngine().convert(c, allowMKV: false, token: CancellationToken(), phase: { recorder.append($0) })
        let p = try engine.probe(output, token: CancellationToken())
        XCTAssertEqual(p.audio.first?.codec, "aac")
        XCTAssertEqual(p.audio.first?.rate, 48000)
        XCTAssertEqual(p.audio.first?.channels, 2)
        XCTAssertEqual(try packetHash(source, stream: "0:s:0"), try packetHash(output, stream: "0:s:0"))
        XCTAssertEqual(try packetHash(source, stream: "0:v:0"), try packetHash(output, stream: "0:v:0"))
        XCTAssertEqual(try digest(source), before)
        XCTAssertEqual(recorder.result().1, [.processing, .repairingTimestamps, .verifying, .publishing])
    }

    func testTimestampRetryAlsoPreservesCopiedStereoAudio() throws {
        let source = root.appendingPathComponent("two audio.mkv")
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=48000:duration=1", "-map", "0:v", "-map", "1:a", "-map", "1:a",
                     "-c:v", "mpeg4", "-c:a:0", "ac3", "-ac:a:0", "6", "-c:a:1", "aac", "-ac:a:1", "2", "-disposition:a:1", "default", "-disposition:a:0", "0", source.path])
        let c = try candidate(source)
        let output = try retryEngine().convert(c, allowMKV: false, token: CancellationToken())
        XCTAssertEqual(c.selected.index, 2)
        XCTAssertEqual(try packetHash(source, stream: "0:a:1"), try packetHash(output, stream: "0:a:0"))
    }

    func testTimestampRetryRejectsOtherErrorsEvenIfFFmpegExitsZero() throws {
        let source = try generate("retry errors.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source)
        let retry = try retryEngine(retryError: "[info] Stream mapping:\n[aist#0:1/ac3 @ 0x123] [error] Error decoding audio")
        XCTAssertThrowsError(try retry.convert(c, allowMKV: false, token: CancellationToken())) { error in
            XCTAssertTrue(error.localizedDescription.contains("another processing error"))
        }
        XCTAssertFalse(FileSafety.exists(c.outputURL))
    }

    func testPrematureEndBeforeRetryMappingRejectsSuccessfulExit() throws {
        let source = try generate("retry incomplete.mkv", codec: "ac3", channels: 6)
        let job = try candidate(source)
        let retry = try retryEngine(retryError: "[in#0/matroska,webm @ 0x123] [warning] File ended prematurely")
        XCTAssertThrowsError(try retry.convert(job, allowMKV: false, token: CancellationToken())) { error in
            XCTAssertTrue(error.localizedDescription.contains("incomplete input"))
        }
        XCTAssertFalse(FileSafety.exists(job.outputURL))
    }

    func testUnrelatedFFmpegFailureDoesNotTriggerTimestampRetry() throws {
        let source = try generate("do not retry.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source), recorder = StatsRecorder()
        let retry = try retryEngine(firstError: "[aist#0:1/ac3 @ 0x123] Error decoding audio: Invalid data found")
        XCTAssertThrowsError(try retry.convert(c, allowMKV: false, token: CancellationToken(), phase: { recorder.append($0) }))
        XCTAssertEqual(recorder.result().1, [.processing])
        XCTAssertFalse(FileSafety.exists(c.outputURL))
    }

    func testCancellationBeforeTimestampRetryIsRespected() throws {
        let source = try generate("cancel retry.mkv", codec: "ac3", channels: 6)
        let c = try candidate(source), token = CancellationToken()
        XCTAssertThrowsError(try retryEngine().convert(c, allowMKV: false, token: token, log: { line in
            if line.contains("Retrying once") { token.cancel() }
        }))
        XCTAssertFalse(FileSafety.exists(c.outputURL))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".stereo-cleanup-") })
    }

    func testCopiedStreamVerificationRejectsAChangedVideo() throws {
        let source = try generate("original video.mkv", codec: "ac3", channels: 6)
        let replacement = root.appendingPathComponent("different video.mkv")
        _ = try run(["-v", "error", "-f", "lavfi", "-i", "color=red:size=64x64:rate=2:duration=1",
                     "-f", "lavfi", "-i", "anoisesrc=sample_rate=48000:duration=1", "-map", "0:v", "-map", "1:a",
                     "-c:v", "mpeg4", "-c:a", "aac", "-ac", "2", replacement.path])
        XCTAssertThrowsError(try engine.verifyCopiedStreams(candidate(source), output: replacement, token: CancellationToken()))
    }

    func testActualTimestampFileEndToEnd() throws {
        guard let path = ProcessInfo.processInfo.environment["STEFI_TIMESTAMP_TEST_SOURCE"] else {
            throw XCTSkip("Set STEFI_TIMESTAMP_TEST_SOURCE for the full-file timestamp regression test")
        }
        let original = URL(fileURLWithPath: path)
        let originalHash = try digest(original)
        let source = root.appendingPathComponent("timestamp regression.mkv")
        try FileManager.default.copyItem(at: original, to: source)
        let c = try candidate(source), recorder = StatsRecorder()
        let output = try engine.convert(c, allowMKV: false, token: CancellationToken(), phase: {
            recorder.append($0); print("Full-file timestamp regression phase: \($0.rawValue)")
        })
        let p = try engine.probe(output, token: CancellationToken())
        XCTAssertTrue(recorder.result().1.contains(.repairingTimestamps))
        XCTAssertEqual(p.audio.count, 1)
        XCTAssertEqual(p.audio.first?.codec, "aac")
        XCTAssertEqual(p.audio.first?.channels, 2)
        XCTAssertEqual(p.audio.first?.rate, c.selected.rate)
        XCTAssertEqual(p.streams.filter { $0.codec_type == "subtitle" }.map(\.codec), c.probe.streams.filter { $0.codec_type == "subtitle" }.map(\.codec))
        XCTAssertLessThanOrEqual(abs(p.duration - c.probe.duration), 1)
        XCTAssertEqual(try digest(original), originalHash)
        XCTAssertEqual(try digest(source), originalHash)
        print("Full-file timestamp regression: duration \(p.duration), all copied video/subtitle hashes verified, original file unchanged")
    }
}


@Test(.enabled(if: ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]) != nil))
func commentaryDefaultDoesNotReplaceDolbyProgram() throws {
    let tools = try #require(ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]))
    let engine = CleanupEngine(tools: tools)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = CancellationToken()
    let source = root.appendingPathComponent("film.mkv")
    let result = try ProcessRunner.run(tools.ffmpeg, [
        "-v", "error", "-f", "lavfi", "-i", "color=size=64x64:duration=1",
        "-f", "lavfi", "-i", "sine=sample_rate=48000:duration=1",
        "-map", "0:v", "-map", "1:a", "-map", "1:a", "-c:v", "mpeg4",
        "-c:a:0", "ac3", "-ac:a:0", "6", "-disposition:a:0", "0",
        "-c:a:1", "aac", "-ac:a:1", "2", "-disposition:a:1", "default+comment",
        source.path
    ], token: token)
    try #require(result.status == 0, Comment(rawValue: result.stderr))
    let scan = try engine.scan(root, token: token)
    let job = try #require(scan.candidates.first)
    #expect(job.probe.programAudio.map(\.index) == [1])
    #expect(job.selected.codec == "ac3")
    let output = try engine.convert(job, allowMKV: false, token: token)
    let probe = try engine.probe(output, token: token)
    #expect(probe.audio.map(\.codec) == ["aac"])
    #expect(probe.audio.first?.channels == 2)
}

@Test(.enabled(if: ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]) != nil))
func stereoLimiterProtectsPeaksAndKeepsCenterLevel() throws {
    let tools = try #require(ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]))
    let engine = CleanupEngine(tools: tools)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = CancellationToken()
    let tone = "0.5*sin(2*PI*440*t)"
    for centerOnly in [true, false] {
        let source = root.appendingPathComponent("mix-\(centerOnly).mkv")
        let signal = centerOnly ? "0|0|\(tone)|0|0|0" : Array(repeating: tone, count: 6).joined(separator: "|")
        let result = try ProcessRunner.run(tools.ffmpeg, [
            "-v", "error", "-f", "lavfi", "-i", "color=size=64x64:duration=1",
            "-f", "lavfi", "-i", "aevalsrc=\(signal):s=48000:d=1:c=5.1",
            "-c:v", "mpeg4", "-c:a", "flac", source.path
        ], token: token)
        try #require(result.status == 0, Comment(rawValue: result.stderr))
        let job = try MediaCandidate(url: source, probe: engine.probe(source, token: token), stamp: FileStamp.read(source))
        let output = try engine.convert(job, allowMKV: false, token: token)
        let decoded = try ProcessRunner.run(tools.ffmpeg, [
            "-v", "error", "-i", output.path, "-map", "0:a:0", "-f", "f32le", "-"
        ], token: token)
        try #require(decoded.status == 0)
        let samples = decoded.stdout.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(abs(samples.count - 96_000) <= 2_048)
        for channel in 0...1 {
            let peak = stride(from: channel, to: samples.count, by: 2).map { abs(samples[$0]) }.max() ?? 0
            #expect((centerOnly ? 0.33...0.38 : 0.80...1.0).contains(Double(peak)))
        }
    }
}

@Test(.enabled(if: ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]) != nil))
func truncatedMatroskaIsNeverPublished() throws {
    let tools = try #require(ToolPaths.discover(custom: ProcessInfo.processInfo.environment["STEREO_TEST_TOOLS"]))
    let engine = CleanupEngine(tools: tools)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = CancellationToken()
    let source = root.appendingPathComponent("cut.mkv")
    let generated = try ProcessRunner.run(tools.ffmpeg, [
        "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=128x96:rate=24:duration=5",
        "-f", "lavfi", "-i", "sine=sample_rate=48000:duration=5",
        "-c:v", "mpeg4", "-c:a", "flac", "-ac", "6", "-cluster_time_limit", "250", source.path
    ], token: token)
    try #require(generated.status == 0, Comment(rawValue: generated.stderr))
    let bytes = try Data(contentsOf: source)
    let cut = bytes.prefix(bytes.count / 2)
    try cut.write(to: source)
    let job = try MediaCandidate(url: source, probe: engine.probe(source, token: token), stamp: FileStamp.read(source))
    #expect(throws: CleanupError.self) {
        try engine.convert(job, allowMKV: false, token: token)
    }
    #expect(try Data(contentsOf: source) == cut)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [source.lastPathComponent])
}
