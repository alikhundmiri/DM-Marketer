import Foundation
import Observation

/// The user's takes on this Mac: opinions, stories, examples and numbers in their own words,
/// plus the replies they post on X (saved by the browser extension). Kept in one JSON file in
/// this app's container; nothing leaves the Mac.
@Observable
final class TakeStore {
    static let shared = TakeStore()

    private(set) var takes: [Take] = TakeStore.load()

    /// Whether the browser extension may save the replies the user posts on X.
    var savePostedReplies: Bool = UserDefaults.standard.object(forKey: "save-posted-replies") as? Bool ?? true {
        didSet { UserDefaults.standard.set(savePostedReplies, forKey: "save-posted-replies") }
    }

    /// Adds takes the user wrote, said or imported. Exact repeats are skipped.
    func add(_ texts: [String], source: Take.Source) {
        let known = Set(takes.map { Self.key($0.text) })
        let fresh = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 && !known.contains(Self.key($0)) }
            .map { Take(text: $0, source: source) }
        guard !fresh.isEmpty else { return }
        takes.insert(contentsOf: fresh, at: 0)
        persist()
    }

    /// A reply the user posted on X. Returns whether it was kept.
    @discardableResult
    func addPosted(_ text: String, post: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard savePostedReplies, text.count >= 15, !takes.contains(where: { Self.key($0.text) == Self.key(text) }) else { return false }
        takes.insert(Take(text: String(text.prefix(1000)), source: .posted, repliedTo: String(post.prefix(300))), at: 0)
        // Keep the newest posted replies; the user's own takes are never dropped.
        let posted = takes.filter { $0.source == .posted }
        if posted.count > Take.postedLimit {
            let drop = Set(posted.suffix(posted.count - Take.postedLimit).map(\.id))
            takes.removeAll { drop.contains($0.id) }
        }
        persist()
        return true
    }

    func update(_ id: UUID, text: String) {
        guard let i = takes.firstIndex(where: { $0.id == id }) else { return }
        takes[i].text = text
        persist()
    }

    func delete(_ id: UUID) {
        takes.removeAll { $0.id == id }
        persist()
    }

    /// The newest posted replies, as examples of how the user writes.
    func recentPosted(_ count: Int, excluding: Set<UUID> = []) -> [String] {
        takes.lazy.filter { $0.source == .posted && !excluding.contains($0.id) }
            .prefix(count).map { String($0.text.prefix(ReplyPrompt.takeCharacterLimit)) }
    }

    // MARK: Storage

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SlydeBack", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("takes.json")
    }

    private static func load() -> [Take] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([Take].self, from: data)) ?? []
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(takes) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    private static func key(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
