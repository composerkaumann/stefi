import Testing
import XCTest
@testable import StereoCore

final class PolicyTests: XCTestCase {
    func testMissingToolsAndExternalDiscovery() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(ToolPaths.discover(searchDirectories: [folder.path]))
        let ffmpeg = folder.appendingPathComponent("ffmpeg")
        let ffprobe = folder.appendingPathComponent("ffprobe")
        try Data("test placeholder".utf8).write(to: ffmpeg)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ffmpeg.path)
        XCTAssertNil(ToolPaths.discover(searchDirectories: [folder.path]), "Both tools are required")
        try Data("test placeholder".utf8).write(to: ffprobe)
        XCTAssertNil(ToolPaths.discover(searchDirectories: [folder.path]), "Both tools must be executable")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ffprobe.path)
        XCTAssertEqual(ToolPaths.discover(searchDirectories: [folder.path])?.ffmpeg, ffmpeg)
        XCTAssertEqual(ToolPaths.discover(custom: folder.path, searchDirectories: [])?.ffprobe, ffprobe)
        XCTAssertNil(ToolPaths.discover(searchDirectories: []), "No fallback to bundled tools")
    }

    func stream(_ index: Int = 1, codec: String = "aac", channels: Int = 2, rate: String = "48000", isDefault: Bool = false, type: String = "audio") -> MediaStream {
        MediaStream(index: index, codec_type: type, codec_name: codec, channels: channels,
                    sample_rate: rate, tags: nil, disposition: ["default": isDefault ? 1 : 0])
    }
    func probe(_ streams: [MediaStream]) -> MediaProbe { MediaProbe(streams: streams, format: nil, chapters: []) }
    func candidate(_ streams: [MediaStream], name: String = "film.mkv") -> MediaCandidate {
        let p = probe(streams)
        return MediaCandidate(url: URL(fileURLWithPath: "/tmp/\(name)"), probe: p,
                              stamp: FileStamp(size: 0, modified: .distantPast, inode: 0))
    }

    func testAlreadyCleanAndNoAudioAreExcluded() {
        XCTAssertFalse(AudioPolicy.needsCleanup(probe([stream()])))
        XCTAssertFalse(AudioPolicy.needsCleanup(probe([])))
        XCTAssertFalse(AudioPolicy.needsCleanup(probe([stream(channels: 1)])))
        XCTAssertTrue(AudioPolicy.needsCleanup(probe([stream(channels: 6)])))
    }

    func testOnlyCompatibleMonoIsReady() {
        for codec in ["aac", "mp3", "flac", "pcm_s16le"] {
            XCTAssertFalse(AudioPolicy.needsCleanup(probe([stream(codec: codec, channels: 1)])), codec)
        }
    }

    func testMultipleMonoTracksStillRequireCleanupWithStableDefaultSelection() {
        XCTAssertEqual(AudioPolicy.preferred(probe([stream(5, channels: 1), stream(3, channels: 1)]))?.index, 3)
        let p = probe([stream(1, channels: 1), stream(2, codec: "ac3", channels: 1, isDefault: true)])
        XCTAssertTrue(AudioPolicy.needsCleanup(p))
        XCTAssertEqual(AudioPolicy.preferred(p)?.index, 2)
    }

    func testValidationDoesNotAcceptMonoBecomingStereoOrStereoBecomingMono() {
        let mono = stream(1, codec: "flac", channels: 1, isDefault: true)
        let c = candidate([mono, stream(2, codec: "dts", channels: 6)])
        XCTAssertNoThrow(try CleanupEngine.validate(probe([mono]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([stream(codec: "ac3")]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([stream(channels: 1)]), against: candidate([stream(), stream(2)])))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([stream(codec: "flac", channels: 1, rate: "44100")]), against: c))
    }

    func testAllDolbyAndDTSVariantsMustBeConvertedEvenAtTwoChannels() {
        for codec in AudioPolicy.excluded {
            let s = stream(codec: codec.uppercased())
            XCTAssertFalse(AudioPolicy.canCopy(s), codec)
            XCTAssertTrue(AudioPolicy.needsCleanup(probe([s])), codec)
        }
        XCTAssertFalse(AudioPolicy.canCopy(stream(codec: "unknown")))
    }

    func testDefaultStereoPreferredAndTieBreakIsStable() {
        XCTAssertEqual(AudioPolicy.preferred(probe([stream(2), stream(4, codec: "flac", isDefault: true)]))?.index, 4)
        XCTAssertEqual(AudioPolicy.preferred(probe([stream(7), stream(3)]))?.index, 3)
    }

    func testSourcePreferenceMatchesScript() {
        let a = stream(1, codec: "ac3", channels: 6, rate: "44100")
        let b = stream(2, codec: "dts", channels: 8, rate: "48000")
        XCTAssertEqual(AudioPolicy.preferred(probe([a, b]))?.index, 2)
        var defaultA = a; defaultA.disposition = ["default": 1]
        XCTAssertEqual(AudioPolicy.preferred(probe([defaultA, b]))?.index, 1)
    }

    func testPathsAndMKVConsent() {
        let c = candidate([stream(codec: "opus", channels: 6)], name: "Film's [test].WEBM")
        XCTAssertTrue(c.requiresMKV)
        XCTAssertEqual(c.outputURL.lastPathComponent, "Film's [test].st.mkv")
        let copy = candidate([stream(), stream(2)], name: "Film.MKV")
        XCTAssertFalse(copy.requiresMKV)
        XCTAssertEqual(copy.outputURL.lastPathComponent, "Film.st.MKV")
    }

    func testArgumentsKeepInputAsSingleArgumentAndPreserveRate() {
        let c = candidate([stream(codec: "dts", rate: "44100")], name: "Film's $(touch NOTHING).mkv")
        let args = CleanupEngine.arguments(for: c, temporary: URL(fileURLWithPath: "/tmp/output.mkv"))
        XCTAssertEqual(args[args.firstIndex(of: "-i")! + 1], c.url.path)
        XCTAssertEqual(args[args.firstIndex(of: "-ar:a:0")! + 1], "44100")
        XCTAssertEqual(args[args.firstIndex(of: "-b:a:0")! + 1], "320k")
        XCTAssertTrue(args.contains("0:1")); XCTAssertTrue(args.contains("0:s?"))
        XCTAssertTrue(args.contains("-n")); XCTAssertTrue(args.contains("-xerror"))
        XCTAssertFalse(args.contains("0:a?"))
        let copy = CleanupEngine.arguments(for: candidate([stream(), stream(2)]), temporary: URL(fileURLWithPath: "/tmp/out.mkv"))
        XCTAssertFalse(copy.contains("-ar:a:0"))
        XCTAssertEqual(copy[copy.firstIndex(of: "-c")! + 1], "copy")
    }

    func testTimestampRetryIsLimitedToCopiedVideoDTSErrors() {
        let video = "[vost#0:0/copy @ 0x123] Non-monotonic DTS; previous: 1180, current: 1120; Error submitting a packet to the muxer: Invalid argument"
        XCTAssertTrue(shouldRetry(status: 234, stderr: video))
        XCTAssertFalse(shouldRetry(status: 0, stderr: video))
        XCTAssertFalse(shouldRetry(status: 234, stderr: video.replacingOccurrences(of: "vost#", with: "aost#")))
        XCTAssertFalse(shouldRetry(status: 234, stderr: "Error muxing a packet: Invalid argument"))
        for unrelated in ["Error decoding audio", "Permission denied", "No space left on device", "Input/output error"] {
            XCTAssertFalse(shouldRetry(status: 234, stderr: video + "\n" + unrelated))
        }
    }

    func testTimestampRetryKeepsStreamMappingAndRejectsDecodedAudioErrors() {
        let c = candidate([stream(codec: "ac3", channels: 6, rate: "44100")])
        let args = CleanupEngine.arguments(for: c, temporary: URL(fileURLWithPath: "/tmp/out.mkv"), repairTimestamps: true)
        XCTAssertFalse(args.contains("-xerror"))
        XCTAssertEqual(args[args.firstIndex(of: "-max_error_rate")! + 1], "0")
        XCTAssertEqual(args[args.firstIndex(of: "-loglevel")! + 1], "level+info")
        XCTAssertEqual(args[args.firstIndex(of: "-c:v")! + 1], "copy")
        XCTAssertEqual(args[args.firstIndex(of: "-c:s")! + 1], "copy")
        XCTAssertEqual(args[args.firstIndex(of: "-ar:a:0")! + 1], "44100")
        XCTAssertTrue(args.contains("-n"))
        XCTAssertFalse(args.contains("-r"))
        XCTAssertFalse(args.contains("discardcorrupt"))
    }

    func testRetryDiagnosticsDistinguishProbeMessagesFromProcessingErrors() {
        let diagnostics = RetryDiagnostics()
        diagnostics.consume("[h264 @ 0x123] [error] mmco: unref short failure")
        XCTAssertNil(diagnostics.errorSummary)
        diagnostics.consume("[info] Stream mapping:")
        diagnostics.consume("[vost#0:0/copy @ 0x123] [warning] Non-monotonic DTS; changing to 1180")
        XCTAssertNil(diagnostics.errorSummary)
        diagnostics.consume("[aost#0:1/aac @ 0x123] [warning] Non-monotonic DTS; changing to 1180")
        XCTAssertTrue(diagnostics.errorSummary?.contains("aost#") == true)
        diagnostics.consume("[aist#0:1/ac3 @ 0x123] [error] Error decoding audio")
        XCTAssertTrue(diagnostics.errorSummary?.contains("Error decoding audio") == true)
    }

    func testValidationRejectsWrongAudioOrDroppedStreams() throws {
        let video = stream(0, codec: "h264", type: "video")
        let subtitle = stream(2, codec: "subrip", type: "subtitle")
        let c = candidate([video, stream(codec: "dts"), subtitle])
        XCTAssertNoThrow(try CleanupEngine.validate(probe([video, stream(), subtitle]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([video, stream(codec: "dts"), subtitle]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([video, stream(rate: "44100"), subtitle]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([video, stream(), stream(3), subtitle]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([video, stream()]), against: c))
        XCTAssertThrowsError(try CleanupEngine.validate(probe([stream(), subtitle]), against: c))
    }
}

private func shouldRetry(status: Int32, stderr: String) -> Bool {
    let policy = TimestampRepairPolicy()
    stderr.components(separatedBy: .newlines).forEach(policy.consume)
    return policy.shouldRetry(status: status)
}

@Test func earlyIOErrorPreventsRetryBeyondLogLimit() {
    let policy = TimestampRepairPolicy()
    policy.consume("Input/output error")
    let line = String(repeating: "x", count: 1024)
    for _ in 0..<513 { policy.consume(line) }
    policy.consume("[vost#0:0/copy] Non-monotonic DTS; previous: 20, current: 10")
    #expect(!policy.shouldRetry(status: 1))
}

@Test func mainAudioWinsOverCommentaryAndCopyableAlternatives() {
    let main = MediaStream(index: 1, codec_type: "audio", codec_name: "ac3", channels: 6,
                           sample_rate: "48000", disposition: ["default": 1])
    var other = MediaStream(index: 2, codec_type: "audio", codec_name: "aac", channels: 2,
                            sample_rate: "48000")
    func preferred(_ tracks: [MediaStream]) -> Int? {
        AudioPolicy.preferred(MediaProbe(streams: tracks))?.index
    }
    #expect(preferred([other, main]) == 1)
    other.disposition = ["default": 1, "comment": 1]
    #expect(preferred([other]) == nil)
    other.disposition = ["default": 1]
    other.tags = ["title": "Director’s COMMENTARY"]
    #expect(preferred([other]) == nil)
    var mono = main
    mono.channels = 1
    mono.disposition = nil
    #expect(preferred([other, mono]) == 1)
    other.tags = nil
    other.disposition = nil
    #expect(preferred([other, mono]) == 2)
    mono.disposition = ["default": 1]
    #expect(preferred([other, mono]) == 1)
}

@Test(arguments: Array(AudioPolicy.excluded) + ["unknown"])
func incompatibleMonoNeedsConversion(_ codec: String) {
    let mono = MediaStream(index: 1, codec_type: "audio", codec_name: codec, channels: 1, sample_rate: "48000")
    #expect(!AudioPolicy.canCopy(mono))
    #expect(AudioPolicy.needsCleanup(MediaProbe(streams: [mono])))
}

@Test func prematureEndBlocksTimestampRetryAndSuccess() {
    let policy = TimestampRepairPolicy()
    policy.consume("[vost#0:0/copy] Non-monotonic DTS; previous: 20, current: 10")
    policy.consume("[in#0/matroska,webm @ 0x123] [warning] File ended prematurely")
    #expect(!policy.shouldRetry(status: 1))
    #expect(throws: CleanupError.self) { try policy.checkCompleteness() }
}

@Test func validateVideoLengthIndependentlyOfRemovedAudio() throws {
    var video = MediaStream(index: 0, codec_type: "video", codec_name: "hevc", duration: "10")
    let audio = MediaStream(index: 1, codec_type: "audio", codec_name: "aac", channels: 2, sample_rate: "48000")
    let extra = MediaStream(index: 2, codec_type: "audio", codec_name: "aac", channels: 1, duration: "15")
    let input = MediaProbe(streams: [video, audio, extra], format: .init(duration: "15"))
    let job = MediaCandidate(url: URL(fileURLWithPath: "/film.mp4"), probe: input,
                             stamp: FileStamp(size: 1, modified: .distantPast, inode: 1))
    try CleanupEngine.validate(MediaProbe(streams: [video, audio], format: .init(duration: "10")), against: job)
    video.duration = "6"
    #expect(throws: CleanupError.self) {
        try CleanupEngine.validate(MediaProbe(streams: [video, audio], format: .init(duration: "10")), against: job)
    }
}
