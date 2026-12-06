import Foundation
import NaturalLanguage
import FoundationModels

// Compiled into the iOS app, the Share Extension and the Mac app.

/// One thing the user thinks or knows, in their own words: an opinion, a story, an example, a
/// number. Apple's small model writes well when it has the user's material and badly when it
/// has to invent an argument, so these are what a short rough message gets filled in from.
nonisolated struct Take: Codable, Identifiable, Hashable {
    enum Source: String, Codable {
        case posted     // a reply the user posted on X
        case spoken     // from talking in the Mac app
        case typed      // typed or pasted in the Mac app
        case imported   // from the ChatGPT / Claude / Grok / Gemini import
    }

    var id = UUID()
    var text: String
    var source: Source
    var created = Date()
    /// For a posted reply: the start of the post it answered, which helps matching.
    var repliedTo = ""

    static let importLimit = 20
    /// Posted replies kept; the oldest go first. Takes the user added are never dropped.
    static let postedLimit = 400
}

/// Picks the takes that fit a post and draft, on this device. Shared distinctive words do the
/// work: a word that's rare across the user's takes ("slop") counts for a lot, a common one for
/// little. Apple's sentence embedding only adds a small bonus: on its own it ranked an unrelated
/// take above the obvious one.
nonisolated enum TakeMatcher {
    /// Score a take needs: about one shared rare word.
    static let minScore = 2.0

    static func best(for post: String, draft: String, in takes: [Take], limit: Int = ReplyPrompt.takesLimit) -> [Take] {
        guard !takes.isEmpty else { return [] }
        let query = String(post.prefix(800)) + "\n" + draft
        let queryWords = keywords(query)
        let draftWords = keywords(draft)
        guard !queryWords.isEmpty else { return [] }
        let takeWords = takes.map { keywords($0.text + " " + $0.repliedTo) }
        var documentFrequency: [String: Int] = [:]
        for words in takeWords { for w in words { documentFrequency[w, default: 0] += 1 } }
        let n = Double(takes.count)
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)

        let scored: [(Take, Double)] = zip(takes, takeWords).compactMap { take, words in
            let shared = queryWords.intersection(words)
            guard !shared.isEmpty else { return nil }
            // Words from my own draft count more: they're what I'm trying to say.
            var score = shared.reduce(0.0) { total, word in
                let weight = log((n + 1) / Double(documentFrequency[word, default: 0] + 1)) + 1
                return total + weight * (draftWords.contains(word) ? 1.5 : 1)
            }
            if let d = embedding?.distance(between: query, and: take.text, distanceType: .cosine) {
                score += max(0, 1.15 - d) * 3
            }
            return score >= minScore ? (take, score) : nil
        }
        // A second take only if it's nearly as good as the best: a weak extra one just distracts.
        let sorted = scored.sorted { $0.1 > $1.1 }
        guard let top = sorted.first?.1 else { return [] }
        return sorted.prefix(limit).filter { $0.1 >= top * 0.75 }.map(\.0)
    }

    /// Lemmatised, lowercased nouns of 3+ letters. Nouns carry the topic ("slop", "context",
    /// "app"); adjectives and verbs ("bad", "keep") matched unrelated takes.
    static func keywords(_ text: String) -> Set<String> {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = text
        var out = Set<String>()
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitPunctuation, .omitWhitespace, .omitOther]) { tag, range in
            guard tag == .noun else { return true }
            let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
            let word = (lemma ?? String(text[range])).lowercased()
                .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if word.count >= 3, word.contains(where: \.isLetter), !stopwords.contains(word) { out.insert(word) }
            return true
        }
        return out
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had", "her", "was",
        "one", "our", "out", "has", "him", "his", "how", "its", "may", "new", "now", "see", "who",
        "did", "get", "got", "let", "say", "she", "too", "use", "way", "why", "yes", "yet", "own",
        "this", "that", "with", "from", "have", "they", "them", "their", "there", "what", "when",
        "where", "which", "about", "would", "could", "should", "just", "like", "your", "yours",
        "been", "were", "will", "into", "than", "then", "more", "most", "some", "only", "also",
        "very", "really", "even", "much", "many", "make", "does", "being", "people", "thing",
        "here", "because", "over", "after", "before", "still", "know", "think", "want", "need",
        "good", "great", "lot", "every", "agree", "true", "exactly", "same", "right", "well",
        "person", "time", "day", "week", "year", "way", "lot", "kind", "something", "anything",
        "it's", "don't", "can't", "isn't", "didn't", "i'm", "i've", "that's", "go", "be", "do",
    ]
}

/// Splits a ramble (spoken or pasted) into separate takes, keeping the user's words.
nonisolated enum TakeSplitter {
    @Generable
    struct TakeList {
        @Guide(description: "Each separate opinion, story, example or number I mentioned, as one or two sentences in my own words, first person. Keep my wording; fix only obvious speech errors.", .maximumCount(10))
        var takes: [String]
    }

    /// Short text stays one take. Longer text is split by the model; if that fails, it's kept whole.
    static func split(_ text: String) async -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.count > 280, SystemLanguageModel.default.isAvailable else {
            return [ContextCompressor.fit(trimmed, to: ReplyPrompt.takeCharacterLimit * 2)]
        }
        let session = LanguageModelSession(instructions: "You split my notes into separate points. Never add anything I didn't say.")
        let parts = (try? await session.respond(to: "My notes:\n\(trimmed.prefix(3000))", generating: TakeList.self).content.takes) ?? []
        let cleaned = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 12 }
        return cleaned.isEmpty ? [ContextCompressor.fit(trimmed, to: ReplyPrompt.takeCharacterLimit * 2)] : cleaned
    }
}
