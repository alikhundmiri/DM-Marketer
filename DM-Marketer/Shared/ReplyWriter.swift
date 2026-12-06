import Foundation
import FoundationModels

// Compiled into the iOS app, the Share Extension and the Mac app.

/// With a rough message, the model fills two fields: a short reaction to their post, and the
/// user's own message rewritten. Asking for the message as its own field means the user's point
/// can't get lost, which plain text generation sometimes did (seen on the real model).
@Generable
nonisolated struct Rewrite {
    @Guide(description: "A few words reacting to the specific point in their post. No greeting, no name.")
    var reaction: String

    @Guide(description: "My rough message rewritten in first person: keep its point and any offer, fix the grammar, make it tighter. Add one fact from my notes, such as a name or who it's for, if the instructions allow mentioning it.")
    var message: String
}

/// Writes one draft. Shared so every surface behaves the same.
nonisolated enum ReplyWriter {

    static func write(
        session: LanguageModelSession,
        conversation: String,
        roughMessage: String,
        topic: SharedTopic,
        level: PitchLevel,
        kind: DraftKind,
        voice: String
    ) async throws -> String {
        try await stream(session: session, conversation: conversation, roughMessage: roughMessage,
                         topic: topic, level: level, kind: kind, voice: voice) { _ in }
    }

    /// Like `write`, but hands each partial draft to `onPartial` while the model writes, so the
    /// browser extension can show the reply appearing. Returns the final, cleaned draft.
    static func stream(
        session: LanguageModelSession,
        conversation: String,
        roughMessage: String,
        topic: SharedTopic,
        level: PitchLevel,
        kind: DraftKind,
        voice: String,
        onPartial: @Sendable (String) async -> Void
    ) async throws -> String {
        let prompt = ReplyPrompt.prompt(kind: kind, level: level, topic: topic, conversation: conversation,
                                        roughMessage: roughMessage, voice: voice)
        var draft = ""
        var shortenModel = SystemLanguageModel.default
        do {
            if roughMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for try await snapshot in session.streamResponse(to: prompt) {
                    draft = snapshot.content
                    await onPartial(draft)
                }
            } else {
                for try await snapshot in session.streamResponse(to: prompt, generating: Rewrite.self) {
                    let parts = snapshot.content
                    draft = [parts.reaction, parts.message]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    await onPartial(draft)
                }
            }
        } catch LanguageModelSession.GenerationError.guardrailViolation {
            // Apple's safety filter flags ordinary posts (seen on a harmless "offer AI to local
            // businesses for free" tweet). Its permissive setting works for plain text only,
            // so retry once that way.
            shortenModel = SystemLanguageModel(guardrails: .permissiveContentTransformations)
            let retry = LanguageModelSession(model: shortenModel,
                                             instructions: ReplyPrompt.instructions(for: topic.promotionKind))
            for try await snapshot in retry.streamResponse(to: prompt) {
                draft = snapshot.content
                await onPartial(draft)
            }
        }
        draft = ReplyPrompt.clean(draft, kind: kind)
        try Task.checkCancellation()
        if draft.count > kind.characterLimit {
            // One "make it shorter" pass; the model often overshoots the length rule.
            let shorter = try await LanguageModelSession(model: shortenModel).respond(to: ReplyPrompt.shortenPrompt(draft, kind: kind)).content
            let cleaned = ReplyPrompt.clean(shorter, kind: kind)
            if !cleaned.isEmpty { draft = cleaned }
        }
        return draft
    }
}
