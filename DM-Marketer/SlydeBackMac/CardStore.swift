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

    /// Cards from "Import from your AI". A card with the same name is updated, not duplicated.
    func importCards(_ result: CardImport.Result) {
        for card in result.cards {
            if let i = cards.firstIndex(where: { $0.name.caseInsensitiveCompare(card.name) == .orderedSame }) {
                var updated = card
                updated.id = cards[i].id
                cards[i] = updated
            } else {
                cards.append(card)
            }
        }
        if !result.voice.isEmpty { voice = result.voice }
        TakeStore.shared.add(result.takes, source: .imported)
        if selected == nil || selectedID == nil { selectedID = cards.first?.id }
    }

    func delete(_ id: UUID) {
        cards.removeAll { $0.id == id }
        if selectedID == id { selectedID = cards.first?.id }
    }
}
