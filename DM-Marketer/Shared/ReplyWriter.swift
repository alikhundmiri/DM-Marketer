import Foundation
import FoundationModels

// Compiled into the iOS app, the Share Extension and the Mac app.

/// With a rough message, the model fills one field: my message, rewritten. Asking for it as a
/// field keeps my point (plain text generation sometimes dropped it). A separate "reaction"
/// field was removed: it produced filler ("Well said.") and was where copying their post began.
@Generable
nonisolated struct Rewrite {
    @Guide(description: "My reply in first person, built from my rough message (and my takes, if given). Keep my point. Never copy sentences from their post.")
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
        voice: String,
        takes: [String] = [],
        examples: [String] = []
    ) async throws -> String {
        try await stream(session: session, conversation: conversation, roughMessage: roughMessage,
                         topic: topic, level: level, kind: kind, voice: voice,
                         takes: takes, examples: examples) { _ in }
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
        takes: [String] = [],
        examples: [String] = [],
        onPartial: @Sendable (String) async -> Void
    ) async throws -> String {
        let prompt = ReplyPrompt.prompt(kind: kind, level: level, topic: topic, conversation: conversation,
                                        roughMessage: roughMessage, voice: voice, takes: takes, examples: examples)
        let options = GenerationOptions(maximumResponseTokens: kind.maxResponseTokens)
        let hasRough = !roughMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var model = SystemLanguageModel.default
        var permissive = false

        /// One try: stream into `draft`, falling back to Apple's permissive filter when its
        /// safety filter wrongly refuses an ordinary post (its permissive setting works for
        /// plain text only).
        func attempt(_ session: LanguageModelSession, _ prompt: String) async throws -> String {
            var draft = ""
            do {
                if hasRough && !permissive {
                    for try await snapshot in session.streamResponse(to: prompt, generating: Rewrite.self, options: options) {
                        draft = snapshot.content.message ?? ""
                        await onPartial(draft)
                    }
                } else {
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        draft = snapshot.content
                        await onPartial(draft)
                    }
                }
            } catch LanguageModelSession.GenerationError.guardrailViolation where !permissive {
                permissive = true
                model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
                return try await attempt(LanguageModelSession(model: model, instructions: ReplyPrompt.instructions(for: topic.promotionKind)), prompt)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // Only possible with a very long post; whatever was written so far is kept.
            } catch LanguageModelSession.GenerationError.decodingFailure {
                // The length cap cut the answer off mid-field; what was written so far is kept.
                // A cut-off answer is a runaway one, which the checks below usually catch.
            }
            return ReplyPrompt.clean(draft, kind: kind)
        }

        var draft = try await attempt(session, prompt)
        try Task.checkCancellation()

        // The copy check: if it repeated their post, try once more in a fresh session with a
        // plain warning; if it copies again, give back my own message, tidied.
        func copiesPost(_ text: String) -> Bool {
            ReplyPrompt.copiesPost(text, post: conversation, roughMessage: roughMessage)
        }
        func dumpsCard(_ text: String) -> Bool {
            ReplyPrompt.dumpsCard(text, card: topic.promotionDescription, roughMessage: roughMessage)
        }
        /// A pasted card is condensed by the shorten pass, which sees only the draft, so it
        /// keeps one or two facts instead of the whole card.
        func condense(_ text: String) async throws -> String {
            let out = try await LanguageModelSession(model: model)
                .respond(to: ReplyPrompt.shortenPrompt(text, kind: kind, target: kind.characterLimit * 3 / 4), options: options).content
            return ReplyPrompt.clean(out, kind: kind)
        }

        if copiesPost(draft) {
            let warned = prompt + "\n\nYour last try copied their post. Write 1 or 2 short sentences from my rough message, in my words."
            draft = try await attempt(LanguageModelSession(model: model, instructions: ReplyPrompt.instructions(for: topic.promotionKind)), warned)
            try Task.checkCancellation()
        }
        if !copiesPost(draft), dumpsCard(draft) {
            draft = try await condense(draft)
            try Task.checkCancellation()
        }
        if copiesPost(draft) || dumpsCard(draft) || draft.isEmpty {
            draft = hasRough ? ReplyPrompt.fallback(roughMessage, kind: kind) : ""
        }

        if draft.count > kind.characterLimit {
            // One "make it shorter" pass; the model often overshoots the length rule.
            let shorter = try await LanguageModelSession(model: model)
                .respond(to: ReplyPrompt.shortenPrompt(draft, kind: kind), options: options).content
            let cleaned = ReplyPrompt.clean(shorter, kind: kind)
            if !cleaned.isEmpty { draft = cleaned }
        }
        return draft
    }
}
