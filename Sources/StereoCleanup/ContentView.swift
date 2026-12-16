import SwiftUI
import StereoCore

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.folder != nil {
                header
                Divider()
            }
            if model.tools == nil {
                ContentUnavailableView {
                    Label("FFmpeg tools needed", systemImage: "wrench.and.screwdriver")
                } description: {
                    Text("Install FFmpeg on your Mac using Homebrew. The guide also explains how to install Homebrew if you do not have it yet.")
                } actions: {
                    Button("Installation Guide…") { model.showInstallHelp = true }
                    Button("Check Again", action: model.checkTools)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.rows.isEmpty {
                ContentUnavailableView {
                    Label(model.scanning ? "Scanning videos…" : (model.folder == nil ? "One folder. One stereo track." : "Nothing to clean up"),
                          systemImage: model.scanning ? "waveform" : "waveform.circle")
                } description: {
                    Text(model.folder == nil ? "Choose a folder. Videos and subtitles stay untouched; only audio is cleaned up."
                         : "Only this folder is scanned, never its subfolders. Files with one compatible mono or stereo track are left alone.")
                } actions: {
                    if !model.busy { Button("Choose Folder…", systemImage: "folder", action: model.chooseFolder)
                            .buttonStyle(.glassProminent).controlSize(.large) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.rows.enumerated(), id: \.element.id) { index, row in
                        movieRow(index: index, row: row)
                    }
                }
                .listStyle(.inset)
            }
            ProcessingLog(model: model)
            if model.folder != nil || model.busy {
                Divider()
                footer
            }
        }
        .frame(minWidth: 920, minHeight: 610)
        .sheet(isPresented: $model.showInstallHelp, onDismiss: model.installationDismissed) {
            InstallationView(model: model)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Open Another Folder…", systemImage: "folder", action: model.chooseFolder)
                    .help("Open another video folder (O)")
                    .disabled(model.busy)
                Button("Rescan", systemImage: "arrow.clockwise", action: model.scan)
                    .help("Rescan this folder and clear the selection (R)")
                    .disabled(model.busy || model.folder == nil || model.tools == nil)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("FFmpeg Installation Guide…") { model.showInstallHelp = true }
                    Button("Choose FFmpeg Tools…", action: model.chooseTools)
                    if let tools = model.tools {
                        Text(tools.ffmpeg.deletingLastPathComponent().path)
                    }
                } label: { Label("FFmpeg Tools", systemImage: "gearshape") }
                .disabled(model.busy)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: "folder.fill")
                    .font(.title).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.folder?.lastPathComponent ?? "")
                        .font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(model.folder?.path ?? "")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                Label("Originals protected", systemImage: "lock.shield")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .help("Existing files stay untouched. Subfolders are skipped.")
            }
            if !model.rows.isEmpty {
                HStack(spacing: 18) {
                    Label("\(model.pending.count) need cleanup", systemImage: "film")
                    Text("\(model.copyCount) copy mono / stereo · \(model.pending.count - model.copyCount) encode AAC").foregroundStyle(.secondary)
                    Spacer()
                    Button("Select All") { model.selectAll(true) }.keyboardShortcut("a")
                    Button("Clear") { model.selectAll(false) }
                }.font(.callout).controlSize(.small).disabled(model.busy)
            }
        }.padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func movieRow(index: Int, row: MovieRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Select \(row.candidate.url.lastPathComponent)", isOn: $model.rows[index].checked)
                .labelsHidden().toggleStyle(.checkbox).disabled(model.busy || row.output != nil).padding(.top, 3)
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing).padding(.top, 3)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.candidate.url.lastPathComponent).font(.headline).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Text(AudioPolicy.canCopy(row.candidate.selected) ? (row.candidate.selected.channels == 1 ? "COPY MONO" : "COPY STEREO") : "AAC 320k")
                        .font(.caption.monospaced().weight(.semibold)).fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(AudioPolicy.canCopy(row.candidate.selected) ? Color.green.opacity(0.13) : Color.orange.opacity(0.13), in: Capsule())
                }
                HStack(spacing: 8) {
                    Text("Keep audio").foregroundStyle(.secondary).accessibilityHidden(true)
                    if model.busy || row.output != nil || row.candidate.probe.programAudio.count == 1 {
                        Text(row.candidate.selected.label)
                            .lineLimit(1).truncationMode(.middle)
                            .accessibilityLabel("Keep audio, \(row.candidate.selected.label)")
                    } else {
                        Picker("Keep audio", selection: $model.rows[index].candidate.selectedIndex) {
                            ForEach(row.candidate.probe.programAudio) { stream in Text(stream.label).tag(stream.index) }
                        }
                        .labelsHidden().pickerStyle(.menu)
                    }
                    Spacer(minLength: 0)
                }
                if row.candidate.warning {
                    Label("Not the original default audio — check language and title.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if row.timestampsCorrected, row.output != nil {
                    Label("Video timestamps corrected · Copied stream contents verified", systemImage: "clock.badge.checkmark")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Text("→ \(row.candidate.outputURL.lastPathComponent)").lineLimit(1).truncationMode(.middle)
                    if row.candidate.requiresMKV && row.output == nil { Text("MKV output").foregroundStyle(.secondary) }
                    Spacer()
                    if let output = row.output { Button("Show in Finder") { model.reveal(output) }.buttonStyle(.link) }
                    Text(row.state).foregroundStyle(row.error == nil ? Color.secondary : .red)
                }.font(.caption)
                if let error = row.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            }
        }.padding(.vertical, 10)
            .listRowBackground(row.checked ? Color.accentColor.opacity(0.08) : Color.clear)
            .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if model.scanning { ProgressView(value: model.fraction).progressViewStyle(.linear) }
            else if model.jobStarted != nil { ProcessingView(model: model) }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.status).font(.callout).lineLimit(2)
                    Text("Output: name.st.ext · Exactly one audio track · Video & subtitles copied")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 12) {
                        if model.busy {
                            Button(action: model.stop) {
                                Label(model.cancelling ? "Stopping…" : "Stop", systemImage: "stop.fill")
                            }
                            .buttonStyle(.glass).disabled(model.cancelling)
                        } else {
                            Button("Process All", action: { model.run(all: true) })
                                .keyboardShortcut("0", modifiers: []).buttonStyle(.glass)
                                .disabled(model.pending.isEmpty).help("Process all pending files (0)")
                            Button(action: { model.run(all: false) }) {
                                Label("Process Selected (\(model.selected.count))", systemImage: "play.fill")
                            }
                            .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                            .disabled(model.selected.isEmpty)
                            .help("Process only checked files — Enter / Return")
                        }
                    }
                    .controlSize(.large).fixedSize()
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 14)
    }
}

private struct ProcessingLog: View {
    @Bindable var model: AppModel

    var body: some View {
        if !model.logText.isEmpty {
            Divider()
            DisclosureGroup(isExpanded: $model.showLog) {
                ScrollView {
                    Text(model.logText).font(.caption.monospaced())
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: model.jobStarted == nil ? 150 : 90).background(.background)
                HStack { Spacer(); Button("Save Log…", action: model.saveLog).controlSize(.small) }
            } label: { Label("Processing log", systemImage: "text.alignleft").font(.callout) }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }
}
