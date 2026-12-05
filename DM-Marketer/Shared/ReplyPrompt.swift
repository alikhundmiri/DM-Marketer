import Foundation

// Compiled into both the app and the Share Extension, so the prompt can be unit tested.

/// What the draft will be pasted into.
nonisolated enum DraftKind: String, CaseIterable, Identifiable {
    case reply = "Tweet reply"
    case dm    = "X DM"
    case email = "Email reply"
    var id: String { rawValue }

    var format: String {
        switch self {
        case .reply: "a public reply to the post, under 240 characters"
        case .dm:    "a private X DM to the post's author, under 280 characters, that references something specific they said"
        case .email: "a reply to the email, 3 to 5 short sentences, friendly and direct, signed off without a name"
        }
    }
}

/// How hard the message pushes what the user promotes. The share sheet's three-step dial.
nonisolated enum PitchLevel: String, CaseIterable, Identifiable {
    case connect, mention, pitch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .connect: "Just connect"
        case .mention: "Mention it"
        case .pitch:   "Pitch it"
        }
    }

    var instruction: String {
        switch self {
        case .connect:
            "Do not mention or pitch what I'm promoting. Use my notes only as background so I sound like I know the topic. Focus on the person and what they said."
        case .mention:
            "Mention what I'm promoting once, briefly, only where it fits what they said. No call to action."
        case .pitch:
            "Name what I'm promoting, say how it helps with what they said, include one concrete detail from my notes as proof, and end with a light invitation to try it."
        }
    }

    private static let key = "pitch-level"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: PendingShareStore.appGroup) }

    /// Remembered between shares. Defaults to the middle step.
    static var lastUsed: PitchLevel {
        get { defaults?.string(forKey: key).flatMap(PitchLevel.init(rawValue:)) ?? .mention }
        set { defaults?.set(newValue.rawValue, forKey: key) }
    }
}

/// Builds the instructions and prompt for one draft. Two modes: the user typed a rough
/// message (we improve it and keep their meaning), or left it empty (we write one).
nonisolated enum ReplyPrompt {
    static let roughMessageLimit = 500

    static func instructions(for kind: PromotionKind) -> String {
        """
        You help me write short, human messages on social media \(kind.promptRole). \
        Write like a real person, not a brand. Be specific to the post and the conversation around it. \
        Use only facts from my notes; never invent numbers, customers, prices or features. \
        No hashtags, no links, no em dashes. Output only the message text.
        """
    }

    static func prompt(
        kind: DraftKind,
        level: PitchLevel,
        topic: SharedTopic,
        conversation: String,
        roughMessage: String,
        voice: String
    ) -> String {
        let rough = roughMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceText = voice.trimmingCharacters(in: .whitespacesAndNewlines)

        var sections = ["MY NOTES (\(topic.promotionKind == .me ? "about me" : "what I'm promoting")):\n\(topic.promptText)"]
        if !voiceText.isEmpty {
            sections.append("MY VOICE (write the way I write):\n\(voiceText)")
        }
        sections.append("CONVERSATION:\n\(conversation)")

        if rough.isEmpty {
            sections.append("TASK: Write \(kind.format).")
        } else {
            sections.append("MY ROUGH MESSAGE:\n\(rough.prefix(roughMessageLimit))")
            sections.append("""
            TASK: Rewrite my rough message as \(kind.format). Keep my meaning, my opinion and my first person. \
            Make it fit what they said, make it clearer, and back it up with a detail from my notes where it helps. \
            Don't add a different point.
            """)
        }
        // "Just me" has nothing to sell, so the dial only changes how much I talk about my own work.
        sections.append(topic.promotionKind == .me
            ? "Talk about my own work only if my rough message does or it clearly helps the conversation."
            : level.instruction)
        return sections.joined(separator: "\n\n")
    }
}
