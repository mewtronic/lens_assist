import Foundation
import Network

/// Real connectivity from the OS, plus a switch for demos. Either one makes Buddy offline.
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var pathOnline = true
    @Published var simulateOffline = false
    private let monitor = NWPathMonitor()

    var isOnline: Bool { pathOnline && !simulateOffline }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.pathOnline = up }
        }
        monitor.start(queue: DispatchQueue(label: "buddy.net"))
    }
}

struct CloudHistory: Codable { let role: String; let text: String }

/// Exactly what leaves the phone. Built only from privacy-filtered text.
struct CloudRequest: Codable {
    let route: String
    let query: String
    let history: [CloudHistory]
    let memory: [String]
    let camera_text: String?
    let image_b64: String?
    let allow_paid_search: Bool
    let reply_language: String   // "en" = always English, "match" = the user's language
}

struct CloudToolUse: Codable { let tool: String; let ok: Bool }

struct CloudResponse: Codable {
    let reply: String?
    let model: String?
    let input_tokens: Int?
    let output_tokens: Int?
    let cost_inr: Double?
    let latency_ms: Int?
    let tools: [CloudToolUse]?
    let blocked: Bool?
    let reason: String?
}

enum CloudError: Error, LocalizedError {
    case blocked(String), http(Int), badResponse
    var errorDescription: String? {
        switch self {
        case .blocked(let r): return "blocked by cloud privacy check: \(r)"
        case .http(let c): return "cloud error \(c)"
        case .badResponse: return "bad cloud response"
        }
    }
}

/// Talks to Buddy's Lambda function (backend/app.py). No AWS credentials live on the phone.
struct CloudClient {
    let url = URL(string: Secrets.cloudURL)!
    let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    func send(_ body: CloudRequest) async throws -> CloudResponse {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(Secrets.cloudKey, forHTTPHeaderField: "x-buddy-key")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? JSONDecoder().decode(CloudResponse.self, from: data)
        if code == 422 { throw CloudError.blocked(decoded?.reason ?? "private data") }
        guard code == 200, let r = decoded, r.reply != nil else { throw code == 200 ? CloudError.badResponse : CloudError.http(code) }
        return r
    }
}
