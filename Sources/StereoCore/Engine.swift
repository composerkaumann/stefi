#if !arch(arm64)
#error("SteFi requires Apple Silicon.")
#endif

import Foundation

public struct ToolPaths: Sendable {
    public let ffmpeg: URL
    public let ffprobe: URL
    public init(directory: URL) {
        ffmpeg = directory.appendingPathComponent("ffmpeg")
        ffprobe = directory.appendingPathComponent("ffprobe")
    }
    public var available: Bool {
        FileManager.default.isExecutableFile(atPath: ffmpeg.path) && FileManager.default.isExecutableFile(atPath: ffprobe.path)
    }
    public static func discover(custom: String? = nil, searchDirectories: [String]? = nil) -> ToolPaths? {
        var dirs = [URL]()
        if let custom, !custom.isEmpty { dirs.append(URL(fileURLWithPath: custom)) }
        let defaults = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += (searchDirectories ?? defaults).filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        return dirs.map(ToolPaths.init(directory:)).first { $0.available }
    }
}

public struct ScanResult: Sendable {
    public var candidates: [MediaCandidate] = []
    public fileprivate(set) var files: [URL] = []
    public var inspected = 0
    public var ready = 0
    public var warnings: [String] = []
}

public struct CleanupEngine: Sendable {
    public let tools: ToolPaths
    public init(tools: ToolPaths) { self.tools = tools }

    public func probe(_ url: URL, token: CancellationToken) throws -> MediaProbe {
        let result = try ProcessRunner.run(tools.ffprobe, [
            "-v", "error", "-show_entries",
            "stream=index,codec_type,codec_name,channels,sample_rate,duration:stream_disposition=default,comment,original:stream_tags=language,title:format=duration:chapter=id",
            "-of", "json", url.path
        ], token: token)
        guard result.status == 0 else { throw CleanupError.message("Cannot read \(url.lastPathComponent): \(result.stderr)") }
        return try JSONDecoder().decode(MediaProbe.self, from: result.stdout)
    }

    public func scan(_ directory: URL, token: CancellationToken,
                     progress: @Sendable (String, Int, Int) -> Void = { _, _, _ in }) throws -> ScanResult {
        try scan(folder: directory, additionalFiles: [], token: token, progress: progress)
    }

