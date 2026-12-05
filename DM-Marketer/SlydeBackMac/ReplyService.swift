import AppKit

/// Right-click → Services → Enhance Tweet Reply.
///
/// macOS hands us the selected text (the user's rough message). We don't replace it in place:
/// browsers and X's reply box don't reliably accept that, and the model takes ~15 s with no
/// feedback. Instead the floating SlydeBack panel opens, writes the reply, and puts it on the
/// clipboard; the user goes back and presses ⌘V over their still-selected message.
/// The post being replied to isn't part of the selection, so it comes from the clipboard.
final class ReplyService: NSObject {

    @objc(enhanceReply:userData:error:)
    func enhanceReply(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let rough = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // The clipboard is the post, unless it's empty or just the same text as the selection.
        let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let post = (clipboard.isEmpty || clipboard == rough) ? "" : clipboard

        MainActor.assumeIsolated {
            QuickPanel.shared.show(post: post, rough: rough, start: !rough.isEmpty && CardStore.shared.selected != nil)
        }
    }
}
