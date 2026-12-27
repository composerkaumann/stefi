import Foundation
import Darwin

/// Üks ffprobe kirjeldatud voog. Väljade nimed järgivad JSON-i võtmeid.
/// Puuduv näit võib olla selle vooliigi puhul täiesti normaalne, näiteks
/// subtiitritel puuduvad kanalite arv ja diskreetimissagedus.
public struct MediaStream: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var codec_type: String?
    public var codec_name: String?
    public var channels: Int?
    public var sample_rate: String?
    public var duration: String?
    public var tags: [String: String]?
    public var disposition: [String: Int]?
    public var id: Int { index }
    public var codec: String { codec_name?.lowercased() ?? "unknown" }
    public var isDefault: Bool { disposition?["default"] == 1 }
    /// Eelistab konteineri kommentaaritunnust ning otsib lisaks pealkirjast levinud
    /// märksõnu. Puuduliku märgistuse korral ei saa sisu kindlalt tuvastada.
    public var isCommentary: Bool {
        if disposition?["comment"] == 1 { return true }
        let name = title.lowercased()
        return ["commentary", "commentaries", "kommentaar", "kommentar", "commentaire",
                "comentario", "comentário", "commento", "комментар"].contains(where: name.contains)
    }
    public var rate: Int { Int(sample_rate ?? "") ?? 0 }
    public var language: String { tag("language") ?? "und" }
    public var title: String { tag("title") ?? "" }
    /// Eri konteinerid võivad kasutada sama metaandmevõtme puhul eri tähesuurust.
    private func tag(_ name: String) -> String? {
        tags?.first { $0.key.lowercased() == name }?.value
    }
    public var label: String {
        var parts = ["#\(index)", language, codec.uppercased(), "\(channels ?? 0) ch", "\(rate) Hz"]
        if !title.isEmpty { parts.append(title) }
        if isDefault { parts.append("default") }
        return parts.joined(separator: " · ")
    }
}
/// Faili kirjeldus skannimise või väljundi kontrollimise hetkel.
/// `audio` hõlmab kõiki heliradu, `programAudio` ainult valikusse lubatud radu.
/// Väljundi kontroll peab arvestama ka soovimatuid lisaradu.
public struct MediaProbe: Codable, Equatable, Sendable {
    public var streams: [MediaStream]
    public var format: FormatInfo?
    public var chapters: [Chapter]?
    public struct FormatInfo: Codable, Equatable, Sendable { public var duration: String? }
    public struct Chapter: Codable, Equatable, Sendable { public var id: Int? }
    public var audio: [MediaStream] { streams.filter { $0.codec_type == "audio" } }
    public var programAudio: [MediaStream] { audio.filter { !$0.isCommentary } }
    public var duration: Double { Double(format?.duration ?? "") ?? 0 }
}

/// Faili suurus, muutmisaeg ja failisüsteemi identifikaator aitavad märgata,
/// kui skannitud fail on vahepeal asendatud või muutunud. Sisu räsi siin ei arvutata.
public struct FileStamp: Equatable, Sendable {
    let size: UInt64
    let modified: Date
    let inode: UInt64
    public static func read(_ url: URL) throws -> FileStamp {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date,
              let inode = a[.systemFileNumber] as? NSNumber else {
            throw CleanupError.message("Cannot inspect source: \(url.lastPathComponent)")
        }
        return FileStamp(size: size.uint64Value, modified: date, inode: inode.uint64Value)
    }
}

/// Eristab kasutaja katkestust, hõivatud väljundnime ja töötlusvigade kirjeldusi.
public enum CleanupError: LocalizedError {
    case message(String)
    case cancelled
    case exists(URL)
    public var errorDescription: String? {
        switch self {
        case .message(let value): return value
        case .cancelled: return "Cancelled. The original is untouched."
        case .exists(let url): return "Output already exists; nothing overwritten: \(url.lastPathComponent)"
        }
    }
}

