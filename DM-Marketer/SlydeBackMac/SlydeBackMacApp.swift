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
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let service = ReplyService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = service
        NSUpdateDynamicServices()
    }
}
