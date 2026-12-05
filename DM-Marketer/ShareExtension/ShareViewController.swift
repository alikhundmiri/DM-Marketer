import UIKit
import SwiftUI
import UniformTypeIdentifiers
import FoundationModels
import os

// Share sheet entry point: read the post, write the draft right here with Apple Intelligence,
// Copy & close. Devices without Apple Intelligence are told so.

class ShareViewController: UIViewController {

    private let share = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        share.extensionContext = extensionContext

        let host = UIHostingController(rootView: ShareSheetView(share: share))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        share.start(items: extensionContext?.inputItems as? [NSExtensionItem] ?? [])
    }
}

// MARK: - Model

enum DraftKind: String, CaseIterable, Identifiable {
    case reply = "Tweet reply"
    case dm    = "X DM"
    case email = "Email reply"
    var id: String { rawValue }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case reading
        case writing          // Apple model generating in the sheet
        case drafted          // draft ready to copy
        case failed(String)
    }

    /// The user's Topics, copied into the App Group by the app.
    var topics: [SharedTopic] = SharedTopicStore.load()
    var selectedTopicID: UUID?

    var selectedTopic: SharedTopic? {
        topics.first { $0.id == selectedTopicID } ?? topics.first
    }

    weak var extensionContext: NSExtensionContext?

    var phase: Phase = .reading
    var context: PostContext?
    var kind: DraftKind = .reply
    var draft = ""
    var copied = false
    private var countedThisShare = false
    /// Optional steer from the user, e.g. "show empathy, mention X, then pitch".
    var hint = ""
    static let hintLimit = 300
    /// Characters of conversation sent to the model; lowered if the 4,096-token window overflows.
    private var conversationLimit = 3000

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var quotaText: String {
        DraftQuota.isUnlocked ? "" : "\(DraftQuota.remaining) of \(DraftQuota.freeLimit) free drafts left."
    }
    var log: [String] = []

    private let started = Date()
    private var session: LanguageModelSession?
    private var generation: Task<Void, Never>?
    private var appleModelReady: Bool { session != nil }

    // MARK: Flow

    func start(items: [NSExtensionItem]) {
        noteMemory("launch")
        UsageStats.recordActiveDay()
        selectedTopicID = SharedTopicStore.lastUsedID.flatMap { id in topics.first { $0.id == id }?.id } ?? topics.first?.id
        prepareAppleModel()   // prewarm while we fetch the post
        Task {
            let (url, text) = await extractInputs(items)
            do {
                context = try await buildContext(url: url, text: text)
                note("context: \(context!.summary)")
            } catch {
                note("context failed: \(error.localizedDescription)")
                phase = .failed("Couldn't read this post. Check your connection and try again.")
                return
            }
            if topics.isEmpty {
                phase = .failed("Add what you're promoting in SlydeBack first, then share again.")
            } else if appleModelReady {
                startGenerating()
            } else {
                phase = .failed("SlydeBack needs Apple Intelligence (iPhone 15 Pro or newer). Open the app to check your device.")
            }
        }
    }

    private func prepareAppleModel() {
        switch SystemLanguageModel.default.availability {
        case .available:
            note("Apple model: available")
            let session = LanguageModelSession(instructions: Self.instructions(for: selectedTopic))
            session.prewarm()
            self.session = session
        case .unavailable(let reason):
            note("Apple model: unavailable — \(reason)")
        }
    }

    private func extractInputs(_ items: [NSExtensionItem]) async -> (URL?, String) {
        var url: URL?
        var text = ""
        for item in items {
            if let t = item.attributedContentText?.string, !t.isEmpty, text.isEmpty { text = t }
            for provider in item.attachments ?? [] {
                note("attachment types: \(provider.registeredTypeIdentifiers.joined(separator: ", "))")
                if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let u = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                   !u.isFileURL {
                    url = u
                }
                if text.isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let t = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    if let u = URL(string: t.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true {
                        url = url ?? u
                    } else {
                        text = t
                    }
                }
            }
        }
        note("url: \(url?.absoluteString ?? "none"), text: \(text.prefix(120))")
        return (url, text)
    }

    private func buildContext(url: URL?, text: String) async throws -> PostContext {
        if let url, TweetFetcher.isTweetURL(url) {
            let t0 = Date()
            let ctx = try await TweetFetcher.fetch(url)
            note("fetched in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
            kind = .reply
            return ctx
        }
        guard !text.isEmpty else { throw URLError(.zeroByteResource) }
        // Shared text (e.g. selected from an email) — treat as an email to reply to.
        kind = .email
        return PostContext(
            url: url?.absoluteString ?? "",
            platform: "Other",
            thread: [],
            target: PostContext.Post(name: "", handle: "", text: String(text.prefix(4000))),
            quoted: nil
        )
    }

    // MARK: Path A — Apple model in the sheet

    func generate() async {
        guard let session, let context, let topic = selectedTopic else { return }
        if !countedThisShare, !DraftQuota.canDraft {
            phase = .failed("You've used your \(DraftQuota.freeLimit) free drafts. Open SlydeBack to unlock unlimited drafts.")
            return
        }
        SharedTopicStore.lastUsedID = topic.id
        phase = .writing
        draft = ""
        let t0 = Date()
        noteMemory("before generate")
        do {
            for try await snapshot in session.streamResponse(to: Self.prompt(kind: kind, topic: topic, context: context, conversationLimit: conversationLimit, hint: hint)) {
                try Task.checkCancellation()
                draft = snapshot.content
            }
            try Task.checkCancellation()
            note("generated in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
            noteMemory("after generate")
            UsageStats.recordDraft(milliseconds: Int(Date().timeIntervalSince(t0) * 1000))
            if !countedThisShare {
                DraftQuota.consume()
                countedThisShare = true
            }
            phase = .drafted
        } catch is CancellationError {
            return  // Replaced by a newer draft (promotion or format switched).
        } catch let error as LanguageModelSession.GenerationError {
            if Task.isCancelled { return }
            if case .exceededContextWindowSize = error, conversationLimit > 800 {
                // Long thread: retry once with less of it.
                conversationLimit = 800
                self.session = LanguageModelSession(instructions: Self.instructions(for: topic))
                await generate()
                return
            }
            UsageStats.recordError()
            note("generation error: \(error)")
            phase = .failed("Apple Intelligence couldn't write this one. Try again in a moment.")
        } catch {
            if Task.isCancelled { return }
            UsageStats.recordError()
            note("generation error: \(error)")
            phase = .failed("Apple Intelligence couldn't write this one. Try again in a moment.")
        }
    }

    private func startGenerating() {
        generation?.cancel()
        generation = Task { await generate() }
    }

    /// Cancels any draft still streaming and writes a fresh one with the current choices.
    func regenerate() {
        guard context != nil, session != nil else { return }
        UsageStats.recordRewrite()
        // Fresh session per draft — one-shot task, no transcript worth keeping.
        session = LanguageModelSession(instructions: Self.instructions(for: selectedTopic))
        startGenerating()
    }

    func select(_ topic: SharedTopic) {
        guard topic.id != selectedTopic?.id else { return }
        selectedTopicID = topic.id
        regenerate()
    }

    func select(_ newKind: DraftKind) {
        guard newKind != kind else { return }
        kind = newKind
        regenerate()
    }

    func copyAndClose() {
        UIPasteboard.general.string = draft
        copied = true
        UsageStats.recordCopy()
        if let context {
            EngagementInbox.append(PendingEngagement(
                postURL: context.url,
                handle: context.target.handle,
                snippet: String(context.target.text.prefix(140)),
                draft: draft,
                kind: kind.rawValue,
                topicID: selectedTopic?.id
            ))
        }
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            extensionContext?.completeRequest(returningItems: [])
        }
    }

    func close() {
        extensionContext?.completeRequest(returningItems: [])
    }

    // MARK: Prompt

    static func instructions(for topic: SharedTopic?) -> String {
        let role = (topic?.promotionKind ?? .app).promptRole
        return """
        You write short, human replies on social media \(role). \
        Write like a real person, not a brand. Be specific to the post and the conversation around it. \
        No hashtags, no links, no em dashes. Output only the message text.
        """
    }

    static func prompt(kind: DraftKind, topic: SharedTopic, context: PostContext, conversationLimit: Int, hint: String) -> String {
        let format: String
        switch kind {
        case .reply: format = "A public reply to the post. Under 240 characters. Add value first; mention what I'm promoting only if it fits naturally."
        case .dm:    format = "A private X DM to the post's author. Under 280 characters. Reference something specific they said, then a soft mention of what I'm promoting."
        case .email: format = "A reply to the email. 3–5 short sentences, friendly and direct, signed off without a name."
        }
        let voice = VoiceCardStore.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceSection = voice.isEmpty ? "" : "\nMY VOICE (write the way I write):\n\(voice)\n"
        let steer = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        let hintSection = steer.isEmpty ? "" : "\nDIRECTION FROM ME (follow this when writing):\n\(steer.prefix(hintLimit))\n"
        return """
        WHAT I'M PROMOTING:
        \(topic.promptText)
        \(voiceSection)\(hintSection)
        CONVERSATION:
        \(context.promptText.prefix(conversationLimit))

        FORMAT: \(format)
        """
    }

    // MARK: Diagnostics

    func note(_ line: String) {
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        log.append("[\(ms)ms] \(line)")
    }

    func noteMemory(_ label: String) {
        note("MEM \(label): available=\(os_proc_available_memory() / 1_048_576) MB")
    }
}

