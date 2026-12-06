import Foundation

// Compiled into the iOS app, the Share Extension and the Mac app.

/// "Import from your AI": the user copies a prompt into ChatGPT, Claude, Grok or Gemini, which
/// already knows them from past chats. It answers with one JSON block, which they paste back here
/// and we turn into cards and a voice card.
nonisolated enum CardImport {

    enum Assistant: String, CaseIterable, Identifiable {
        case chatGPT, claude, grok, gemini
        var id: String { rawValue }

        var title: String {
            switch self {
            case .chatGPT: "ChatGPT"
            case .claude: "Claude"
            case .grok: "Grok"
            case .gemini: "Gemini"
            }
        }

        var url: URL {
            switch self {
            case .chatGPT: URL(string: "https://chatgpt.com/")!
            case .claude: URL(string: "https://claude.ai/new")!
            case .grok: URL(string: "https://grok.com/")!
            case .gemini: URL(string: "https://gemini.google.com/app")!
            }
        }
    }

    /// The types the assistant may use, from PromotionKind.
    static var typeList: String { PromotionKind.allCases.map(\.rawValue).joined(separator: " | ") }

    static func prompt(for assistant: Assistant) -> String {
        """
        I use SlydeBack, an app that helps me reply to people on X (Twitter) in my own words. \
        It needs a short profile of me and of what I'm working on, so my replies can include real \
        details. Please write that profile.

        Use what you already know about me from our past conversations and your memory of me. \
        If something important is missing, ask me up to 5 short questions first, then write it.

        When you have enough, reply with ONLY this JSON in one code block, and nothing else:

        {
          "slydeback": 1,
          "voice": "How I write: short or long sentences, casual or formal, emoji or not, words I like. 1 to 3 sentences.",
          "takes": [
            "One opinion I hold or a story, example or number I'd use to back up a point, in my words. 1 or 2 sentences."
          ],
          "cards": [
            {
              "type": "me",
              "name": "My name or handle",
              "about": "Who I am, what I work on, what I know well, opinions I hold, what I'm looking for."
            },
            {
              "type": "one of: \(typeList)",
              "name": "Its real name, 1 to 5 words",
              "about": "What it is, who it's for, the problem it solves, and concrete facts like price, platform, numbers or results.",
              "link": "https://... or empty"
            }
          ]
        }

        Rules:
        - One "me" card, plus one card for each project, product, service or goal I'm actively \
        promoting or looking for (at most 5 cards in total). Use "job" if I'm looking for a job.
        - Write each "about" in first person, as me, 60 to 90 words, under 600 characters.
        - "takes": up to 15 of my strongest opinions, stories, examples and numbers, each one on \
        its own, the way I'd say it in a reply. Opinions I've actually voiced, not generic ones.
        - Only facts you know or I told you. Never invent numbers, clients, results or links.
        """
    }

    struct Result: Equatable {
        var cards: [SharedTopic]
        var voice: String
        var takes: [String] = []
    }

    enum Failure: LocalizedError {
        case noJSON, noCards
        var errorDescription: String? {
            switch self {
            case .noJSON: "That doesn't look like the reply from the prompt. Copy the whole reply, including the { and }."
            case .noCards: "The reply has no cards in it. Ask your AI to fill in the cards and paste again."
            }
        }
    }

    private struct Payload: Decodable {
        var voice: String?
        var cards: [Item]?
        var takes: [String]?
    }

    private struct Item: Decodable {
        var type: String?
        var name: String?
        var about: String?
        var link: String?
    }

    static func parse(_ pasted: String) throws -> Result {
        guard let json = jsonObject(in: pasted), let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw Failure.noJSON }

        let cards: [SharedTopic] = (payload.cards ?? []).compactMap { item in
            let name = (item.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let about = (item.about ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !about.isEmpty else { return nil }
            var link = (item.link ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !link.lowercased().hasPrefix("http") { link = "" }
            return SharedTopic(id: UUID(),
                               name: String(name.prefix(60)),
                               promotionDescription: ContextCompressor.fit(about, to: ContextBudget.productCardLimit),
                               link: link,
                               kind: kind(for: item.type).rawValue)
        }
        guard !cards.isEmpty else { throw Failure.noCards }
        let voice = (payload.voice ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let takes = (payload.takes ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 }
            .prefix(Take.importLimit)
            .map { ContextCompressor.fit($0, to: ReplyPrompt.takeCharacterLimit) }
        return Result(cards: cards, voice: String(voice.prefix(ContextBudget.voiceCardLimit)), takes: Array(takes))
    }

    /// The outermost { ... } in the paste, with code fences and curly quotes tolerated.
    static func jsonObject(in text: String) -> String? {
        let straight = text
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        guard let start = straight.firstIndex(of: "{"), let end = straight.lastIndex(of: "}"),
              start < end else { return nil }
        return String(straight[start...end])
    }

    static func kind(for type: String?) -> PromotionKind {
        let key = (type ?? "").lowercased().filter { $0.isLetter }
        if let exact = PromotionKind.allCases.first(where: { $0.rawValue.lowercased() == key }) { return exact }
        switch key {
        case "person", "personal", "personalbrand", "brand", "myself", "profile": return .me
        case "saas", "tool", "software", "startup": return .app
        case "freelance", "consulting", "agency", "service": return .services
        case "jobsearch", "career", "resume", "cv", "role": return .job
        case "newsletter", "podcast", "blog": return .show
        case "course", "workshop": return .event
        case "shop", "store", "ecommerce": return .product
        case "youtube", "channel": return .video
        case "github", "library", "oss": return .openSource
        default: return .other
        }
    }
}
