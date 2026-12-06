import SwiftUI
import AppKit

private let lip = Color(red: 1, green: 45 / 255, blue: 75 / 255)

struct MainView: View {
    @Bindable var store: CardStore
    @State private var editing: SharedTopic?
    @State private var showingVoice = false
    @State private var showingTakes = false
    @State private var adding: AddMode?

    enum AddMode: String, Identifiable {
        case choose, importer
        var id: String { rawValue }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selectedID) {
                Section("Cards") {
                    ForEach(store.cards) { card in
                        Label(card.name, systemImage: card.promotionKind.symbol)
                            .tag(card.id)
                            .contextMenu {
                                Button("Edit…") { editing = card }
                                Button("Delete", role: .destructive) { store.delete(card.id) }
                            }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Button { adding = .choose } label: { Label("New card", systemImage: "plus") }
                    Button { adding = .importer } label: { Label("Import from your AI", systemImage: "square.and.arrow.down") }
                    Button { showingVoice = true } label: { Label("Your voice", systemImage: "waveform") }
                    Button { showingTakes = true } label: { Label("Your takes (\(TakeStore.shared.takes.count))", systemImage: "text.quote") }
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        } detail: {
            if let problem = Enhancer.availabilityProblem {
                ContentUnavailableView("Apple Intelligence is off",
                                       systemImage: "apple.intelligence",
                                       description: Text("SlydeBack writes on this Mac with Apple Intelligence. Turn it on in System Settings → Apple Intelligence & Siri.\n\n(\(problem))"))
            } else if let card = store.selected {
                ComposerView(store: store, card: card, onEdit: { editing = card })
            } else {
                ContentUnavailableView {
                    Label("Add your first card", systemImage: "rectangle.stack.badge.plus")
                } description: {
                    Text("A card is what SlydeBack knows about you: your personal brand, an app you're building, your services, or the job you want. The quickest way: let ChatGPT, Claude, Grok or Gemini write them, since they already know you.")
                } actions: {
                    Button("Import from your AI") { adding = .importer }
                        .buttonStyle(.borderedProminent)
                    Button("Start from a template") { adding = .choose }
                }
            }
        }
        .tint(lip)
        .sheet(item: $editing) { card in
            CardEditor(card: card) { store.upsert($0) }
                .tint(lip)
        }
        #if DEBUG
        // For screenshots: open -a SlydeBack --args -debugOpen importer|choose|takes
        .onAppear {
            let open = UserDefaults.standard.string(forKey: "debugOpen")
            if open == "takes" { showingTakes = true } else { adding = open.flatMap(AddMode.init(rawValue:)) }
        }
        #endif
        .sheet(item: $adding) { mode in
            NewCardSheet(store: store, startWithImport: mode == .importer)
                .tint(lip)
        }
        .sheet(isPresented: $showingTakes) {
            TakesView(store: TakeStore.shared)
                .tint(lip)
        }
        .sheet(isPresented: $showingVoice) {
            VoiceEditor(voice: $store.voice)
                .tint(lip)
        }
    }
}

// MARK: - Composer

struct ComposerView: View {
    @Bindable var store: CardStore
    let card: SharedTopic
    let onEdit: () -> Void

    @State private var post = ""
    @State private var rough = ""
    @State private var kind: DraftKind = .reply
    @State private var output = ""
    @State private var working = false
    @State private var errorText: String?
    @State private var copied = false

    private var hasMessage: Bool { !rough.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("About \(card.name)", systemImage: card.promotionKind.symbol)
                        .font(.headline)
                    Button("Edit card", action: onEdit).buttonStyle(.link)
                    Spacer()
                    Picker("", selection: $kind) {
                        ForEach(DraftKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize()
                }

                field("The post you're replying to", hint: "Paste the tweet's text or its x.com link") {
                    TextEditor(text: $post).frame(minHeight: 70)
                }

                field("What you want to say", hint: "Rough is fine. Leave empty and it writes one for you.") {
                    TextEditor(text: $rough).frame(minHeight: 90)
                }

                if card.promotionKind != .me {
                    Picker("How salesy", selection: $store.level) {
                        ForEach(PitchLevel.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Button(action: enhance) {
                        Label(hasMessage ? "Enhance" : "Write one for me", systemImage: "sparkles")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(working)
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                    Text("⌘↩").foregroundStyle(.secondary).font(.caption)
                }

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }

                if !output.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(output)
                            .font(.title3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                                .keyboardShortcut("c", modifiers: [.command, .shift])
                            Text("\(output.count) characters").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                }

                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Right-click anywhere").font(.subheadline.weight(.semibold))
                    Text("Copy the tweet (or its link). Type your rough reply in X, select it, right-click → Services → Enhance Tweet Reply. A SlydeBack panel opens, writes the reply and copies it: go back and press ⌘V. Also in the menu bar.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
    }

    private func field<Content: View>(_ title: String, hint: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func enhance() {
        working = true
        errorText = nil
        copied = false
        let post = post, rough = rough, card = card, level = store.level, kind = kind, voice = store.voice
        Task {
            do {
                output = try await Enhancer.enhance(post: post, roughMessage: rough, topic: card,
                                                    level: level, kind: kind, voice: voice)
            } catch {
                errorText = error.localizedDescription
            }
            working = false
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
        copied = true
    }
}

// MARK: - Editors

struct CardEditor: View {
    @State var card: SharedTopic
    let onSave: (SharedTopic) -> Void
    @Environment(\.dismiss) private var dismiss

    private var kind: Binding<PromotionKind> {
        Binding(get: { card.promotionKind }, set: { card.kind = $0.rawValue })
    }

    var body: some View {
        Form {
            Picker("What is it?", selection: kind) {
                ForEach(PromotionKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            TextField("Name", text: $card.name, prompt: Text(card.promotionKind == .me ? "Your name" : "e.g. SlydeBack"))
            VStack(alignment: .leading, spacing: 4) {
                Text("Tell it about \(card.promotionKind == .me ? "you" : "it")")
                TextEditor(text: $card.promotionDescription)
                    .frame(height: 140)
                    .onChange(of: card.promotionDescription) { _, new in
                        if new.count > ContextBudget.productCardLimit {
                            card.promotionDescription = String(new.prefix(ContextBudget.productCardLimit))
                        }
                    }
                Text("\(card.promotionKind.hint)  \(card.promotionDescription.count)/\(ContextBudget.productCardLimit)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Link (optional)", text: $card.link)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    onSave(card)
                    dismiss()
                }
                .disabled(card.name.trimmingCharacters(in: .whitespaces).isEmpty
                          || card.promotionDescription.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

struct VoiceEditor: View {
    @Binding var voice: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            VStack(alignment: .leading, spacing: 4) {
                Text("How do you write?")
                TextEditor(text: $voice)
                    .frame(height: 140)
                    .onChange(of: voice) { _, new in
                        if new.count > ContextBudget.voiceCardLimit { voice = String(new.prefix(ContextBudget.voiceCardLimit)) }
                    }
                Text("Short or long, emoji or not, casual or formal. Paste one reply you're proud of.  \(voice.count)/\(ContextBudget.voiceCardLimit)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}
