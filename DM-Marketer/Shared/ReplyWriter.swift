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

/// Writes one draft. Shared so the iPhone share sheet and the Mac app behave the same.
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
        let prompt = ReplyPrompt.prompt(kind: kind, level: level, topic: topic, conversation: conversation,
                                        roughMessage: roughMessage, voice: voice)
        var draft: String
        var shortenModel = SystemLanguageModel.default
        do {
            if roughMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft = try await session.respond(to: prompt).content
            } else {
                let parts = try await session.respond(to: prompt, generating: Rewrite.self).content
                draft = parts.reaction.trimmingCharacters(in: .whitespacesAndNewlines) + " "
                    + parts.message.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch LanguageModelSession.GenerationError.guardrailViolation {
            // Apple's safety filter flags ordinary posts (seen on a harmless "offer AI to local
            // businesses for free" tweet). Its permissive setting works for plain text only,
            // so retry once that way.
            shortenModel = SystemLanguageModel(guardrails: .permissiveContentTransformations)
            let retry = LanguageModelSession(model: shortenModel,
                                             instructions: ReplyPrompt.instructions(for: topic.promotionKind))
            draft = try await retry.respond(to: prompt).content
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
