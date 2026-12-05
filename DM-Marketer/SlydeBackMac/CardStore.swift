import Foundation
import Observation

/// The user's cards on this Mac. Stored with SharedTopicStore (the same format the iPhone
/// share sheet reads), in this app's own defaults. iCloud sync with the iPhone comes later.
@Observable
final class CardStore {
    static let shared = CardStore()

    var cards: [SharedTopic] = SharedTopicStore.load() {
        didSet { SharedTopicStore.save(cards) }
    }

    /// The card the window and the right-click Service write about.
    var selectedID: UUID? = SharedTopicStore.lastUsedID {
        didSet { SharedTopicStore.lastUsedID = selectedID }
    }

    var level: PitchLevel = PitchLevel.lastUsed {
        didSet { PitchLevel.lastUsed = level }
    }

    var voice: String = VoiceCardStore.text {
        didSet { VoiceCardStore.defaults.set(voice, forKey: VoiceCardStore.key) }
    }

    /// What the last right-click used, so a stale clipboard is easy to spot.
    var lastServiceNote: String?

    var selected: SharedTopic? {
        cards.first { $0.id == selectedID } ?? cards.first
    }

    func upsert(_ card: SharedTopic) {
        if let i = cards.firstIndex(where: { $0.id == card.id }) {
            cards[i] = card
        } else {
            cards.append(card)
        }
        selectedID = card.id
    }

    func delete(_ id: UUID) {
        cards.removeAll { $0.id == id }
        if selectedID == id { selectedID = cards.first?.id }
    }
}
