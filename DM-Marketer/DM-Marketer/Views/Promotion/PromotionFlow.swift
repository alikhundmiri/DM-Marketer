import SwiftUI
import SwiftData

/// Pick what you're promoting → talk or paste about it → check the card. Used by onboarding
/// (inline) and by "Promote something else" (as a sheet). `onFinish` gets the saved Topic.
struct PromotionFlow: View {
    @Environment(\.modelContext) private var modelContext

    var showsMascot = false
    var onCancel: (() -> Void)? = nil
    let onFinish: (Topic) -> Void

    @State private var path: [Step] = []
    @State private var kind: PromotionKind = .app
    @State private var draft = PromotionDraft()

    enum Step: Hashable { case tell, review }

    var body: some View {
        NavigationStack(path: $path) {
            KindGrid(showsMascot: showsMascot) { picked in
                kind = picked
                draft = PromotionDraft()
                path.append(.tell)
            }
            .toolbar {
                if let onCancel {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                }
            }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .tell:
                    TellView(kind: kind, existing: draft.summary) { result in
                        draft.merge(result)
                        if path.last == .tell { path.append(.review) }
                    }
                case .review:
                    ReviewView(kind: kind, draft: $draft, onAddMore: { path.removeLast() }) {
                        let topic = Topic(name: draft.cleanName(fallback: kind.title),
                                          promotionDescription: draft.cleanSummary,
                                          link: draft.link.trimmingCharacters(in: .whitespaces),
                                          kind: kind)
                        modelContext.insert(topic)
                        onFinish(topic)
                    }
                }
            }
        }
        .tint(.cfLip)
    }
}

/// The card being built, before it becomes a Topic.
struct PromotionDraft: Equatable {
    var name = ""
    var summary = ""
    var link = ""

    mutating func merge(_ result: ContextCompressor.Result) {
        if !result.name.isEmpty { name = result.name }
        summary = result.summary
        if link.isEmpty { link = result.link }
    }

    func cleanName(fallback: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? fallback : n
    }

    var cleanSummary: String {
        ContextCompressor.fit(summary.trimmingCharacters(in: .whitespacesAndNewlines), to: ContextBudget.productCardLimit)
    }
}

// MARK: - 1. What are you promoting?

