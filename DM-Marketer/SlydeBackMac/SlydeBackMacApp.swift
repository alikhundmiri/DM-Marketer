import SwiftUI
import AppKit

@main
struct SlydeBackMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("SlydeBack", id: "main") {
            MainView(store: CardStore.shared)
                .frame(minWidth: 760, minHeight: 560)
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra("SlydeBack", systemImage: "bubble.left.and.text.bubble.right") {
            MenuBarMenu(store: CardStore.shared)
        }
    }
}

struct MenuBarMenu: View {
    @Bindable var store: CardStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New reply (post from clipboard)") {
            let clip = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            QuickPanel.shared.show(post: clip, rough: "", start: false)
        }
        .keyboardShortcut("n")
        Divider()
        Picker("Card", selection: $store.selectedID) {
            ForEach(store.cards) { Text($0.name).tag(Optional($0.id)) }
        }
        Picker("How salesy", selection: $store.level) {
            ForEach(PitchLevel.allCases) { Text($0.title).tag($0) }
        }
        Divider()
        Button("Cards & voice…") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Quit SlydeBack") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let service = ReplyService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = service
        NSUpdateDynamicServices()
        LocalBridge.shared.start()
    }

    /// Closing the cards window keeps SlydeBack in the menu bar for right-click.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
