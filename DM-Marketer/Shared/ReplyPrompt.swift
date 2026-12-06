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

    /// Cap on what the model may write. Without it a looping answer ran until the 4,096-token
    /// window was full and failed (seen on a short, quotable post).
    var maxResponseTokens: Int {
        switch self {
        case .reply: 150
        case .dm:    170
        case .email: 340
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
            "Mention what I'm promoting once, in a few words, tied to their point. No call to action."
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
        You turn my rough notes into a short message on social media, written as me, \(kind.promptRole). \
        My rough message is the content; their post is only context. Never copy or restate sentences from their post. \
        Write like a real person, not a brand. \
        Use only facts from my notes; never invent numbers, customers, prices or features. \
        No hashtags, no links, no em dashes. Output only the message text.
        """
    }

    /// Most takes and past replies that go into one prompt, and the most of each.
    static let takesLimit = 2
    static let takeCharacterLimit = 320
    static let examplesLimit = 2

    /// Second pass for a draft over the limit.
    static func shortenPrompt(_ draft: String, kind: DraftKind, target: Int? = nil) -> String {
        "Shorten this to under \(target ?? kind.characterLimit) characters, at most 2 sentences. Keep the main point and the first person. Output only the text.\n\n\(draft)"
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
        // Hashtags, which the instructions forbid and the model still adds at the end.
        text = text.replacing(/(\s*#\w+)+\s*$/, with: "")
        text = text.replacing(/#(\w)/) { String($0.output.1) }
        if kind != .email {
            // A lone lowercase "i" from a rough message typed fast.
            text = text.replacing(/\bi\b(?=[ '’])/, with: "I")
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
        voice: String,
        takes: [String] = [],
        examples: [String] = []
    ) -> String {
        let rough = roughMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceText = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let takes = takes.map { ContextCompressor.fit($0, to: takeCharacterLimit) }.filter { !$0.isEmpty }.prefix(takesLimit)
        let examples = examples.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(examplesLimit)

        let isMe = topic.promotionKind == .me
        var sections: [String] = []
        // Their post first, labelled as context: the small model copied a short, quotable post
        // into "my" reply when it sat next to the task.
        sections.append("THEIR POST (context only; never quote or restate it):\n\(conversation)")
        // On "Just connect" the card is left out: with it in the prompt, the small model pitched it
        // anyway (seen on a job card: "open to relocating" in a plain agreement reply).
        if isMe || level != .connect {
            let label = isMe ? "ABOUT ME (background, only these facts are true)"
                : "WHAT I'M PROMOTING (only these facts are true)"
            sections.append("\(label):\n\(topic.promptText)")
        }
        if !takes.isEmpty {
            sections.append("MY TAKES (my own opinions and examples; use one if it backs up my point):\n"
                            + takes.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !voiceText.isEmpty {
            sections.append("MY VOICE (write the way I write):\n\(voiceText)")
        }
        if !examples.isEmpty {
            sections.append("REPLIES I POSTED BEFORE (for my style only; don't reuse what they say):\n"
                            + examples.map { "- \($0)" }.joined(separator: "\n"))
        }

        if rough.isEmpty {
            sections.append("TASK: Write \(kind.format). React to the specific point they made, then add one useful thought\(takes.isEmpty ? "" : ", from my takes if one fits").")
        } else {
            sections.append("MY ROUGH MESSAGE:\n\(rough.prefix(roughMessageLimit))")
            sections.append("""
            TASK: Turn my rough message into \(kind.format), in my first person. \
            Keep my point and my words where they work; make it tighter and clearer. \
            \(takes.isEmpty ? "" : "If one of my takes backs up my point, use its example. ")\
            Don't add a different point.
            """)
        }
        // "Just me" has nothing to sell, so the dial only changes how much I talk about my own work.
        sections.append(isMe
            ? "Mention my own work only if my rough message does."
            : level.instruction)
        sections.append("""
        RULES: \(kind.lengthRule) Never copy sentences from their post. \
        Never invent facts, clients, projects or numbers that aren't in my notes or my message. \
        No greeting, no name at the start, no sign-off, no markdown.
        """)
        return sections.joined(separator: "\n\n")
    }

    // MARK: Copy check

    /// True when the draft is built from their post rather than my message: it shares three or
    /// more three-word phrases with the post (or a quarter of its phrases) that aren't in my own
    /// message. The small model does this when a post is short and quotable, sometimes word for
    /// word, sometimes reshuffled ("AI isn't slop. It's a tool. That's the rebellion."), and no
    /// prompt wording stopped it, so it's checked in code.
    static func copiesPost(_ draft: String, post: String, roughMessage: String) -> Bool {
        let theirs = shingles(post, run: 3)
        let mine = shingles(roughMessage, run: 3)
        let drafted = shingles(draft, run: 3)
        guard !theirs.isEmpty, !drafted.isEmpty else { return false }
        let copied = drafted.filter { theirs.contains($0) && !mine.contains($0) }.count
        return copied >= 3 || Double(copied) / Double(drafted.count) >= 0.25 && copied >= 2
    }

    /// True when the draft pastes my card instead of using one fact from it: three or more
    /// six-word runs from the card that aren't in my message (seen: a whole CV in a reply).
    static func dumpsCard(_ draft: String, card: String, roughMessage: String) -> Bool {
        let source = shingles(card, run: 6)
        let mine = shingles(roughMessage, run: 6)
        return shingles(draft, run: 6).filter { source.contains($0) && !mine.contains($0) }.count >= 3
    }

    private static func shingles(_ text: String, run: Int) -> Set<String> {
        let words = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") })
            .map(String.init)
        guard words.count >= run else { return [] }
        return Set((0...(words.count - run)).map { words[$0..<($0 + run)].joined(separator: " ") })
    }

    /// Last resort when every try copied their post: my own message, tidied.
    /// Notes to the AI in angle brackets ("<compare this to something>") are dropped.
    static func fallback(_ roughMessage: String, kind: DraftKind) -> String {
        let withoutNotes = roughMessage
            .replacing(/<[^>]*>/, with: "")
            .replacing(/\s*\.{3}\s*$/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean(String(withoutNotes.prefix(kind.characterLimit)), kind: kind)
    }
}
