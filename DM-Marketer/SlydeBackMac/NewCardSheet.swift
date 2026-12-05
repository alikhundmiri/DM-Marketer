import SwiftUI
import AppKit

/// Adding a card: import everything from ChatGPT / Claude / Grok / Gemini, or pick a template
/// and talk (or paste) instead of filling in fields.
struct NewCardSheet: View {
    var store: CardStore
    var startWithImport = false
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Step] = []

    enum Step: Hashable {
        case importer
        case compose(PromotionKind)
        case review(SharedTopic)
    }

    /// The templates shown first; the rest sit behind "Something else".
    static let templates: [(PromotionKind, String, String)] = [
        (.me, "Personal brand", "Grow your name on X: who you are, what you know, what you think."),
        (.app, "My app", "An app or SaaS you're building."),
        (.job, "Job search", "Your experience and the role you want."),
        (.services, "My services", "Freelance, consulting or an agency."),
        (.product, "Product or shop", "Something people can buy."),
        (.show, "Newsletter or podcast", "Something people can follow."),
    ]

    var body: some View {
        NavigationStack(path: $path) {
            start
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .importer:
                        ImportView(store: store) { dismiss() }
                    case .compose(let kind):
                        ComposeCardView(kind: kind) { path.append(.review($0)) }
                    case .review(let card):
                        CardEditor(card: card) { store.upsert($0) }
                    }
                }
        }
        .frame(width: 560, height: 600)
        .onAppear { if startWithImport { path = [.importer] } }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button { path.append(.importer) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "square.and.arrow.down.on.square").font(.title)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Import from your AI").font(.headline)
                            Text("ChatGPT, Claude, Grok or Gemini already know you. Copy one prompt, paste back the answer, and all your cards are made.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                    .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)

                Text("Or start from a template, then talk or paste").font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(Self.templates, id: \.0) { kind, title, line in
                        tile(kind, title: title, line: line)
                    }
                }
                Menu("Something else") {
                    ForEach(PromotionKind.allCases.filter { k in !Self.templates.contains { $0.0 == k } }) { kind in
                        Button { path.append(.compose(kind)) } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                }
                .fixedSize()
            }
            .padding(20)
        }
        .navigationTitle("Add a card")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
    }

    private func tile(_ kind: PromotionKind, title: String, line: String) -> some View {
        Button { path.append(.compose(kind)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: kind.symbol).font(.title2).foregroundStyle(.tint)
                Text(title).font(.headline)
                Text(line).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .padding(12)
            .contentShape(Rectangle())
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Talk or paste, then Apple Intelligence writes the card

struct ComposeCardView: View {
    let kind: PromotionKind
    let onCard: (SharedTopic) -> Void

    @State private var voice = VoiceCapture()
    @State private var raw = ""
    @State private var working = false
    @State private var errorText: String?

    private var shown: String { voice.isRecording ? joined(raw, voice.text) : raw }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(kind.title, systemImage: kind.symbol).font(.title3.weight(.semibold))
            Text("Talk for a minute, or paste anything about it: a resume, a landing page, a LinkedIn About, an old tweet. Cover: \(kind.hint.lowercased())")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button(action: toggleRecording) {
                    Label(voice.isRecording ? "Stop" : "Talk about it",
                          systemImage: voice.isRecording ? "stop.circle.fill" : "mic.fill")
                        .frame(minWidth: 130)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(voice.isPreparing || working)
                if voice.isRecording {
                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative)
                        .foregroundStyle(.tint)
                    Text("Listening… speech stays on this Mac").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Paste") {
                    if let clip = NSPasteboard.general.string(forType: .string) { raw = joined(raw, clip) }
                }
            }

            TextEditor(text: Binding(get: { shown }, set: { if !voice.isRecording { raw = $0 } }))
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))

            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }

            HStack {
                Button("Skip, I'll type it") {
                    onCard(SharedTopic(id: UUID(), name: "", promotionDescription: raw, link: "", kind: kind.rawValue))
                }
                .buttonStyle(.link)
                Spacer()
                if working { ProgressView().controlSize(.small); Text("Writing your card…").font(.caption) }
                Button("Make my card", action: make)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(working || shown.trimmingCharacters(in: .whitespacesAndNewlines).count < 20)
            }
        }
        .padding(20)
        .navigationTitle("New card")
        .onAppear {
            voice.prepare()
            ContextCompressor.prewarm()
        }
        .onDisappear { if voice.isRecording { Task { await voice.stop() } } }
    }

    private func joined(_ a: String, _ b: String) -> String {
        [a.trimmingCharacters(in: .whitespacesAndNewlines), b.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func toggleRecording() {
        errorText = nil
        Task {
            if voice.isRecording {
                await voice.stop()
                raw = joined(raw, voice.text)
                voice.reset()
            } else {
                do { try await voice.start() } catch { errorText = error.localizedDescription }
            }
        }
    }

    private func make() {
        working = true
        errorText = nil
        Task {
            if voice.isRecording {
                await voice.stop()
                raw = joined(raw, voice.text)
                voice.reset()
            }
            do {
                let result = try await ContextCompressor.compress(raw, kind: kind, timeout: .seconds(120))
                onCard(SharedTopic(id: UUID(), name: result.name, promotionDescription: result.summary,
                                   link: result.link, kind: kind.rawValue))
            } catch is ContextCompressor.TimedOut {
                errorText = "That took too long. Try a shorter text, or skip and type it."
            } catch {
                errorText = error.localizedDescription
            }
            working = false
        }
    }
}

// MARK: - Import from ChatGPT / Claude / Grok / Gemini

struct ImportView: View {
    var store: CardStore
    let onDone: () -> Void

    @State private var assistant: CardImport.Assistant = .chatGPT
    @State private var copied = false
    @State private var pasted = ""
    @State private var result: CardImport.Result?
    @State private var errorText: String?
    @State private var showPrompt = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                step(1, "Pick the AI you use most") {
                    Picker("", selection: $assistant) {
                        ForEach(CardImport.Assistant.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                step(2, "Copy the prompt and paste it into \(assistant.title)") {
                    HStack {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CardImport.prompt(for: assistant), forType: .string)
                            copied = true
                            NSWorkspace.shared.open(assistant.url)
                        } label: {
                            Label(copied ? "Copied, opening \(assistant.title)…" : "Copy prompt & open \(assistant.title)",
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                        Button(showPrompt ? "Hide prompt" : "See the prompt") { showPrompt.toggle() }
                            .buttonStyle(.link)
                    }
                    if showPrompt {
                        Text(CardImport.prompt(for: assistant))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text("It may ask you a few questions first. Answer them, then copy its whole reply.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                step(3, "Paste its reply here") {
                    HStack {
                        Button("Paste reply") {
                            pasted = NSPasteboard.general.string(forType: .string) ?? ""
                        }
                        Spacer()
                    }
                    TextEditor(text: $pasted)
                        .font(.caption.monospaced())
                        .frame(height: 90)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red).font(.callout)
                    }
                }

                if let result {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Found \(result.cards.count) card\(result.cards.count == 1 ? "" : "s")").font(.headline)
                        ForEach(result.cards) { card in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(card.name, systemImage: card.promotionKind.symbol).font(.subheadline.weight(.semibold))
                                Text(card.promotionDescription).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        if !result.voice.isEmpty {
                            Label("Your voice: \(result.voice)", systemImage: "waveform")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        HStack {
                            Spacer()
                            Button("Add to SlydeBack") {
                                store.importCards(result)
                                onDone()
                            }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(20)
        }
        .navigationTitle("Import from your AI")
        .onChange(of: pasted) { _, text in parse(text) }
        .onChange(of: assistant) { _, _ in copied = false }
    }

    private func parse(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            result = nil; errorText = nil; return
        }
        do {
            result = try CardImport.parse(text)
            errorText = nil
        } catch {
            result = nil
            errorText = error.localizedDescription
        }
    }

    private func step<Content: View>(_ n: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(n)").font(.caption.bold()).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(.tint, in: Circle())
                Text(title).font(.headline)
            }
            content()
        }
    }
}
