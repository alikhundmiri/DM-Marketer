import Foundation
import FoundationModels

/// Turns a rough message into a reply with Apple Intelligence on this Mac. Used by the window
/// and by the right-click Service. Same prompt as the iPhone share sheet (Shared/ReplyPrompt).
nonisolated enum Enhancer {

    enum Failure: LocalizedError {
        case unavailable(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .unavailable(let why): "Apple Intelligence isn't available on this Mac (\(why))."
            case .empty: "Apple Intelligence returned nothing. Try again."
            }
        }
    }

    /// Characters of the post or thread sent to the model, to stay inside the 4,096-token window.
    static let conversationLimit = 3000

    static var availabilityProblem: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(let reason): String(describing: reason)
        }
    }

    /// The post as the model will read it. An x.com / twitter.com link is fetched; anything
    /// else is used as the post's text.
    static func conversation(from post: String) async -> String {
        let trimmed = post.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true, TweetFetcher.isTweetURL(url),
           let context = try? await TweetFetcher.fetch(url) {
            return String(context.promptText.prefix(conversationLimit))
        }
        return String(trimmed.prefix(conversationLimit))
    }

    static func enhance(
        post: String,
        roughMessage: String,
        topic: SharedTopic,
        level: PitchLevel,
        kind: DraftKind,
        voice: String
    ) async throws -> String {
        if let problem = availabilityProblem { throw Failure.unavailable(problem) }
        let conversation = await conversation(from: post)
        let allTakes = await TakeStore.shared.takes
        let matched = TakeMatcher.best(for: conversation, draft: roughMessage, in: allTakes)
        let session = LanguageModelSession(instructions: ReplyPrompt.instructions(for: topic.promotionKind))
        let draft = try await ReplyWriter.write(
            session: session,
            conversation: conversation.isEmpty ? "(no post given)" : conversation,
            roughMessage: roughMessage, topic: topic, level: level, kind: kind, voice: voice,
            takes: matched.map(\.text)
        )
        guard !draft.isEmpty else { throw Failure.empty }
        return draft
    }
}
