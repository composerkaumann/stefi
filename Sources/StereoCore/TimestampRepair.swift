import Foundation

enum TimestampRepairPolicy {
    static func shouldRetry(status: Int32, stderr: String) -> Bool {
        guard status != 0 else { return false }
        let lower = stderr.lowercased()
        let hasCopiedVideoTimestampError = lower.components(separatedBy: .newlines).contains {
            $0.contains("[vost#") && $0.contains("/copy") && $0.contains("non-monotonic dts;")
        }
        let unrelatedErrors = ["error decoding", "error opening", "error writing", "permission denied",
                               "no space left", "input/output error", "invalid data found"]
        return hasCopiedVideoTimestampError && !unrelatedErrors.contains(where: lower.contains)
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
