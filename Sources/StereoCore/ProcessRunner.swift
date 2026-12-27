import Foundation
import Darwin

/// Ühe skannimise või töötlusjärjekorra katkestusolek. Sama tunnusega käivitatakse
/// alamprotsessid järjestikku. Lukk kaitseb nii peatamissoovi kui ka viidet
/// parajasti töötavale protsessile, mida kasutajaliides võib teisest lõimest peatada.
public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var process: Process?
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    public func check() throws { if isCancelled { throw CleanupError.cancelled } }
    /// Käivitamine ja protsessi registreerimine peavad jääma sama luku alla.
    /// Vastasel korral võiks peatamissoov saabuda just nende kahe toimingu vahel.
    fileprivate func launch(_ p: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if stopped { throw CleanupError.cancelled }
        try p.run()
        process = p
    }
    /// Lõpetav protsess tohib eemaldada ainult iseenda registreeringu.
    fileprivate func clear(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        if process === p { process = nil }
    }
    /// Märgib katkestuse kohe ja saadab töötavale protsessile lõpetamissignaali.
    /// Kahe sekundi möödudes peatatakse endiselt töötav protsess sunniviisiliselt.
    /// Failikopeerimine märkab katkestust järgmise kontrolli ajal.
    public func cancel() {
        lock.lock(); stopped = true; let p = process; lock.unlock()
        if let p, p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
    }
}

/// Annab lugeja kogutud andmed lukuga kaitstult üle protsessi ootavale lõimele.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Sisaldab väljumiskoodi ning mõlema väljundvoo mahupiiranguga lõppu.
/// Pika logi varasemad read jõuavad reatöötlusse ka siis, kui need siia ei mahu.
public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: String
}

/// Käivitab programmi otse, ilma käsukest kasutamata. Standardväljund kannab
/// masinloetavat infot, veaväljund diagnostikat. Mõlemat tuleb lugeda samal ajal.
public enum ProcessRunner {
    /// Käivita väljaspool pealõime. Mõlema toru lugemine jätkub ka katkestamisel,
    /// et täitunud toru ei takistaks alamprotsessil lõpetamist.
    public static func run(_ executable: URL, _ arguments: [String], token: CancellationToken,
                           onLine: (@Sendable (String) -> Void)? = nil,
                           onErrorLine: (@Sendable (String) -> Void)? = nil,
                           onErrorText: (@Sendable (String) -> Void)? = nil) throws -> ProcessResult {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        p.standardOutput = output; p.standardError = errors
        let outBox = DataBox(), errBox = DataBox(), readers = DispatchGroup()
        try token.launch(p)
        defer { token.clear(p) }
        for (handle, box, isOutput) in [(output.fileHandleForReading, outBox, true), (errors.fileHandleForReading, errBox, false)] {
            readers.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { readers.leave(); try? handle.close() }
                // `capture` hoiab tagastatavat lõpuosa. `pending` säilitab lõpetamata rea,
                // sest üks lugemine võib lõppeda ka mitmebaidise UTF-8 märgi keskel.
                var capture = Data(), pending = Data()
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    // Hoiame ffprobe JSON-i ja diagnostika jaoks eri suurusega lõpuosi.
                    capture.append(data)
                    let limit = isOutput ? 16 * 1024 * 1024 : 512 * 1024
                    if capture.count > limit { capture.removeFirst(capture.count - limit) }
                    if let onLine = isOutput ? onLine : onErrorLine {
                        pending.append(data)
                        while let end = pending.firstIndex(of: 10) {
                            onLine(String(decoding: pending[..<end], as: UTF8.self))
                            pending.removeSubrange(...end)
                        }
                    }
                    if !isOutput {
                        onErrorText?(String(decoding: data, as: UTF8.self))
                    }
                }
                if !pending.isEmpty { (isOutput ? onLine : onErrorLine)?(String(decoding: pending, as: UTF8.self)) }
                box.set(capture)
            }
        }
        p.waitUntilExit()
        // Protsessi väljumisel võib torudes veel andmeid olla. Enne tulemuse koostamist
        // ootame ära ka viimase, võimaliku reavahetuseta veateate.
        readers.wait()
        try token.check()
        return ProcessResult(status: p.terminationStatus, stdout: outBox.get(), stderr: String(decoding: errBox.get(), as: UTF8.self))
    }
}
