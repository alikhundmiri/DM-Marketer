import SwiftUI
import AppKit

/// "Your takes": what SlydeBack fills a short reply in from. Talk, type or paste; replies you
/// post on X are added by the browser extension.
struct TakesView: View {
    @Bindable var store: TakeStore
    @Environment(\.dismiss) private var dismiss

    @State private var voice = VoiceCapture()
    @State private var raw = ""
    @State private var working = false
    @State private var errorText: String?
    @State private var search = ""
    @State private var editing: Take?

    private var shown: String { voice.isRecording ? joined(raw, voice.text) : raw }

    private var filtered: [Take] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? store.takes : store.takes.filter { $0.text.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Your takes").font(.title2.weight(.semibold))
                Text("\(store.takes.count)").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Opinions, stories, examples and numbers, in your words. When you write a short reply, SlydeBack picks the take that fits and builds the reply from it. Apple's on-device model is good at tightening your thinking, not at inventing it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Add
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Button(action: toggleRecording) {
                        Label(voice.isRecording ? "Stop" : "Talk", systemImage: voice.isRecording ? "stop.circle.fill" : "mic.fill")
                            .frame(minWidth: 90)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(voice.isPreparing || working)
                    if voice.isRecording {
                        Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(.tint)
                        Text("Ramble about what you think. Speech stays on this Mac.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Talk for a minute, or type or paste below.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Paste") {
                        if let clip = NSPasteboard.general.string(forType: .string) { raw = joined(raw, clip) }
                    }
                }
                TextEditor(text: Binding(get: { shown }, set: { if !voice.isRecording { raw = $0 } }))
                    .font(.body)
                    .frame(height: 80)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                HStack {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
                    }
                    Spacer()
                    if working { ProgressView().controlSize(.small); Text("Splitting into takes…").font(.caption) }
                    Button("Add", action: add)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(working || shown.trimmingCharacters(in: .whitespacesAndNewlines).count < 12)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))

            Toggle("Save the replies I post on X as takes", isOn: $store.savePostedReplies)
            Text("The browser extension adds each reply you post, so SlydeBack learns what you think and how you write. Stored only on this Mac.")
                .font(.caption).foregroundStyle(.secondary)

            TextField("Search your takes", text: $search).textFieldStyle(.roundedBorder)

            if filtered.isEmpty {
                ContentUnavailableView(store.takes.isEmpty ? "No takes yet" : "No match",
                                       systemImage: "text.quote",
                                       description: Text(store.takes.isEmpty ? "Talk for a minute about something you have strong views on, or import from your AI." : "Try another word."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(filtered) { take in
                        TakeRow(take: take, onEdit: { editing = take }, onDelete: { store.delete(take.id) })
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
        .frame(width: 620, height: 680)
        .onAppear { voice.prepare() }
        .onDisappear { if voice.isRecording { Task { await voice.stop() } } }
        .sheet(item: $editing) { take in
            TakeEditor(text: take.text) { store.update(take.id, text: $0) }
        }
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

    private func add() {
        working = true
        errorText = nil
        let spoke = voice.isRecording || !voice.text.isEmpty
        Task {
            if voice.isRecording {
                await voice.stop()
                raw = joined(raw, voice.text)
                voice.reset()
            }
            let parts = await TakeSplitter.split(raw)
            store.add(parts, source: spoke ? .spoken : .typed)
            raw = ""
            working = false
        }
    }
}

private struct TakeRow: View {
    let take: Take
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(take.text).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(label).font(.caption.weight(.medium))
                    Text(take.created, style: .date).font(.caption)
                    if !take.repliedTo.isEmpty {
                        Text("· to \(take.repliedTo)").font(.caption).lineLimit(1)
                    }
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Delete this take")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button("Delete", role: .destructive, action: onDelete)
        }
    }

    private var label: String {
        switch take.source {
        case .posted: "Posted on X"
        case .spoken: "Said"
        case .typed: "Typed"
        case .imported: "Imported"
        }
    }
}

private struct TakeEditor: View {
    @State var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit take").font(.headline)
            TextEditor(text: $text)
                .frame(width: 440, height: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(text); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}
