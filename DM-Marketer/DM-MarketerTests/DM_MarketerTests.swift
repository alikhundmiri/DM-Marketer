import Testing
import Foundation
@testable import DM_Marketer

struct ContextCardTests {

    @Test func productCardIsCappedInThePrompt() {
        let topic = SharedTopic(
            id: UUID(), name: "Invoicer",
            promotionDescription: String(repeating: "z", count: 2000),
            link: "https://example.com"
        )
        let text = topic.promptText
        #expect(text.contains("Invoicer (an app): "))
        #expect(text.filter { $0 == "z" }.count == ContextBudget.productCardLimit)
        #expect(text.contains("https://example.com"))
    }

    @Test func linkIsOmittedWhenEmpty() {
        let topic = SharedTopic(id: UUID(), name: "X", promotionDescription: "y", link: "")
        #expect(!topic.promptText.contains("Link"))
    }

    @Test func cardsFitTheModelWindowWithRoomToSpare() {
        // Rough 4 characters per token; the window is 4,096 tokens for instructions, prompt and output.
        let cards = ContextBudget.productCardLimit + ContextBudget.voiceCardLimit
        let conversation = 3000
        let instructionsAndFormat = 800
        let promptTokens = (cards + conversation + instructionsAndFormat) / 4
        #expect(promptTokens < 4096 - 512)
    }
}

struct PostContextTests {

    private func post(_ handle: String, _ text: String) -> PostContext.Post {
        PostContext.Post(name: handle.capitalized, handle: handle, text: text)
    }

    @Test func promptTextOrdersThreadTargetAndQuote() {
        let ctx = PostContext(
            url: "https://x.com/a/status/1", platform: "twitter",
            thread: [post("a", "first")],
            target: post("b", "second"),
            quoted: post("c", "third")
        )
        let text = ctx.promptText
        let first = text.range(of: "first")!.lowerBound
        let second = text.range(of: "second")!.lowerBound
        let third = text.range(of: "third")!.lowerBound
        #expect(first < second && second < third)
    }

    @Test func titleFallsBackToByline() {
        let ctx = PostContext(url: "", platform: "other", thread: [], target: post("b", ""), quoted: nil)
        #expect(ctx.title == "Post by @b")
    }

    @Test func summaryMentionsThreadAndQuote() {
        let ctx = PostContext(
            url: "", platform: "other",
            thread: [post("a", "x"), post("a", "y")],
            target: post("b", "z"),
            quoted: post("c", "q")
        )
        #expect(ctx.summary.contains("2 earlier"))
        #expect(ctx.summary.contains("quotes"))
    }
}

struct QuotaTests {

    @Test func unlockedAlwaysCanDraft() {
        let was = DraftQuota.isUnlocked
        defer { DraftQuota.isUnlocked = was }
        DraftQuota.isUnlocked = true
        #expect(DraftQuota.canDraft)
    }

    @Test func remainingNeverGoesNegative() {
        #expect(DraftQuota.remaining >= 0)
        #expect(DraftQuota.remaining <= DraftQuota.freeLimit)
    }

    @Test func engagementStartsWithoutAReply() {
        let item = PendingEngagement(postURL: "u", handle: "h", snippet: "s", draft: "d", kind: "Tweet reply")
        let engagement = Engagement(item)
        #expect(!engagement.gotReply)
        #expect(engagement.id == item.id)
    }
}

struct PromotionInputTests {

    @Test func oldSharedTopicsWithoutKindStillDecode() throws {
        let json = #"[{"id":"7D0C7E8E-2C55-4C55-9A3B-4A0C0A0C0A0C","name":"A","promotionDescription":"b","link":""}]"#
        let topics = try JSONDecoder().decode([SharedTopic].self, from: Data(json.utf8))
        #expect(topics.first?.promotionKind == .app)
    }

    @Test func kindShowsUpInThePrompt() {
        let topic = SharedTopic(id: UUID(), name: "Ali", promotionDescription: "iOS dev", link: "", kind: PromotionKind.job.rawValue)
        #expect(topic.promptText.hasPrefix("Ali (a person looking for work): "))
    }

