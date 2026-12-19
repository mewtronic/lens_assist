import Foundation

/// One cloud call, as billed. `payload` is the exact text that left the phone, so anyone can check
/// that no PIN, OTP or password was in it.
public struct CloudCall: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var at = Date()
    public var route: String
    public var model: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var costINR: Double
    public var latencyMs: Int
    public var tools: [String]
    public var payload: String
    public var blocked: Bool
    public init(route: String, model: String, inputTokens: Int, outputTokens: Int, costINR: Double,
                latencyMs: Int, tools: [String], payload: String, blocked: Bool) {
        self.route = route; self.model = model; self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.costINR = costINR; self.latencyMs = latencyMs; self.tools = tools; self.payload = payload
        self.blocked = blocked
    }
}

/// Every turn's route and timing, for the engineering dashboard.
public struct TurnStat: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var at = Date()
    public var route: String
    public var reason: String
    public var lang: String
    public var asrMs: Int?
    public var firstAudioMs: Int?   // end of question -> first spoken word
    public var tokensPerSecond: Double?
    public init(route: String, reason: String, lang: String, asrMs: Int? = nil, firstAudioMs: Int? = nil,
                tokensPerSecond: Double? = nil) {
        self.route = route; self.reason = reason; self.lang = lang; self.asrMs = asrMs
        self.firstAudioMs = firstAudioMs; self.tokensPerSecond = tokensPerSecond
    }
}

public struct Ledger: Codable, Sendable {
    public var calls: [CloudCall] = []
    public var turns: [TurnStat] = []
    public var budgetINR: Double = 1.0
    public init() {}

    public var totalINR: Double { calls.reduce(0) { $0 + $1.costINR } }
    public var cloudTurns: Int { turns.filter { $0.route.hasPrefix("CLOUD") }.count }
    public var localTurns: Int { turns.count - cloudTurns }
    public var localShare: Double { turns.isEmpty ? 0 : Double(localTurns) / Double(turns.count) }
    public var remainingINR: Double { max(0, budgetINR - totalINR) }

    public func percentile(_ p: Double) -> Int? {
        let v = turns.compactMap(\.firstAudioMs).sorted()
        guard !v.isEmpty else { return nil }
        return v[min(v.count - 1, Int(Double(v.count - 1) * p))]
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
