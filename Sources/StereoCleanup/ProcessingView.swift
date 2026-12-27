import SwiftUI
import StereoCore

/// Aktiivse faili ja kogu järjekorra edenemine. Ajajoon värskendab kulunud aega
/// ka siis, kui FFmpeg ei saada uut teadet. Pärast töö lõppu jääb kell seisma
/// mudelis salvestatud lõpetamisajal.
struct ProcessingView: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let stats = model.statistics
            let elapsed = (model.jobFinished ?? context.date).timeIntervalSince(model.jobStarted ?? context.date)
            let fileFraction = stats.fraction(duration: model.currentDuration)
            // Meedia lõppu jõudmine ei tähenda veel valmis faili. Viimane protsent jääb
            // kontrollimise ja salvestamise jaoks, kuni mudel kinnitab töö õnnestumist.
            let finished = !model.busy && model.lastJobOutcome == "Created & verified"
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("File \(model.currentNumber) of \(model.totalJobs)", systemImage: "waveform.path")
                        .font(.callout.weight(.semibold))
                    Text(model.busy ? model.processingPhase.rawValue : model.lastJobOutcome)
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(time(stats.seconds)) / \(time(model.currentDuration > 0 ? model.currentDuration : nil))")
                        .font(.callout.monospacedDigit())
                    Text(fileFraction.map { (finished ? 1 : min(0.99, $0)).formatted(.percent.precision(.fractionLength(1))) } ?? "—")
                        .font(.callout.weight(.semibold).monospacedDigit()).fixedSize()
                }
                ProgressView(value: finished ? 1 : min(0.99, fileFraction ?? 0))
                    .help("Current file. Completion includes checking the output before saving it.")
                HStack(alignment: .top, spacing: 16) {
                    metric("FPS", value: positive(stats.fps, suffix: ""),
                           note: stats.frame.map { "\($0.formatted()) frames" } ?? "No frames reported")
                        .help("FFmpeg's processing frames per second, not the movie's frame rate. Stream copy may report zero or no FPS.")
                    metric("Speed", value: positive(stats.speed, suffix: "×"), note: "relative to real time")
                    metric("Elapsed", value: time(max(0, elapsed)), note: "this file")
                    metric("Remaining", value: finished ? "00:00" : (model.busy && [.processing, .repairingTimestamps].contains(model.processingPhase) ? time(stats.remaining(duration: model.currentDuration)) : "—"),
                           note: "estimate · this file")
                        .help("Based on remaining media duration and FFmpeg's current speed. Final verification may take additional time.")
                    metric("Output size", value: stats.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—",
                           note: "written so far")
                }
                HStack {
                    Text("Batch progress").foregroundStyle(.secondary)
                    ProgressView(value: model.fraction).frame(maxWidth: 160)
                    Text(model.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Text("Live FFmpeg statistics").foregroundStyle(.tertiary)
                }.font(.caption)
            }.padding(16)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary, lineWidth: 1))
        }
    }

    /// Paigutab ühesuguse ülesehitusega näidud võrdse laiusega veergudesse.
    private func metric(_ title: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).fontDesign(.rounded)
            Text(note).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Null või puuduv töötlemiskiirus ei võimalda kiirust hinnata. Kriips eristab
    /// puuduvat mõõtmist tegelikust arvulisest väärtusest.
    private func positive(_ value: Double?, suffix: String) -> String {
        guard let value, value.isFinite, value > 0 else { return "—" }
        return value.formatted(.number.precision(.fractionLength(1))) + suffix
    }
    /// Kuvab kestuse kujul minutid ja sekundid, pikemal juhul ka tunnid.
    /// Kontrollib väärtuse piire enne ujukomaarvu teisendamist täisarvuks.
    private func time(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0, value < 3_155_760_000 else { return "—" }
        let seconds = Int(value)
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