    @Test func fitCutsAtASentenceAndNeverMidWord() {
        let text = "First sentence is here. Second one is a bit longer than the first. Third never fits"
        let cut = ContextCompressor.fit(text, to: 70)
        #expect(cut == "First sentence is here. Second one is a bit longer than the first.")
        let words = ContextCompressor.fit("alpha beta gamma delta", to: 13)
        #expect(words == "alpha beta")
        #expect(ContextCompressor.fit("short", to: 600) == "short")
    }

    @Test func splitKeepsAllTextAndRespectsTheLimit() {
        let paragraph = String(repeating: "word ", count: 60) + "end.\n"
        let text = String(repeating: paragraph, count: 40)
        let chunks = ContextCompressor.split(text, every: 1000)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.count <= 1000 })
        #expect(chunks.joined() == text)
    }

    @Test func firstLinkIsFound() {
        #expect(ContextCompressor.firstLink(in: "check https://slydeback.app/now ok") == "https://slydeback.app/now")
        #expect(ContextCompressor.firstLink(in: "no link here").isEmpty)
    }

    @Test func pageTextKeepsTitleAndDropsScripts() {
        let html = """
        <html><head><title>Invoicely &amp; Co</title><meta name="description" content="Invoices in 10 seconds">
        <script>var x = 1;</script><style>p{}</style></head><body><nav>Home</nav><h1>Get paid</h1><p>Fast.</p></body></html>
        """
        let text = PageText.plainText(fromHTML: html)
        #expect(text.hasPrefix("Invoicely & Co\nInvoices in 10 seconds"))
        #expect(text.contains("Get paid"))
        #expect(!text.contains("var x"))
        #expect(!text.contains("Home"))
    }
}

struct ReplyPromptTests {
    let app = SharedTopic(id: UUID(), name: "Invoicer", promotionDescription: "Chases unpaid invoices. $9 once.", link: "")
    let me = SharedTopic(id: UUID(), name: "Ali", promotionDescription: "iOS dev, on-device AI", link: "", kind: PromotionKind.me.rawValue)

    @Test func roughMessageIsRewrittenNotReplaced() {
        let p = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "post",
                                   roughMessage: "  try my app, its cheap  ", voice: "")
        #expect(p.contains("MY ROUGH MESSAGE:\ntry my app, its cheap"))
        #expect(p.contains("Turn my rough message into a public reply"))
        #expect(p.contains("Keep my point"))
    }

    @Test func emptyMessageWritesOneFromScratch() {
        let p = ReplyPrompt.prompt(kind: .dm, level: .pitch, topic: app, conversation: "post", roughMessage: " ", voice: "")
        #expect(!p.contains("ROUGH MESSAGE"))
        #expect(p.contains("TASK: Write a private X DM"))
    }

    @Test func dialChangesHowHardItSells() {
        let connect = ReplyPrompt.prompt(kind: .reply, level: .connect, topic: app, conversation: "", roughMessage: "hi", voice: "")
        let pitch = ReplyPrompt.prompt(kind: .reply, level: .pitch, topic: app, conversation: "", roughMessage: "hi", voice: "")
        #expect(connect.contains("Do not mention or pitch"))
        #expect(pitch.contains("invitation to try it"))
    }

    @Test func justMeNeverPitches() {
        let p = ReplyPrompt.prompt(kind: .reply, level: .pitch, topic: me, conversation: "", roughMessage: "hi", voice: "")
        #expect(!p.contains("invitation to try it"))
        #expect(p.contains("ABOUT ME (background"))
    }

    @Test func roughMessageIsCapped() {
        let long = String(repeating: "a", count: 2000)
        let p = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "", roughMessage: long, voice: "")
        #expect(p.filter { $0 == "a" }.count < ReplyPrompt.roughMessageLimit + 50)
    }

    @Test func voiceAppearsOnlyWhenSet() {
        let with = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "", roughMessage: "", voice: "lowercase, short")
        let without = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "", roughMessage: "", voice: "")
        #expect(with.contains("MY VOICE"))
        #expect(!without.contains("MY VOICE"))
    }

    @Test func cleanStripsPreamblesGreetingsAndMarkdown() {
        #expect(ReplyPrompt.clean("Sure, here is the rewritten message: I built **this**.", kind: .reply) == "I built this.")
        #expect(ReplyPrompt.clean("Hey Pieter, you're right.\n\nAI is hard.", kind: .reply) == "You're right. AI is hard.")
        #expect(ReplyPrompt.clean("Ali: so true", kind: .dm) == "So true")
        #expect(ReplyPrompt.clean("Fair point — mostly.", kind: .reply) == "Fair point, mostly.")
    }

    @Test func cleanKeepsEmailParagraphs() {
        #expect(ReplyPrompt.clean("Thanks for this.\n\nHappy to help.", kind: .email).contains("\n"))
    }

    @Test func connectLeavesTheCardOut() {
        let p = ReplyPrompt.prompt(kind: .reply, level: .connect, topic: app, conversation: "", roughMessage: "", voice: "")
        #expect(!p.contains("WHAT I'M PROMOTING"))
        #expect(!p.contains(app.promotionDescription))
    }

    @Test func instructionsForbidInventedFacts() {
        #expect(ReplyPrompt.instructions(for: .app).contains("never invent"))
    }

    @Test func theirPostComesFirstAsContext() {
        let p = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "@a: AI is a tool",
                                   roughMessage: "hi there", voice: "")
        #expect(p.hasPrefix("THEIR POST (context only; never quote or restate it):\n@a: AI is a tool"))
        #expect(p.contains("Never copy sentences from their post"))
    }

    @Test func takesAndPastRepliesAppearOnlyWhenGiven() {
        let with = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "", roughMessage: "hi there",
                                      voice: "", takes: ["Slop is old.", "Second take.", "Third is dropped."],
                                      examples: ["my old reply"])
        let without = ReplyPrompt.prompt(kind: .reply, level: .mention, topic: app, conversation: "", roughMessage: "hi there", voice: "")
        #expect(with.contains("MY TAKES"))
        #expect(with.contains("- Slop is old."))
        #expect(!with.contains("Third is dropped."))
        #expect(with.contains("If one of my takes backs up my point"))
        #expect(with.contains("REPLIES I POSTED BEFORE"))
        #expect(!without.contains("MY TAKES"))
        #expect(!without.contains("REPLIES I POSTED BEFORE"))
    }
}

