import Foundation

/// Keep the retry decision independent of the bounded stderr log.
final class TimestampRepairPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var videoTimestampError = false
    private var truncated = false
    private var unrelatedError = false
    private static let exclusions = ["error decoding", "error opening", "error writing", "permission denied",
                                     "no space left", "input/output error", "invalid data found"]

    func consume(_ line: String) {
        let lower = line.lowercased()
        lock.lock()
        defer { lock.unlock() }
        // Demuxers can report an incomplete input yet return success, even with -xerror.
        let message = lower.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.hasPrefix("[") || message == "file ended prematurely" || message == "unexpected end of file" {
            if message.contains("file ended prematurely") || message.contains("unexpected end of file")
                || (message.contains("partial file") && message.contains("offset")) {
                truncated = true
            }
        }
        if lower.contains("[vost#") && lower.contains("/copy") && lower.contains("non-monotonic dts;") {
            videoTimestampError = true
        }
        if Self.exclusions.contains(where: lower.contains) { unrelatedError = true }
    }

    func checkCompleteness() throws {
        lock.lock()
        defer { lock.unlock() }
        if truncated {
            throw CleanupError.message("FFmpeg reported an incomplete input file. No output was saved.")
        }
    }

    func shouldRetry(status: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return status != 0 && videoTimestampError && !unrelatedError && !truncated
    }
}

/// FFmpeg's level-prefixed log lets us keep rejecting other errors even during
/// the one timestamp-tolerant retry. Probe-time messages predate strict processing
/// in FFmpeg as well; only errors after stream mapping are collected here.
final class RetryDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var processing = false
    private var errors: [String] = []
    func consume(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        if line.contains("Stream mapping:") { processing = true }
        let lower = line.lowercased()
        let errorLevel = ["[error]", "[fatal]", "[panic]"].contains(where: lower.contains)
        let unrelatedTimestampCorrection = lower.contains("non-monotonic dts;")
            && !(lower.contains("[vost#") && lower.contains("/copy"))
        if processing && (errorLevel || unrelatedTimestampCorrection) {
            if errors.count < 8 { errors.append(line) }
        }
    }
    var errorSummary: String? {
        lock.lock(); defer { lock.unlock() }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}
