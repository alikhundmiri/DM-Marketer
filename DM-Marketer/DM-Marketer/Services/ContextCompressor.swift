import Foundation
import FoundationModels

/// Turns a ramble (voice transcript) or a pasted blob (README, landing page, resume) into a
/// Promotion card that fits the share sheet's budget. Apple's model has a 4,096-token window,
/// so long input is summarised in chunks first, then the notes are condensed into the card.
enum ContextCompressor {
    @Generable
    struct Card {
        @Guide(description: "A short name for the thing being promoted, 1 to 5 words. Use its real name if one is given.")
        var name: String
        @Guide(description: "What it is, who it is for, the problem it solves or what makes it worth a look, and any concrete facts like price, platform, numbers or results. Plain sentences written in first person, as the owner. 60 to 90 words.")
        var summary: String
    }

    struct Result {
        var name: String
        var summary: String
        var link: String
    }

    /// ~1,300 tokens per chunk leaves room for instructions and the notes it writes.
    static let chunkCharacters = 5000
    /// Beyond this we only read the start; a card can't hold more than this anyway.
    static let maxInputCharacters = 30_000

    struct TimedOut: Error {}

    /// Loads the model while the user is still talking or typing, so the first card is quick.
    static func prewarm() {
        guard SystemLanguageModel.default.availability == .available else { return }
        LanguageModelSession().prewarm()
    }

    /// Like `compress`, but gives up after `timeout` so the screen never sits on "Squeezing…".
    static func compress(
        _ raw: String,
        kind: PromotionKind,
        timeout: Duration,
        progress: @MainActor @escaping (Double) -> Void = { _ in }
    ) async throws -> Result {
        try await withThrowingTaskGroup(of: Result.self) { group in
            group.addTask { try await compress(raw, kind: kind, progress: progress) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TimedOut()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TimedOut() }
            return first
        }
    }

    /// `progress` gets 0...1 as chunks finish.
    static func compress(
        _ raw: String,
        kind: PromotionKind,
        progress: @MainActor @escaping (Double) -> Void = { _ in }
    ) async throws -> Result {
        let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxInputCharacters))
        let link = firstLink(in: text)

        var notes = text
        if text.count > chunkCharacters {
            let chunks = split(text, every: chunkCharacters)
            var parts: [String] = []
            for (i, chunk) in chunks.enumerated() {
                parts.append(try await noteDown(chunk, kind: kind))
                await progress(Double(i + 1) / Double(chunks.count + 1))
            }
            notes = parts.joined(separator: "\n")
            if notes.count > chunkCharacters {
                notes = String(notes.prefix(chunkCharacters))
            }
        }

        let session = LanguageModelSession(instructions: """
        You turn what someone said or pasted about \(kind.promptNoun) into a short card that another \
        writer will use to mention it naturally in social media replies. Keep only facts that were given. \
        Never invent names, numbers, prices or features. No hashtags, no emoji, no marketing hype.
        """)
        let response = try await session.respond(
            to: "Here is what they told me about it:\n\n\(notes)",
            generating: Card.self
        )
        let card = response.content
        var summary = card.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.count > ContextBudget.productCardLimit {
            // One "make it shorter" pass before falling back to cutting at a sentence.
            let shorter = try? await LanguageModelSession().respond(
                to: "Rewrite this in under 80 words. Keep every fact, drop filler:\n\n\(summary)"
            ).content
            if let shorter, !shorter.isEmpty { summary = shorter.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        await progress(1)
        return Result(
            name: String(card.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
            summary: fit(summary, to: ContextBudget.productCardLimit),
            link: link
        )
    }

    /// Cuts at the last sentence (or word) end that fits, never mid-word.
    static func fit(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let window = text.prefix(limit)
        if let end = window.lastIndex(where: { ".!?".contains($0) }),
           window.distance(from: window.startIndex, to: end) > limit / 2 {
            return String(window[...end])
        }
        if let space = window.lastIndex(of: " ") { return String(window[..<space]) }
        return String(window)
    }

    private static func noteDown(_ chunk: String, kind: PromotionKind) async throws -> String {
        let session = LanguageModelSession(instructions: """
        Pull out the useful facts about \(kind.promptNoun) from this text: what it is, who it's for, \
        the problem it solves, standout features, results, price. Short bullet points, under 80 words. \
        If the text has nothing useful, reply with nothing.
        """)
        return try await session.respond(to: chunk).content
    }

    /// Splits on paragraph or sentence breaks near the limit, so facts aren't cut in half.
    static func split(_ text: String, every size: Int) -> [String] {
        var chunks: [String] = []
        var rest = Substring(text)
        while rest.count > size {
            let window = rest.prefix(size)
            let cut = window.range(of: "\n", options: .backwards)?.lowerBound
                ?? window.range(of: ". ", options: .backwards)?.upperBound
                ?? window.endIndex
            let piece = rest[rest.startIndex..<cut]
            if piece.isEmpty { break }
            chunks.append(String(piece))
            rest = rest[cut...]
        }
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(String(rest)) }
        return chunks
    }

    static func firstLink(in text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return "" }
        let range = NSRange(text.startIndex..., in: text)
        let url = detector.firstMatch(in: text, range: range)?.url
        guard let url, url.scheme?.hasPrefix("http") == true else { return "" }
        return url.absoluteString
    }
}