struct CopyCheckTests {
    let post = "We use AI. We're not sorry. AI isn't slop, and it isn't a shortcut to bad work. It's a tool."

    @Test func catchesARunCopiedFromThePost() {
        #expect(ReplyPrompt.copiesPost("Well said. AI isn't slop, and it isn't a shortcut. I agree.",
                                       post: post, roughMessage: "slop existed before AI"))
    }

    @Test func curlyApostrophesStillCount() {
        #expect(ReplyPrompt.copiesPost("AI isn\u{2019}t slop, and it isn\u{2019}t fine", post: post, roughMessage: ""))
    }

    @Test func wordsFromMyOwnMessageAreAllowed() {
        #expect(!ReplyPrompt.copiesPost("Like they said, it isn't a shortcut to bad work, but slop is old.",
                                        post: post, roughMessage: "it isn't a shortcut to bad work, slop is old"))
    }

    @Test func aFreshReplyPasses() {
        #expect(!ReplyPrompt.copiesPost("Slop is old. Content farms were pumping it out long before AI.",
                                        post: post, roughMessage: "people speak of slop as if it didn't exist before AI"))
    }

    @Test func catchesAReshuffledCopy() {
        let rebel = "We use AI. We're not sorry. AI isn't slop, and it isn't a shortcut to bad work. It's a tool. It lets a small studio take on the giants. That's the rebellion"
        #expect(ReplyPrompt.copiesPost("AI isn't slop. It's a tool. That's the rebellion.", post: rebel, roughMessage: "slop existed before AI"))
    }

    @Test func catchesACardDump() {
        let card = "I work across customer success, solutions engineering and voice AI deployment for clients like Swiggy, Flipkart, Amazon and HDFC Bank. I write production call prompts, evaluation frameworks and multilingual agents."
        #expect(ReplyPrompt.dumpsCard("True. I work across customer success, solutions engineering and voice AI deployment for clients like Swiggy, Flipkart, Amazon and HDFC Bank.", card: card, roughMessage: "true"))
        #expect(!ReplyPrompt.dumpsCard("True, I've seen this deploying voice AI for Swiggy.", card: card, roughMessage: "true"))
    }

    @Test func cleanDropsHashtagsAndFixesLoneI() {
        #expect(ReplyPrompt.clean("Join the beta and tell me what you think! #iOS #X #Beta", kind: .reply) == "Join the beta and tell me what you think!")
        #expect(ReplyPrompt.clean("same, i built a #SwiftUI thing", kind: .reply) == "Same, I built a SwiftUI thing")
    }

    @Test func fallbackIsMyMessageTidied() {
        #expect(ReplyPrompt.fallback("people speak of slop as if it was new", kind: .reply) == "People speak of slop as if it was new")
        #expect(ReplyPrompt.fallback("slop is old... <compare it to something>", kind: .reply) == "Slop is old")
    }
}

