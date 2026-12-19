import Foundation

/// Where a turn is answered. Everything except the CLOUD_* routes runs on the phone.
public enum Route: String, Codable, Sendable, CaseIterable {
    case local = "LOCAL"                       // on-phone model
    case localMemory = "LOCAL_MEMORY"          // answered from on-phone memory
    case localPrivate = "LOCAL_PRIVATE"        // user shared a secret: kept on the phone
    case localVision = "LOCAL_VISION"          // on-phone OCR + image labels + model
    case cloudSearch = "CLOUD_SEARCH"          // needs live information
    case cloudReasoning = "CLOUD_REASONING"    // beyond the on-phone model
    case cloudVision = "CLOUD_VISION"          // detailed look at a photo
    case offlineUnavailable = "OFFLINE_UNAVAILABLE"  // needs the internet, which is down

    public var isCloud: Bool { rawValue.hasPrefix("CLOUD") }
}

public struct RouteDecision: Equatable, Sendable {
    public var route: Route
    public var reason: String
}

public struct RouterInput: Sendable {
    public var text: String
    public var online: Bool
    public var hasImage: Bool
    public var spentINR: Double
    public var budgetINR: Double
    public init(text: String, online: Bool, hasImage: Bool = false, spentINR: Double = 0, budgetINR: Double = 1.0) {
        self.text = text; self.online = online; self.hasImage = hasImage
        self.spentINR = spentINR; self.budgetINR = budgetINR
    }
}

/// Deterministic routing policy. The on-phone model is never asked to judge its own confidence:
/// the decision comes from explicit rules that can be tested.
public enum Router {
    // Words that mean the answer depends on the world right now.
    static let liveTerms: [String] = [
        "weather", "forecast", "temperature outside", "mausam", "मौसम", "rain today", "rain tomorrow",
        "baarish", "barish", "बारिश", "news", "headline", "khabar", "khabren", "खबर", "ख़बर", "समाचार",
        "score", "scorecard", "who won", "kaun jeeta", "किसने जीता", "match today", "ipl", "world cup",
        "stock price", "share price", "sensex", "nifty", "bitcoin", "gold rate", "gold price", "petrol price",
        "dollar rate", "exchange rate", "price today", "aaj ka rate", "latest", "breaking", "right now in",
        "traffic", "flight status", "train status", "pnr", "election result", "trending", "box office",
        "is it open now", "open right now", "currently happening", "aaj kya hua", "today's news",
    ]
    // Phrases that ask for long or multi-step reasoning.
    static let complexTerms: [String] = [
        "explain in detail", "in detail", "step by step", "step-by-step", "compare", "comparison",
        "difference between", "pros and cons", "plan a", "itinerary", "write an essay", "write a poem",
        "write an email", "write a letter", "write code", "write a program", "debug", "analyse", "analyze",
        "derive", "prove that", "business plan", "strategy for", "detail mein", "vistar se", "विस्तार से",
        "samjhao detail", "tulna", "तुलना", "fark kya hai", "antar kya hai", "अंतर", "how does .* work",
    ]
    static let readTerms = ["read", "what does it say", "what's written", "what is written", "padho", "padh",
                            "likha", "लिखा", "पढ़"]
    static let lookTerms = ["what is this", "what's this", "describe", "identify", "which brand", "what brand",
                            "kya hai yeh", "yeh kya hai", "ye kya hai", "kaisa dikh", "kaisi dikh", "यह क्या है",
                            "ये क्या है", "pehchano", "frame", "look good", "suit", "what am i holding"]

    static func matches(_ text: String, _ terms: [String]) -> String? {
        let l = text.lowercased()
        for t in terms {
            if t.contains(".*") {
                if l.range(of: t, options: .regularExpression) != nil { return t }
            } else if l.contains(t) { return t }
        }
        return nil
    }

    public static func needsLive(_ text: String) -> String? { matches(text, liveTerms) }
    public static func isComplex(_ text: String) -> String? {
        if let t = matches(text, complexTerms) { return t }
        return LanguageDetector.tokenize(text).count > 35 ? "long question" : nil
    }

    public static func decide(_ input: RouterInput) -> RouteDecision {
        let text = input.text
        let redaction = PrivacyFirewall.redact(text)
        let overBudget = input.spentINR >= input.budgetINR

        if MemoryIndex.isMemoryQuestion(text) {
            return .init(route: .localMemory, reason: "question about what the user told Buddy")
        }
        if redaction.hadSecret && redaction.nothingLeft {
            return .init(route: .localPrivate, reason: "private value; stays on the phone")
        }
        if input.hasImage {
            if let t = matches(text, readTerms) {
                return .init(route: .localVision, reason: "reading text in view (\(t)) on the phone")
            }
            if input.online, !overBudget, matches(text, lookTerms) != nil || isComplex(text) != nil {
                return .init(route: .cloudVision, reason: "detailed look at the photo")
            }
            return .init(route: .localVision, reason: input.online ? "simple visual question" : "offline: on-phone vision")
        }
        if let t = needsLive(text) {
            if !input.online { return .init(route: .offlineUnavailable, reason: "needs live info (\(t)) but offline") }
            if overBudget { return .init(route: .offlineUnavailable, reason: "needs live info but cloud budget used up") }
            return .init(route: .cloudSearch, reason: "needs live info (\(t))")
        }
        if let t = isComplex(text) {
            if input.online && !overBudget {
                return .init(route: .cloudReasoning, reason: "complex request (\(t))")
            }
            return .init(route: .local, reason: input.online ? "complex but over budget" : "complex but offline: best effort on phone")
        }
        return .init(route: .local, reason: "everyday conversation")
    }
}
