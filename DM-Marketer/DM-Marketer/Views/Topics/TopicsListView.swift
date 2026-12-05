import SwiftUI
import SwiftData

/// Home: the things you promote, as cards, and one big way to add another.
struct TopicsListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AppState.self) private var appState
    @Query(sort: \Topic.createdAt, order: .reverse) private var topics: [Topic]
    @Query private var engagements: [Engagement]

    @State private var showingNew = false
    @State private var showingVoice = false
    @State private var showingStats = false
    @State private var isReadingPaste = false
    @State private var pasteError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(topics) { topic in
                        NavigationLink(destination: PromotionEditView(topic: topic)) {
                            PromotionCard(topic: topic, uses: uses(of: topic))
                        }
                        .buttonStyle(.plain)
                    }
                    addButton
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { QuotaBar() }
            .navigationTitle("What you promote")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: String.self) { _ in EngagementsView() }
            .toolbar {
                // Second way in, besides the share sheet: Copy link in X, then paste here.
                // PasteButton reads the clipboard without the "Allow Paste?" prompt.
                ToolbarItem(placement: .topBarLeading) {
                    if isReadingPaste {
                        ProgressView()
                    } else {
                        PasteButton(payloadType: String.self) { strings in
                            guard let pasted = strings.first else { return }
                            Task { await handlePaste(pasted) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.circle)
                        .tint(.cfLip)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        NavigationLink(value: "replies") { Label("Replies", systemImage: "tray.full") }
                        Button { showingVoice = true } label: { Label("Your voice", systemImage: "text.quote") }
                        Button { showingStats = true } label: { Label("Your stats", systemImage: "chart.bar") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(Color.cfLip)
                    }
                }
            }
            .sheet(isPresented: $showingNew) {
                PromotionFlow(onCancel: { showingNew = false }) { _ in showingNew = false }
            }
            .sheet(isPresented: $showingVoice) { VoiceCardView() }
            .sheet(isPresented: $showingStats) { StatsView() }
            .alert("Couldn't read that", isPresented: Binding(
                get: { pasteError != nil },
                set: { if !$0 { pasteError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(pasteError ?? "")
            }
        }
    }

    private var addButton: some View {
        Button { showingNew = true } label: {
            Label(topics.isEmpty ? "Add what you promote" : "Promote something else", systemImage: "plus")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .foregroundStyle(Color.cfLip)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.cfLip.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                )
        }
        .buttonStyle(.plain)
    }

    private func uses(of topic: Topic) -> Int {
        topic.chats.count + engagements.filter { $0.topicID == topic.id }.count
    }

    // MARK: - Paste

    /// An X link is fetched with its thread; anything else is treated as text to reply to.
    private func handlePaste(_ pasted: String) async {
        let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), TweetFetcher.isTweetURL(url) {
            isReadingPaste = true
            defer { isReadingPaste = false }
            do {
                appState.pendingShare = PendingShare(try await TweetFetcher.fetch(url))
            } catch {
                pasteError = "Couldn't load that post. Check your connection and try again."
            }
        } else if !trimmed.isEmpty {
            let context = PostContext(
                url: "",
                platform: SourcePlatform.other.rawValue,
                thread: [],
                target: PostContext.Post(name: "", handle: "", text: String(trimmed.prefix(4000))),
                quoted: nil
            )
            appState.pendingShare = PendingShare(context)
        }
    }
}

// MARK: - Card

private struct PromotionCard: View {
    let topic: Topic
    let uses: Int

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: topic.promotionKind.symbol)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(LinearGradient.cfPrimary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(topic.name)
                    .font(.headline)
                Text(topic.promotionDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if uses > 0 {
                    Text("Used \(uses)×")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
    }
}

// MARK: - Edit

/// The same "Here's what I'll use" card, for a saved promotion. "Add more" talks again and merges.
struct PromotionEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let topic: Topic

    @State private var draft = PromotionDraft()
    @State private var addingMore = false
    @State private var confirmingDelete = false

    var body: some View {
        ReviewView(kind: topic.promotionKind, draft: $draft, saveTitle: "Save",
                   onAddMore: { addingMore = true }) {
            topic.name = draft.cleanName(fallback: topic.promotionKind.title)
            topic.promotionDescription = draft.cleanSummary
            topic.link = draft.link.trimmingCharacters(in: .whitespaces)
            dismiss()
        }
        .navigationDestination(isPresented: $addingMore) {
            TellView(kind: topic.promotionKind, existing: draft.summary) { result in
                draft.merge(result)
                addingMore = false
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !topic.chats.isEmpty {
                        NavigationLink(destination: TopicDetailView(topic: topic)) {
                            Label("Chats (\(topic.chats.count))", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Delete \(topic.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                modelContext.delete(topic)
                dismiss()
            }
        }
        .onAppear {
            if draft == PromotionDraft() {
                draft = PromotionDraft(name: topic.name, summary: topic.promotionDescription, link: topic.link)
            }
        }
    }
}
