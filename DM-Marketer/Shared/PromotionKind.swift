import Foundation

// Compiled into both the app and the Share Extension.

/// What the user is trying to get attention for. Drives the onboarding hint, the
/// compressor's wording, and the writer's role in the share sheet prompt.
nonisolated enum PromotionKind: String, CaseIterable, Identifiable, Codable {
    case app, me, product, services, job, video, article, show, openSource, event, community, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: "An app"
        case .me: "Just me"
        case .product: "A product or shop"
        case .services: "My services"
        case .job: "Me, for a job"
        case .video: "A video or channel"
        case .article: "A post or article"
        case .show: "A newsletter or podcast"
        case .openSource: "Open-source project"
        case .event: "An event or course"
        case .community: "A community"
        case .other: "Something else"
        }
    }

    var symbol: String {
        switch self {
        case .app: "app.badge"
        case .me: "person.wave.2"
        case .product: "bag"
        case .services: "briefcase"
        case .job: "person.crop.circle"
        case .video: "play.rectangle"
        case .article: "doc.text"
        case .show: "dot.radiowaves.left.and.right"
        case .openSource: "chevron.left.forwardslash.chevron.right"
        case .event: "calendar"
        case .community: "person.3"
        case .other: "sparkles"
        }
    }

    /// Shown under "Tell me about it".
    var hint: String {
        switch self {
        case .app: "What it does, who it's for, the problem it fixes, price, platforms."
        case .me: "Who you are, what you work on, what you know well, opinions you hold, what you're looking for."
        case .product: "What you sell, who buys it, what's different, price, where to get it."
        case .services: "What you do for clients, who you help, results you've got, how to hire you."
        case .job: "Your role, years of experience, what you're great at, what you're looking for."
        case .video: "What it covers, who it's for, the best moment or takeaway."
        case .article: "The main point, who should read it, one surprising thing in it."
        case .show: "The topic, how often, who it's for, one episode or issue that landed."
        case .openSource: "What it does, the stack, who should use it, how to install."
        case .event: "What it is, when and where, who it's for, what they'll get, price."
        case .community: "What it's about, who's in it, what members get, how to join."
        case .other: "What it is, who it's for, why they'd care, what you want them to do."
        }
    }

    /// How the model refers to it, e.g. "an app".
    var promptNoun: String {
        switch self {
        case .app: "an app"
        case .me: "the person themselves"
        case .product: "a product"
        case .services: "a freelance service"
        case .job: "a person looking for work"
        case .video: "a video or channel"
        case .article: "a post or article"
        case .show: "a newsletter or podcast"
        case .openSource: "an open-source project"
        case .event: "an event or course"
        case .community: "a community"
        case .other: "something they're sharing"
        }
    }

    /// Who the writer speaks for in the share sheet. One short sentence: the window is small.
    var promptRole: String {
        switch self {
        case .app: "on behalf of someone who makes an app"
        case .me: "for a person building real connections and a public reputation; sound curious and knowledgeable, never salesy"
        case .product: "on behalf of someone who sells a product"
        case .services: "on behalf of a freelancer; show you know the problem before offering help"
        case .job: "on behalf of a person open to work; never pitch, mention availability only if it fits"
        case .video: "on behalf of a creator; point to the video only when it answers what they said"
        case .article: "on behalf of a writer; share the piece only when it adds to the conversation"
        case .show: "on behalf of someone who runs a newsletter or podcast"
        case .openSource: "on behalf of an open-source maintainer; be technical and helpful, never salesy"
        case .event: "on behalf of someone running an event or course"
        case .community: "on behalf of someone who runs a community; invite, don't recruit"
        case .other: "on behalf of a person who wants to share something they made"
        }
    }

    /// What the card compressor keeps from a long description.
    var factsToKeep: String {
        switch self {
        case .me: "who they are, what they work on, what they know well, opinions they hold, things they've done, what they're looking for"
        default: "what it is, who it's for, the problem it solves, standout features, results, price"
        }
    }
}
