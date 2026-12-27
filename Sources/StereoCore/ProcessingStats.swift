import Foundation

/// Kasutajale nähtav tööetapp. FFmpegi lõppemise järel võivad kontrollimine
/// ja võrgukettale salvestamine võtta veel märkimisväärselt aega.
public enum ProcessingPhase: String, Sendable {
    case processing = "Processing"
    case repairingTimestamps = "Correcting video timestamps"
    case verifying = "Verifying output"
    case publishing = "Saving verified output"
}

/// Ühe edenemisteate näidud. `seconds` on töödeldud meedia aeg sekundites,
/// `speed` töötlemiskiiruse suhe reaalajasse ja `bytes` kirjutatud baitide arv.
/// Puuduv näit erineb mõõdetud nullist. `ended` tähistab FFmpegi viimast teadet.
public struct ProcessingStats: Equatable, Sendable {
    public var frame: Int64?
    public var fps: Double?
    public var speed: Double?
    public var seconds: Double?
    public var bytes: Int64?
    public var ended: Bool
    public init(frame: Int64? = nil, fps: Double? = nil, speed: Double? = nil,
                seconds: Double? = nil, bytes: Int64? = nil, ended: Bool = false) {
        self.frame = frame; self.fps = fps; self.speed = speed
        self.seconds = seconds; self.bytes = bytes; self.ended = ended
    }
    /// Tagastab edenemise vahemikus 0…1. Tundmatu kestuse korral ei saa protsenti arvutada.
    public func fraction(duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, let seconds, seconds.isFinite else { return nil }
        return min(1, max(0, seconds / duration))
    }
    /// Hindab teisenduseks jäänud sekundeid viimase kiiruse järgi. Näiteks kiirusel
    /// 2× kulub 60 sekundi meedia töötlemiseks ligikaudu 30 sekundit.
    public func remaining(duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, let seconds, seconds.isFinite,
              let speed, speed.isFinite, speed > 0 else { return nil }
        return max(0, duration - seconds) / speed
    }
}

/// Loeb FFmpegi `-progress` väljundist võtme ja väärtuse paare kuni reani `progress=`.
/// Tundmatuid välju eiratakse. Vigane arv või N/A tähendab puuduvat näitu.
public final class ProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private var fields: [String: String] = [:]
    public init() {}
    /// Kogub ühe katse võtme ja väärtuse paare kuni ploki lõpuni. Pärast iga plokki
    /// tühjendatakse väljad, et eelmise mõõtmise kiirus ei kanduks puuduvasse näitu.
    public func consume(_ line: String) -> ProcessingStats? {
        lock.lock(); defer { lock.unlock() }
        guard let separator = line.firstIndex(of: "=") else { return nil }
        let key = String(line[..<separator])
        let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["frame", "fps", "speed", "out_time_us", "total_size", "progress"].contains(key) else { return nil }
        fields[key] = value
        guard key == "progress" else { return nil }
        defer { fields.removeAll(keepingCapacity: true) }
        guard value == "continue" || value == "end" else { return nil }
        func number(_ key: String) -> Double? {
            guard let raw = fields[key], let result = Double(raw.replacingOccurrences(of: "x", with: "")),
                  result.isFinite, result >= 0 else { return nil }
            return result
        }
        func integer(_ key: String) -> Int64? {
            guard let raw = fields[key], let result = Int64(raw), result >= 0 else { return nil }
            return result
        }
        // FFmpegi out_time_us on mikrosekundites. Ülejäänud rakendus kasutab sekundeid.
        return ProcessingStats(frame: integer("frame"), fps: number("fps"), speed: number("speed"),
            seconds: number("out_time_us").map { $0 / 1_000_000 }, bytes: integer("total_size"), ended: value == "end")
    }
}
