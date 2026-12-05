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
        case .reply: "a public reply to the post"
        case .dm:    "a private X DM to the post's author"
        case .email: "a reply to the email, friendly and direct, signed off without a name"
        }
    }

    /// Hard length the draft must fit; drafts over it get one "make it shorter" pass.
    var characterLimit: Int {
        switch self {
        case .reply: 240
        case .dm:    280
        case .email: 600
        }
    }

    var lengthRule: String {
        switch self {
        case .reply: "At most 2 short sentences, under 240 characters."
        case .dm:    "At most 3 short sentences, under 280 characters."
        case .email: "3 to 5 short sentences."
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
            "Do not mention or pitch anything I work on, my job or my experience. Focus on the person and what they said."
        case .mention:
            "Mention what I'm promoting once, briefly, only where it fits what they said. No call to action."
        case .pitch:
            "Name what I'm promoting, say in a few words how it helps with what they said, and end with a light invitation to try it."
        }
    }

    private static let key = "pitch-level"
    private static var defaults: UserDefaults? { PendingShareStore.sharedDefaults }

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

    /// Second pass for a draft over the limit.
    static func shortenPrompt(_ draft: String, kind: DraftKind) -> String {
        "Shorten this to under \(kind.characterLimit) characters. Keep the main point and the first person. Output only the text.\n\n\(draft)"
    }

    /// Small models ignore some format rules, so enforce them on the finished draft.
    static func clean(_ draft: String, kind: DraftKind) -> String {
        var text = draft
            .replacingOccurrences(of: " — ", with: ", ")
            .replacingOccurrences(of: "—", with: ", ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if kind != .email {
            text = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        // Drop chatty preambles ("Sure, here is the rewritten message:") and greetings ("Hey Pieter,").
        let preamble = /^(?i)(sure|okay|ok|here is|here's)[^:\n]{0,60}:\s*/
        text = text.replacing(preamble, with: "")
        if kind != .email {
            let greeting = /^(?i)(hey|hi|hello)( [A-Za-z@_]+)?[,!]\s*/
            text = text.replacing(greeting, with: "")
        }
        // Drop a speaker label like "Ali: " that the model sometimes prefixes.
        if let colon = text.firstIndex(of: ":"),
           text.distance(from: text.startIndex, to: colon) <= 20,
           !text[..<colon].contains(" "), !text[..<colon].contains("@") {
            text = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if kind != .email, let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        return text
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

        let isMe = topic.promotionKind == .me
        // On "Just connect" the card is left out: with it in the prompt, the small model pitched it
        // anyway (seen on a job card: "open to relocating" in a plain agreement reply).
        let notesLabel = isMe ? "ABOUT ME (background, only these facts are true)"
            : "WHAT I'M PROMOTING (only these facts are true)"
        var sections: [String] = []
        if isMe || level != .connect {
            sections.append("\(notesLabel):\n\(topic.promptText)")
        }
        if !voiceText.isEmpty {
            sections.append("MY VOICE (write the way I write):\n\(voiceText)")
        }
        sections.append("CONVERSATION:\n\(conversation)")

        if rough.isEmpty {
            sections.append("TASK: Write \(kind.format). React to the specific point they made, then add one useful thought.")
        } else {
            sections.append("MY ROUGH MESSAGE:\n\(rough.prefix(roughMessageLimit))")
            sections.append("""
            TASK: Rewrite my rough message as \(kind.format). React to their point in a few words, \
            then say what my rough message says, in my first person, tighter and clearer. \
            Keep my meaning; don't add a different point.
            """)
        }
        // "Just me" has nothing to sell, so the dial only changes how much I talk about my own work.
        sections.append(isMe
            ? "Mention my own work only if my rough message does."
            : level.instruction)
        sections.append("""
        RULES: \(kind.lengthRule) Don't repeat their words back to them. \
        Never invent facts, clients, projects or numbers that aren't in my notes or my message. \
        No greeting, no name at the start, no sign-off, no markdown.
        """)
        return sections.joined(separator: "\n\n")
    }
}