struct TakeMatcherTests {
    let takes = [
        "Slop is old. Before AI we had SEO content farms, listicles, stock photo filler and asset-flip games on Steam.",
        "I keep a context doc for every agent I run. Most bad AI output is bad context, not a bad model.",
        "Prayer apps send notifications you swipe away. Real alarms get people to pray on time.",
    ].map { Take(text: $0, source: .typed) }

    @Test func findsTheTakeThatShareARareWord() {
        let best = TakeMatcher.best(for: "AI isn't slop, and it isn't a shortcut to bad work.",
                                    draft: "people speak of slop as if it didn't exist before AI", in: takes)
        #expect(best.first?.text.hasPrefix("Slop is old") == true)
    }

    @Test func unrelatedPostsGetNothing() {
        #expect(TakeMatcher.best(for: "Messi or Ronaldo? Settle it.", draft: "messi easily", in: takes).isEmpty)
    }

    @Test func noTakesNoMatch() {
        #expect(TakeMatcher.best(for: "anything", draft: "at all", in: []).isEmpty)
    }
}

struct CardImportTests {

    /// How ChatGPT and Claude usually answer: a sentence, then a fenced block.
    let reply = """
    Here's your SlydeBack profile:

    ```json
    {
      "slydeback": 1,
      "voice": "Short, plain sentences. Casual, no emoji.",
      "cards": [
        {"type": "me", "name": "Ali", "about": "I build AI voice agents and iOS apps."},
        {"type": "app", "name": "SlydeBack", "about": "An app that turns rough replies into good ones.", "link": "https://slydeback.alicodermaker.com"},
        {"type": "Job search", "name": "PM role", "about": "Looking for a product role in Switzerland.", "link": "none"},
        {"type": "app", "name": "", "about": "no name, dropped"}
      ],
      "takes": ["Slop existed long before AI: content farms, SEO spam.", "too short"]
    }
    ```

    Let me know if you want changes!
    """

    @Test func readsCardsAndVoiceFromAFencedReply() throws {
        let result = try CardImport.parse(reply)
        #expect(result.cards.map(\.name) == ["Ali", "SlydeBack", "PM role"])
        #expect(result.cards.map(\.promotionKind) == [.me, .app, .job])
        #expect(result.cards[1].link == "https://slydeback.alicodermaker.com")
        #expect(result.cards[2].link == "")
        #expect(result.voice == "Short, plain sentences. Casual, no emoji.")
        #expect(result.takes == ["Slop existed long before AI: content farms, SEO spam."])
    }

    @Test func curlyQuotesStillParse() throws {
        let curly = "{\u{201C}cards\u{201D}: [{\u{201C}type\u{201D}: \u{201C}me\u{201D}, \u{201C}name\u{201D}: \u{201C}Ali\u{201D}, \u{201C}about\u{201D}: \u{201C}Builder.\u{201D}}]}"
        #expect(try CardImport.parse(curly).cards.count == 1)
    }

    @Test func longAboutIsCappedAndUnknownTypeIsOther() throws {
        let long = String(repeating: "word ", count: 300)
        let result = try CardImport.parse("{\"cards\": [{\"type\": \"spaceship\", \"name\": \"X\", \"about\": \"\(long)\"}]}")
        #expect(result.cards[0].promotionDescription.count <= ContextBudget.productCardLimit)
        #expect(result.cards[0].promotionKind == .other)
    }

    @Test func plainTextIsRejected() {
        #expect(throws: CardImport.Failure.self) { try CardImport.parse("Sure! What would you like to know?") }
        #expect(throws: CardImport.Failure.self) { try CardImport.parse("{\"cards\": []}") }
    }

    @Test func promptAsksForJSONAndListsEveryType() {
        let prompt = CardImport.prompt(for: .claude)
        #expect(prompt.contains("ONLY this JSON"))
        for kind in PromotionKind.allCases { #expect(prompt.contains(kind.rawValue)) }
    }
}
