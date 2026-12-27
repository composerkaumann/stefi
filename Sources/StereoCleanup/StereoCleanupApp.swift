import SwiftUI
import AppKit

/// Vahendab AppKiti akna sulgemise ja rakendusest väljumise sündmusi.
/// Nõrk viide jätab mudeli eluea haldamise SwiftUI rakendusele.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Aktiivse töö korral saab kasutaja väljumisest loobuda või paluda peatamist.
    /// `terminateLater` jätab rakenduse tööle, kuni mudel annab pärast koristamist
    /// AppKitile lõpliku vastuse.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop processing and quit?"
        alert.informativeText = "The current temporary file will be discarded. Completed outputs and all originals will remain untouched."
        alert.addButton(withTitle: "Stop and Quit"); alert.addButton(withTitle: "Keep Processing")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        model.onIdle = { NSApp.reply(toApplicationShouldTerminate: true) }
        model.stop()
        return .terminateLater
    }
    /// Akna sulgemine küsib luba eraldi. Aktiivse töö ajal lükkame esimese sulgemise
    /// tagasi ja kordame seda pärast peatamist, kui mudel on taas jõude.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, model.busy else { return true }
        let alert = NSAlert()
        alert.messageText = "Processing is still running"
        alert.informativeText = "Stop safely before closing this window?"
        alert.addButton(withTitle: "Keep Processing"); alert.addButton(withTitle: "Stop and Close")
        if alert.runModal() == .alertSecondButtonReturn {
            model.onIdle = { sender.close() }
            model.stop()
        }
        return false
    }
}

/// Ühe aknaga rakendus. Aken ja menüükäsud kasutavad sama mudelit, nii et
/// klaviatuuri otseteed järgivad samu tööoleku piiranguid nagu akna nupud.
@main
struct SteFiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel()
    var body: some Scene {
        Window("SteFi", id: "main") {
            ContentView(model: model)
                .task {
                    delegate.model = model
                    // Anname SwiftUI-le võimaluse aken luua enne AppKiti delegaadi sidumist.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    NSApp.windows.first { $0.title == "SteFi" }?.delegate = delegate
                    model.begin()
                }
        }
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…", action: model.chooseFolder)
                    .keyboardShortcut("o", modifiers: []).disabled(model.busy)
                Button("Add Files…", action: model.chooseFiles)
                    .keyboardShortcut("o", modifiers: .command).disabled(model.busy)
                Button("Rescan", action: model.scan)
                    .keyboardShortcut("r", modifiers: []).disabled(model.busy || !model.hasInputs || model.tools == nil)
            }
        }
    }
}
