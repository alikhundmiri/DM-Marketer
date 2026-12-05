import AppKit

/// Right-click → Services → Enhance Tweet Reply.
///
/// macOS hands us the selected text (the user's rough message) and expects the replacement on
/// the same pasteboard before this method returns. The post being replied to isn't part of the
/// selection, so we read it from the clipboard: copy the tweet (or its link) first.
final class ReplyService: NSObject {

    /// Longest we keep the app waiting. NSTimeout in Info.plist is 60 s.
    private static let deadline: TimeInterval = 55

    @objc(enhanceReply:userData:error:)
    func enhanceReply(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let store = CardStore.shared
        guard let rough = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rough.isEmpty else {
            error.pointee = "Select the message you want to enhance first." as NSString
            return
        }
        guard let topic = store.selected else {
            error.pointee = "Open SlydeBack and add a card first." as NSString
            return
        }

        // The clipboard is the post, unless it's empty or just the same text as the selection.
        let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let post = (clipboard.isEmpty || clipboard == rough) ? "" : clipboard
        store.lastServiceNote = post.isEmpty
            ? "Last right-click: no post on the clipboard, so it wrote without one."
            : "Last right-click used this post: \(post.prefix(140))"

        let box = ResultBox()
        let level = store.level, voice = store.voice
        Task.detached {
            do {
                let text = try await Enhancer.enhance(post: post, roughMessage: rough, topic: topic,
                                                      level: level, kind: .reply, voice: voice)
                box.finish(.success(text))
            } catch {
                box.finish(.failure(error))
            }
        }

        // Services are synchronous: keep the run loop turning (no semaphore, which would block
        // the main actor work the model needs) until the draft is ready or we give up.
        let giveUp = Date().addingTimeInterval(Self.deadline)
        while box.result == nil, Date() < giveUp {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }

        switch box.result {
        case .success(let text):
            pboard.clearContents()
            pboard.setString(text, forType: .string)
        case .failure(let failure):
            error.pointee = failure.localizedDescription as NSString
        case nil:
            error.pointee = "Apple Intelligence took too long. Try again." as NSString
        }
    }
}

/// Hands the result from the detached task back to the waiting Service call.
nonisolated final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _result: Result<String, Error>?

    var result: Result<String, Error>? {
        lock.lock(); defer { lock.unlock() }
        return _result
    }

    func finish(_ result: Result<String, Error>) {
        lock.lock(); _result = result; lock.unlock()
    }
}