// MARK: - View

/// Drafts straight away with the last-used promotion; chips switch it. Everything else is behind ⋯.
struct ShareSheetView: View {
    @Bindable var share: ShareModel
    @State private var steering = false
    @State private var showingPost = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if !share.topics.isEmpty, !share.isFailed { promotionPicker }
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("SlydeBack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { share.close() }
                }
                ToolbarItem(placement: .primaryAction) { moreMenu }
            }
            .sheet(isPresented: $steering) { steerSheet }
            .sheet(isPresented: $showingPost) { postSheet }
        }
        .tint(Color(red: 1, green: 45 / 255, blue: 75 / 255))
    }

    // MARK: Promotion

    @ViewBuilder
    private var promotionPicker: some View {
        if share.topics.count == 1, let only = share.topics.first {
            Label("About \(only.name)", systemImage: only.promotionKind.symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("About")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(share.topics) { topic in
                        let selected = topic.id == share.selectedTopic?.id
                        Button { share.select(topic) } label: {
                            Label(topic.name, systemImage: topic.promotionKind.symbol)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: States

    @ViewBuilder
    private var content: some View {
        switch share.phase {
        case .reading:
            status("Reading the post…")

        case .writing, .drafted:
            ScrollView {
                if share.draft.isEmpty {
                    status("Writing…")
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(share.draft)
                        .font(.title3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxHeight: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(spacing: 10) {
                Button { share.copyAndClose() } label: {
                    Label(share.copied ? "Copied, go paste it" : "Copy",
                          systemImage: share.copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(share.phase != .drafted || share.copied)

                Button { share.regenerate() } label: {
                    Label("Another", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .disabled(share.phase != .drafted)

                if !share.quotaText.isEmpty {
                    Text(share.quotaText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
            Button("Close") { share.close() }
                .buttonStyle(.bordered)
        }
    }

    private func status(_ text: String) -> some View {
        Label { Text(text) } icon: { ProgressView() }
            .foregroundStyle(.secondary)
    }

    // MARK: ⋯ menu

    private var moreMenu: some View {
        Menu {
            Picker("Format", selection: Binding(get: { share.kind }, set: { share.select($0) })) {
                ForEach(DraftKind.allCases) { Text($0.rawValue).tag($0) }
            }
            Button { steering = true } label: { Label("Tell it what to say…", systemImage: "text.bubble") }
            Button { showingPost = true } label: { Label("What I read", systemImage: "eye") }
                .disabled(share.context == nil)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(share.phase == .reading)
    }

    private var steerSheet: some View {
        NavigationStack {
            Form {
                TextField("e.g. be kind, mention the free tier", text: $share.hint, axis: .vertical)
                    .lineLimit(1...4)
                    .onChange(of: share.hint) { _, new in
                        if new.count > ShareModel.hintLimit { share.hint = String(new.prefix(ShareModel.hintLimit)) }
                    }
            }
            .navigationTitle("Tell it what to say")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { steering = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Write") {
                        steering = false
                        share.regenerate()
                    }
                    .disabled(share.hint.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.height(220)])
    }

    private var postSheet: some View {
        NavigationStack {
            ScrollView {
                Text(share.context?.promptText ?? "")
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("What I read")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingPost = false } } }
        }
        .presentationDetents([.medium, .large])
    }
}