struct KindGrid: View {
    var showsMascot = false
    let onPick: (PromotionKind) -> Void

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if showsMascot { YapMascot(size: 80) }
                VStack(spacing: 6) {
                    Text("What do you want to get eyes on?")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Pick one. You can add more later.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(PromotionKind.allCases) { kind in
                        Button { onPick(kind) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: kind.symbol)
                                    .font(.title3)
                                    .foregroundStyle(Color.cfLip)
                                    .frame(width: 28)
                                Text(kind.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                            .background(Color(.secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Label("Private, on this iPhone. SlydeBack never posts for you.", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 2. Tell me about it

struct TellView: View {
    let kind: PromotionKind
    /// What's already on the card; new input is merged with it ("Add more").
    var existing = ""
    let onResult: (ContextCompressor.Result) -> Void

    @State private var voice = VoiceCapture()
    @State private var squeezing = false
    @State private var progress = 0.0
    @State private var error: String?
    @State private var typing = false
    @State private var typed = ""

    private let maxSeconds = 120

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text(existing.isEmpty ? "Tell me about it" : "What else should I know?")
                    .font(.title2.weight(.bold))
                Text(kind.hint)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 12)

            Spacer(minLength: 0)

            if squeezing {
                VStack(spacing: 14) {
                    ProgressView(value: progress > 0 ? progress : nil)
                        .progressViewStyle(.circular)
                        .controlSize(.large)
                    Text("Squeezing that into a card…")
                        .font(.headline)
                }
            } else {
                micButton
                transcript
            }

            Spacer(minLength: 0)

            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.cfLip)
                    .multilineTextAlignment(.center)
            }

            if !squeezing && !voice.isRecording {
                VStack(spacing: 12) {
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { await squeeze(text, fetchLinks: true) }
                    }
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(error == nil ? .cfLilac : .cfLip)
                    .labelStyle(.titleAndIcon)

                    Button("Type it instead") { typing = true }
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $typing) { typeSheet }
        .onAppear {
            ContextCompressor.prewarm()
            // Start the one-time speech model download now; recording works meanwhile.
            voice.prepare()
        }
        .onDisappear { Task { await voice.stop() } }
        .task(id: voice.isRecording) {
            // Two-minute cap.
            guard voice.isRecording else { return }
            try? await Task.sleep(for: .seconds(maxSeconds))
            if voice.isRecording { await finishTalking() }
        }
    }

    private var micButton: some View {
        Button {
            Task {
                if voice.isRecording {
                    await finishTalking()
                } else {
                    error = nil
                    do { try await voice.start() } catch { self.error = error.localizedDescription }
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Color.cfLip.opacity(0.18))
                    .frame(width: 200, height: 200)
                    .scaleEffect(voice.isRecording ? 1 + CGFloat(voice.level) * 0.25 : 0.85)
                    .animation(.easeOut(duration: 0.12), value: voice.level)
                Circle()
                    .fill(LinearGradient.cfPrimary)
                    .frame(width: 160, height: 160)
                    .shadow(color: .cfLip.opacity(0.35), radius: 16, y: 6)
                VStack(spacing: 6) {
                    if voice.isPreparing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: voice.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 44, weight: .semibold))
                    }
                    Text(voice.isRecording ? "Done" : "Just talk")
                        .font(.headline)
                }
                .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voice.isRecording ? "Stop recording" : "Start talking")
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(voice.text.isEmpty ? (voice.isRecording ? "Listening…" : " ") : voice.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .id("end")
            }
            .frame(maxHeight: 120)
            .onChange(of: voice.text) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var typeSheet: some View {
        NavigationStack {
            TextEditor(text: $typed)
                .padding()
                .navigationTitle("Tell me about it")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { typing = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            typing = false
                            let text = typed
                            Task { await squeeze(text, fetchLinks: false) }
                        }
                        .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }

    // MARK: Actions

    private func finishTalking() async {
        await voice.stop()
        let said = voice.text
        voice.reset()
        guard !said.trimmingCharacters(in: .whitespaces).isEmpty else {
            error = "Didn't catch anything. Tap and talk, or paste instead."
            return
        }
        await squeeze(said, fetchLinks: false)
    }

    private func squeeze(_ raw: String, fetchLinks: Bool) async {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        error = nil
        squeezing = true
        progress = 0
        defer { squeezing = false }

        // A pasted link: read the page, keep the link.
        var pastedLink = ""
        if fetchLinks, let url = URL(string: text), url.scheme?.hasPrefix("http") == true, !text.contains(" ") {
            pastedLink = url.absoluteString
            do {
                // X serves a JavaScript shell to plain fetches; read tweets through TweetFetcher.
                text = TweetFetcher.isTweetURL(url)
                    ? try await TweetFetcher.fetch(url).promptText
                    : try await PageText.fetch(url)
            } catch {
                self.error = "Couldn't open that link. Paste the text from the page instead."
                return
            }
        }
        let input = existing.isEmpty ? text : "What I already know:\n\(existing)\n\nNew details:\n\(text)"

        do {
            var result = try await ContextCompressor.compress(input, kind: kind, timeout: .seconds(45)) { progress = $0 }
            if !pastedLink.isEmpty { result.link = pastedLink }
            onResult(result)
        } catch {
            // Model refused or failed: keep what they gave us, trimmed, and let them fix it.
            onResult(ContextCompressor.Result(
                name: "",
                summary: ContextCompressor.fit(input, to: ContextBudget.productCardLimit),
                link: pastedLink.isEmpty ? ContextCompressor.firstLink(in: text) : pastedLink
            ))
        }
    }
}

// MARK: - 3. Here's what I'll use

struct ReviewView: View {
    let kind: PromotionKind
    @Binding var draft: PromotionDraft
    var saveTitle = "Looks good"
    var onAddMore: (() -> Void)?
    let onSave: () -> Void

    private var over: Int { draft.summary.count - ContextBudget.productCardLimit }

    var body: some View {
        Form {
            Section {
                Text("Here's what I'll use")
                    .font(.title2.weight(.bold))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text("Every reply about this is written from this card. Tap to fix anything.")
            }

            Section("Name") {
                Label {
                    TextField(kind.title, text: $draft.name)
                } icon: {
                    Image(systemName: kind.symbol).foregroundStyle(Color.cfLip)
                }
            }

            Section {
                TextEditor(text: $draft.summary)
                    .frame(minHeight: 150)
            } header: {
                Text("About it")
            } footer: {
                if over > 0 {
                    Text("\(over) characters too long. The end will be cut.")
                        .foregroundStyle(Color.cfLip)
                }
            }

            Section("Link (optional)") {
                TextField("https://…", text: $draft.link)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
                Button(action: onSave) {
                    Text(saveTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(draft.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if let onAddMore {
                    Button(action: onAddMore) {
                        Label("Add more", systemImage: "mic")
                            .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