/// Heliraja valiku ja väljundvormingu ühised reeglid. Skannimine, kasutajaliides
/// ja teisendus peavad sama raja kohta tegema ühesuguse kopeerimisotsuse.
public enum AudioPolicy {
    public static let excluded: Set<String> = ["ac3", "eac3", "truehd", "mlp", "ac4", "dolby_e", "dts", "dca"]
    public static let videoExtensions: Set<String> = [
        "mkv", "mk3d", "mp4", "m4v", "mov", "qt", "avi", "divx", "mpg", "mpeg", "mpe", "m2v",
        "vob", "ts", "m2ts", "mts", "webm", "wmv", "asf", "flv", "f4v", "ogv", "ogm", "3gp", "3g2"
    ]
    /// Lubab tuntud koodekiga mono või stereo, kui koodek pole välistatud.
    /// Ka ühe kanaliga Dolby või DTS vajab sihtmängija jaoks teisendamist.
    public static func canCopy(_ s: MediaStream) -> Bool {
        guard s.codec_type == "audio", s.codec != "unknown" else { return false }
        return !excluded.contains(s.codec) && (s.channels == 1 || s.channels == 2)
    }
    /// Üks sobiv helirada on juba valmis. Mitme raja korral tuleb ülejäänud
    /// eemaldada ka siis, kui valitud rada saab muutmata kopeerida.
    public static func needsCleanup(_ p: MediaProbe) -> Bool {
        !p.audio.isEmpty && !(p.audio.count == 1 && canCopy(p.audio[0]))
    }
    /// Valib algse heliraja kommentaarideta loendist. Esmalt loeb vaikimisi raja
    /// tunnus, seejärel originaalheli märge, kanalite arv ja diskreetimissagedus.
    /// Võrdsete näitajate korral võidab väiksem voo indeks. Keelt ei oletata.
    public static func preferred(_ p: MediaProbe) -> MediaStream? {
        p.programAudio.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            let lhsOriginal = $0.disposition?["original"] == 1
            let rhsOriginal = $1.disposition?["original"] == 1
            if lhsOriginal != rhsOriginal { return lhsOriginal }
            if $0.channels != $1.channels { return ($0.channels ?? 0) > ($1.channels ?? 0) }
            if $0.rate != $1.rate { return $0.rate > $1.rate }
            return $0.index < $1.index
        }.first
    }
    /// WebM-i ja toetatud Oggi failide puhul läheb uus AAC-heli Matroska konteinerisse.
    /// Kopeeritava heli puhul saab algse faililaiendi alles jätta.
    public static func requiresMKV(_ input: URL, stream: MediaStream) -> Bool {
        !canCopy(stream) && ["webm", "ogv", "ogm"].contains(input.pathExtension.lowercased())
    }
    /// Lisab märgise `.st` viimase laiendi ette, jättes nime varasemad punktid alles.
    public static func outputURL(_ input: URL, mkv: Bool = false) -> URL {
        input.deletingPathExtension().appendingPathExtension("st").appendingPathExtension(mkv ? "mkv" : input.pathExtension)
    }
    /// Hoiatab, kui mõni teine lubatud helirada on märgitud vaikimisi valikuks.
    public static func sourceWarning(probe: MediaProbe, chosen: MediaStream) -> Bool {
        probe.programAudio.contains { $0.isDefault && $0.index != chosen.index }
    }
}

/// Seob skannitud faili kirjelduse ja kontrollandmed kasutaja helirajavalikuga.
/// Eeltingimus on vähemalt üks lubatud helirada. `selectedIndex` peab osutama
/// selle faili tegelikule helivoole, sest `selected` eeldab vaste olemasolu.
public struct MediaCandidate: Identifiable, Sendable {
    public let url: URL
    public let probe: MediaProbe
    public let stamp: FileStamp
    public var selectedIndex: Int
    public var id: String { url.path }
    public var selected: MediaStream { probe.audio.first { $0.index == selectedIndex }! }
    public var requiresMKV: Bool { AudioPolicy.requiresMKV(url, stream: selected) }
    public var outputURL: URL { AudioPolicy.outputURL(url, mkv: requiresMKV) }
    public var warning: Bool { AudioPolicy.sourceWarning(probe: probe, chosen: selected) }
    public init(url: URL, probe: MediaProbe, stamp: FileStamp) {
        self.url = url; self.probe = probe; self.stamp = stamp
        self.selectedIndex = AudioPolicy.preferred(probe)?.index ?? -1
    }
}