    public func scan(folder: URL?, additionalFiles: [URL], excluding: Set<String> = [],
                     token: CancellationToken,
                     progress: @Sendable (String, Int, Int) -> Void = { _, _, _ in }) throws -> ScanResult {
        var inputs: [URL] = []
        if let folder {
            inputs = try FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        inputs += additionalFiles
        var seen = excluding
        var files: [URL] = []
        for url in inputs {
            try token.check()
            guard url.isFileURL, AudioPolicy.videoExtensions.contains(url.pathExtension.lowercased()),
                  seen.insert(url.standardizedFileURL.path).inserted,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            files.append(url)
        }
        var result = ScanResult()
        result.files = files
        for (index, url) in files.enumerated() {
            try token.check()
            progress(url.lastPathComponent, index + 1, files.count)
            do {
                let stamp = try FileStamp.read(url)
                let p = try probe(url, token: token)
                guard stamp == (try FileStamp.read(url)) else { throw CleanupError.message("File changed during scan: \(url.lastPathComponent)") }
                result.inspected += 1
                if p.audio.isEmpty { result.warnings.append("No audio: \(url.lastPathComponent)") }
                else if p.programAudio.isEmpty { result.warnings.append("Only commentary tracks: \(url.lastPathComponent)") }
                else if AudioPolicy.needsCleanup(p) { result.candidates.append(MediaCandidate(url: url, probe: p, stamp: stamp)) }
                else { result.ready += 1 }
            } catch {
                try token.check()
                result.warnings.append(error.localizedDescription)
            }
        }
        return result
    }

    public static func arguments(for candidate: MediaCandidate, temporary: URL, repairTimestamps: Bool = false) -> [String] {
        let stream = candidate.selected
        var args = ["-hide_banner", "-nostdin", "-n"]
        args += repairTimestamps ? ["-loglevel", "level+info", "-max_error_rate", "0"] : ["-xerror"]
        args += ["-progress", "pipe:1", "-stats_period", "0.5", "-nostats", "-i", candidate.url.path,
            "-map", "0:v?", "-map", "0:\(stream.index)", "-map", "0:s?", "-map", "0:d?", "-map", "0:t?",
            "-map_metadata", "0", "-map_chapters", "0"]
        if AudioPolicy.canCopy(stream) { args += ["-c", "copy"] }
        else {
            // Mix in floating point before limiting. Leave AAC headroom without
            // makeup gain and compensate for the limiter's lookahead delay.
            let mix = "aformat=sample_fmts=fltp:channel_layouts=stereo"
            let limiter = "alimiter=limit=0.85:level=0:latency=1"
            args += ["-filter:a:0", mix + "," + limiter,
                     "-c:v", "copy", "-c:s", "copy", "-c:d", "copy", "-c:t", "copy",
                     "-c:a:0", "aac", "-b:a:0", "320k", "-ac:a:0", "2", "-ar:a:0", String(stream.rate)]
        }
        args.append(temporary.path)
        return args
    }

    /// Timestamp repair must not change compressed video/subtitle packets or
    /// copied audio. Hash the complete mapped stream payloads, independent of PTS/DTS.
    func verifyCopiedStreams(_ candidate: MediaCandidate, output: URL, token: CancellationToken) throws {
        func hashes(_ url: URL, original: Bool) throws -> Data {
            var args = ["-v", "error", "-nostdin", "-i", url.path, "-map", "0:v?", "-map", "0:s?"]
            if AudioPolicy.canCopy(candidate.selected) {
                args += ["-map", original ? "0:\(candidate.selected.index)" : "0:a:0"]
            }
            args += ["-c", "copy", "-f", "streamhash", "-hash", "sha256", "pipe:1"]
            let result = try ProcessRunner.run(tools.ffmpeg, args, token: token)
            guard result.status == 0, !result.stdout.isEmpty else {
                throw CleanupError.message("Could not verify copied stream contents after timestamp correction.\n\(result.stderr.suffix(1500))")
            }
            return result.stdout
        }
        guard try hashes(candidate.url, original: true) == hashes(output, original: false) else {
            throw CleanupError.message("Validation failed: copied video, subtitle or audio contents changed during timestamp correction.")
        }
    }

    public static func validate(_ output: MediaProbe, against candidate: MediaCandidate) throws {
        guard output.audio.count == 1, let audio = output.audio.first, !audio.isCommentary, AudioPolicy.canCopy(audio) else {
            throw CleanupError.message("Validation failed: output must contain exactly one compatible mono or stereo stream.")
        }
        let original = candidate.selected
        let expected = AudioPolicy.canCopy(original) ? original.codec : "aac"
        let expectedChannels = AudioPolicy.canCopy(original) ? original.channels : 2
        guard audio.codec == expected, audio.rate == original.rate, audio.channels == expectedChannels else {
            throw CleanupError.message("Validation failed: audio codec, channel count or sample rate changed unexpectedly.")
        }
        for type in ["video", "subtitle", "attachment", "data"] {
            let before = candidate.probe.streams.filter { $0.codec_type == type }.map(\.codec)
            let after = output.streams.filter { $0.codec_type == type }.map(\.codec)
            guard before == after else { throw CleanupError.message("Validation failed: \(type) stream count or codecs changed.") }
        }
        // Container duration can legitimately shrink when a longer audio track is removed.
        let sourceVideo = candidate.probe.streams.filter { $0.codec_type == "video" }
        let outputVideo = output.streams.filter { $0.codec_type == "video" }
        for (source, saved) in zip(sourceVideo, outputVideo) {
            if let before = Double(source.duration ?? ""), let after = Double(saved.duration ?? ""),
               before > 0, after >= 0, before - after > 1 {
                throw CleanupError.message("Validation failed: a copied video stream is more than one second shorter.")
            }
        }
        guard (candidate.probe.chapters?.count ?? 0) == (output.chapters?.count ?? 0) else {
            throw CleanupError.message("Validation failed: chapter count changed.")
        }
    }

    public func convert(_ candidate: MediaCandidate, allowMKV: Bool, token: CancellationToken,
                        progress: @escaping @Sendable (Double) -> Void = { _ in },
                        statistics: @escaping @Sendable (ProcessingStats) -> Void = { _ in },
                        phase: @escaping @Sendable (ProcessingPhase) -> Void = { _ in },
                        log: @escaping @Sendable (String) -> Void = { _ in }) throws -> URL {
        try token.check()
        guard candidate.probe.programAudio.contains(where: { $0.index == candidate.selectedIndex }) else {
            throw CleanupError.message("Select a non-commentary audio track.")
        }
        guard !candidate.requiresMKV || allowMKV else { throw CleanupError.message("MKV output needs your approval.") }
        guard candidate.stamp == (try FileStamp.read(candidate.url)) else {
            throw CleanupError.message("Source changed since scanning. Please rescan before processing.")
        }
        let output = candidate.outputURL
        guard !FileSafety.exists(output) else { throw CleanupError.exists(output) }
        guard candidate.selected.rate > 0 else { throw CleanupError.message("Unknown source sample rate. No conversion performed.") }
        let scratch = candidate.url.deletingLastPathComponent().appendingPathComponent(".stereo-cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // Keep a verified result if final publication fails, avoiding a costly
        // re-encode after a disconnected share or another filesystem failure.
        var keepVerifiedResult = false
        defer { if !keepVerifiedResult { try? FileManager.default.removeItem(at: scratch) } }
        var temporary = scratch.appendingPathComponent("output").appendingPathExtension(output.pathExtension)
        log("\n\(candidate.url.lastPathComponent)\nSource: \(candidate.selected.label)\nOutput: \(output.lastPathComponent)\n")
        phase(.processing)
        let policy = TimestampRepairPolicy()
        func attempt(repairTimestamps: Bool, diagnostics: RetryDiagnostics? = nil) throws -> ProcessResult {
            let parser = ProgressParser()
            let result = try ProcessRunner.run(tools.ffmpeg, Self.arguments(for: candidate, temporary: temporary, repairTimestamps: repairTimestamps), token: token,
                onLine: { line in
                    if let stats = parser.consume(line) {
                        statistics(stats)
                        if let fraction = stats.fraction(duration: candidate.probe.duration) {
                            progress(min(0.99, fraction))
                        }
                    }
                }, onErrorLine: { line in
                    policy.consume(line)
                    diagnostics?.consume(line)
                }, onErrorText: log)
            try policy.checkCompleteness()
            return result
        }
        var result = try attempt(repairTimestamps: false)
        var repairedTimestamps = false
        if policy.shouldRetry(status: result.status) {
            try token.check()
            guard candidate.stamp == (try FileStamp.read(candidate.url)) else {
                throw CleanupError.message("Source changed before timestamp retry. Please rescan.")
            }
            // This is only our failed output inside a uniquely created scratch folder.
            if FileSafety.exists(temporary) { try FileManager.default.removeItem(at: temporary) }
            temporary = scratch.appendingPathComponent("output-timestamp-retry").appendingPathExtension(output.pathExtension)
            log("\nRetrying once with video timestamp correction. Video and subtitles are still copied; decoded audio errors remain fatal.\n")
            phase(.repairingTimestamps)
            statistics(ProcessingStats()); progress(0)
            let diagnostics = RetryDiagnostics()
            result = try attempt(repairTimestamps: true, diagnostics: diagnostics)
            if let errors = diagnostics.errorSummary {
                throw CleanupError.message("Timestamp retry encountered another processing error.\n\(errors)")
            }
            repairedTimestamps = true
        }
        guard result.status == 0 else { throw CleanupError.message("FFmpeg failed (\(result.status)).\n\(result.stderr.suffix(2500))") }
        try token.check()
        phase(.verifying)
        log("Checking audio, sample rate, copied streams and chapters…\n")
        let verified = try probe(temporary, token: token)
        try Self.validate(verified, against: candidate)
        if repairedTimestamps {
            if candidate.probe.duration > 0, verified.duration > 0,
               abs(candidate.probe.duration - verified.duration) > 1 {
                throw CleanupError.message("Validation failed: media duration changed by more than one second during timestamp correction.")
            }
            log("Checking complete copied video/subtitle contents after timestamp correction…\n")
            try verifyCopiedStreams(candidate, output: temporary, token: token)
            log("Video timestamps corrected; copied stream contents match the source.\n")
        }
        guard candidate.stamp == (try FileStamp.read(candidate.url)) else {
            throw CleanupError.message("Source changed while processing. Output was not published.")
        }
        try token.check()
        phase(.publishing)
        do {
            try FileSafety.publish(temporary, to: output, token: token, log: log)
        } catch {
            try token.check()
            keepVerifiedResult = true
            throw CleanupError.message("\(error.localizedDescription)\nCompleted and verified file kept at: \(temporary.path)")
        }
        progress(1)
        log("Verified and created: \(output.lastPathComponent)\n")
        return output
    }
}
