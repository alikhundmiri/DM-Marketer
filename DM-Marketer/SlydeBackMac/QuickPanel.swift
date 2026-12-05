import SwiftUI
import AppKit

private let lip = Color(red: 1, green: 45 / 255, blue: 75 / 255)

/// What the floating panel is working on.
@Observable
final class QuickModel {
    var post = ""
    var rough = ""
    var output = ""
    var working = false
    var errorText: String?
    /// The app the user came from (Chrome, Safari, X), to send them back to it.
    var returnApp: NSRunningApplication?

    private var runID = 0

    func enhance() {
        let store = CardStore.shared
        guard let card = store.selected else {
            errorText = "Add a card first: menu bar → SlydeBack → Cards & voice."
            return
        }
        runID += 1
        let id = runID
        working = true
        errorText = nil
        output = ""
        let post = post, rough = rough, level = store.level, voice = store.voice
        Task {
            do {
                let text = try await Enhancer.enhance(post: post, roughMessage: rough, topic: card,
                                                      level: level, kind: .reply, voice: voice)
                guard id == runID else { return }
                output = text
                // On the clipboard straight away: go back and press ⌘V.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } catch {
                guard id == runID else { return }
                errorText = error.localizedDescription
            }
            if id == runID { working = false }
        }
    }
}

/// A small window that floats above the browser: the post, your message, the enhanced reply.
/// Opened by right-click → Services → Enhance Tweet Reply, or from the menu bar.
@MainActor
final class QuickPanel: NSObject, NSWindowDelegate {
    static let shared = QuickPanel()
    let model = QuickModel()
    private var panel: NSPanel?

    func show(post: String, rough: String, start: Bool) {
        let front = NSWorkspace.shared.frontmostApplication
        model.returnApp = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? model.returnApp : front
        model.post = post
        model.rough = rough
        model.output = ""
        model.errorText = nil

        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if start { model.enhance() }
    }

    func goBack() {
        panel?.orderOut(nil)
        model.returnApp?.activate()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
                            styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "SlydeBack"
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickComposer(model: model, store: CardStore.shared)
            .tint(lip))
        panel.delegate = self
        return panel
    }

    /// Top-right of the screen the mouse is on, clear of the menu bar.
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { panel.center(); return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.maxX - size.width - 20, y: area.maxY - size.height - 12))
    }
}

struct QuickComposer: View {
    @Bindable var model: QuickModel
    @Bindable var store: CardStore

    private var hasMessage: Bool { !model.rough.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var returnName: String { model.returnApp?.localizedName ?? "your browser" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Card", selection: $store.selectedID) {
                ForEach(store.cards) { card in
                    Label(card.name, systemImage: card.promotionKind.symbol).tag(Optional(card.id))
                }
            }
            if store.selected?.promotionKind != .me {
                Picker("", selection: $store.level) {
                    ForEach(PitchLevel.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            box("Replying to", hint: model.post.isEmpty ? "Copy the tweet (or its link) before you right-click, or paste it here." : nil) {
                TextEditor(text: $model.post).frame(height: 64)
            }
            box("What you want to say", hint: nil) {
                TextEditor(text: $model.rough).frame(height: 64)
            }

            HStack {
                Button(action: model.enhance) {
                    Label(model.output.isEmpty ? (hasMessage ? "Enhance" : "Write one for me") : "Try again",
                          systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.working)
                if model.working {
                    ProgressView().controlSize(.small)
                    Text("Writing, about 15 s").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let error = model.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout)
            }

            if !model.output.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.output)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        Text("\(model.output.count) characters").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Back to \(returnName)") { QuickPanel.shared.goBack() }
                            .keyboardShortcut(.return, modifiers: [.command, .shift])
                    }
                    Text("Your message is still selected there: press ⌘V to replace it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 30)
        .padding(.bottom, 16)
        .frame(width: 440)
        .frame(minHeight: 560, alignment: .top)
    }

    private func box<Content: View>(_ title: String, hint: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            if let hint { Text(hint).font(.caption2).foregroundStyle(.orange) }
        }
    }
}
