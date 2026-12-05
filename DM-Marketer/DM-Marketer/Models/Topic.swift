import Foundation
import SwiftData

@Model
final class Topic {
    var id: UUID
    var name: String
    var promotionDescription: String
    var link: String
    /// PromotionKind raw value. Defaulted so existing stores migrate.
    var kind: String = "app"
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \Chat.topic)
    var chats: [Chat]

    var promotionKind: PromotionKind { PromotionKind(rawValue: kind) ?? .other }

    init(name: String, promotionDescription: String, link: String, kind: PromotionKind = .app) {
        self.id = UUID()
        self.name = name
        self.promotionDescription = promotionDescription
        self.link = link
        self.kind = kind.rawValue
        self.createdAt = Date()
        self.chats = []
    }
}
