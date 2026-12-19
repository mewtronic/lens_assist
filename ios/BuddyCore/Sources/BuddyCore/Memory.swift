import Foundation

/// One thing the user told Buddy. Only the user's own statements are stored, never Buddy's replies,
/// so a memory always has a real source turn.
public struct MemoryItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case statement, secret }
    public var id: UUID
    public var text: String          // what the user said; secret values replaced with [PRIVATE]
    public var createdAt: Date
    public var turnId: UUID          // provenance: the conversation turn it came from
    public var kind: Kind
    public var secret: Secret?       // only for kind == .secret; never sent to the cloud
    public var concepts: [String]
}

/// Concept groups that link English, Hinglish and Hindi words for the same idea,
/// so "mera naam" finds "my name is Aditya".
let conceptGroups: [String: [String]] = [
    "name": ["name", "naam", "नाम", "called", "call"],
    "like": ["like", "love", "favourite", "favorite", "pasand", "पसंद", "prefer", "enjoy", "fav"],
    "color": ["color", "colour", "rang", "रंग"],
    "food": ["food", "eat", "khana", "खाना", "dish", "cuisine", "biryani", "pizza", "dosa", "paneer"],
    "live": ["live", "stay", "city", "rehta", "rehti", "रहता", "रहती", "shehar", "शहर", "hometown", "from"],
    "work": ["work", "job", "office", "company", "kaam", "काम", "naukri", "profession", "engineer", "student",
             "study", "college", "padhai"],
    "pet": ["dog", "dogs", "cat", "cats", "pet", "pets", "kutta", "kutte", "kutton", "kuttey", "कुत्ता", "कुत्ते",
            "billi", "billiyan", "बिल्ली", "puppy"],
    "family": ["brother", "sister", "mother", "father", "mom", "dad", "wife", "husband", "bhai", "bhaiya",
               "behen", "bahen", "behan", "didi", "maa", "mummy", "papa", "pitaji", "patni", "pati", "भाई", "बहन", "माँ", "पापा", "beta", "beti", "son", "daughter"],
    "birthday": ["birthday", "born", "janamdin", "जन्मदिन", "bday", "age", "umar", "उम्र", "old"],
    "secret": ["pin", "पिन", "otp", "ओटीपी", "password", "पासवर्ड", "cvv", "passcode"],
    "glasses": ["glasses", "specs", "spectacles", "chashma", "चश्मा", "frame", "lens", "lenses", "power",
                "eyesight", "sunglasses"],
    "plan": ["meeting", "appointment", "remind", "reminder", "schedule", "plan", "trip", "flight", "tomorrow"],
    "drink": ["coffee", "tea", "chai", "चाय", "juice", "drink"],
    "sport": ["cricket", "football", "team", "sport", "khel", "खेल", "badminton"],
    "vehicle": ["car", "bike", "gaadi", "gadi", "gaadiyan", "गाड़ी", "कार", "vehicle", "scooter"],
    "language": ["language", "bhasha", "भाषा", "hindi", "english", "speak"],
]

let stopwords: Set<String> = [
    "the", "a", "an", "is", "am", "are", "was", "were", "my", "me", "i", "you", "your", "to", "of", "and", "in",
    "on", "it", "that", "this", "what", "do", "did", "does", "have", "has", "be", "for", "with", "at", "about",
    "remember", "tell", "told", "know", "please", "can", "could", "would", "will", "who", "where", "when", "how",
    "mera", "meri", "mere", "main", "mujhe", "kya", "hai", "tha", "thi", "ko", "ka", "ki", "ke", "se", "mein",
    "aur", "yeh", "ye", "bataya", "yaad", "aapko", "tumhe", "maine", "मेरा", "मेरी", "मेरे", "मैं", "मुझे", "क्या",
    "है", "था", "थी", "को", "का", "की", "के", "से", "में", "और", "याद", "मैंने", "बताया",
]

public final class MemoryIndex {
    public private(set) var items: [MemoryItem] = []
    let fileURL: URL?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([MemoryItem].self, from: data) {
            items = saved
        }
    }

    // MARK: questions about memory

    static let memoryQuestionPatterns: [String] = [
        #"what('s| is| was) my\b"#, #"do you (remember|know|recall)\b"#, #"did i (tell|say|mention|share)"#,
        #"what did i (tell|say|mention|share)"#, #"who am i\b"#, #"where do i (live|work|stay)"#,
        #"what do i (like|love|prefer|do)\b"#, #"remind me (what|of)"#, #"which .* do i (like|prefer)"#,
        #"\bmer[aie] .*\bkya (hai|tha|thi|the)\b"#, #"\bmaine .*\b(bataya|kaha|bola)"#, #"\byaad hai\b"#,
        #"\bmujhe kya pasand"#, #"\bmain kahan (rehta|rehti|kaam)"#, #"\bmera naam\b"#, #"kya yaad"#,
        #"मेर[ाीे] .*क्या"#, #"मैंने .*बताया"#, #"याद है"#, #"मुझे क्या पसंद"#, #"मैं कहाँ (रहता|रहती)"#,
    ]

    public static func isMemoryQuestion(_ text: String) -> Bool {
        let l = text.lowercased()
        // "What is my PIN" counts; "what is my best option for X" (a request) usually doesn't end with a fact noun,
        // but we accept a few false positives: the answer is grounded in memory or "I don't know".
        return memoryQuestionPatterns.contains { l.range(of: $0, options: .regularExpression) != nil }
    }

    /// Statements about the user worth remembering ("my name is", "mujhe chai pasand hai", "मैं दिल्ली में रहता हूँ").
    public static func isSelfStatement(_ text: String) -> Bool {
        let l = " " + text.lowercased() + " "
        if l.contains("?") || isMemoryQuestion(text) { return false }
        let questionStarts = ["what ", "how ", "why ", "when ", "where ", "who ", "which ", "can you", "could you",
                              "kya ", "kaise ", "kyun ", "kab ", "kahan ", "kaun ", "क्या ", "कैसे "]
        let trimmed = l.trimmingCharacters(in: .whitespaces)
        if questionStarts.contains(where: { trimmed.hasPrefix($0) }) { return false }
        let markers = [" my ", " i am ", " i'm ", " im ", " i like ", " i love ", " i live ", " i work ", " i have ",
                       " i prefer ", " i stay ", " call me ", " remember that ", " i was born ", " i study ",
                       " mera ", " meri ", " mere ", " main ", " mujhe ", " humara ", " hamara ",
                       " मेरा ", " मेरी ", " मेरे ", " मैं ", " मुझे ", " हमारा "]
        return markers.contains { l.contains($0) }
    }

    // MARK: writing

    /// Stores a user turn if it's a statement about them. Returns what was stored.
    @discardableResult
    public func remember(userText: String, turnId: UUID, at date: Date = Date()) -> [MemoryItem] {
        guard !items.contains(where: { $0.turnId == turnId }) else { return [] }  // no duplicate writes
        let r = PrivacyFirewall.redact(userText)
        var added: [MemoryItem] = []
        for s in r.secrets {
            let item = MemoryItem(id: UUID(), text: "User's \(s.label) is [PRIVATE]", createdAt: date, turnId: turnId,
                                  kind: .secret, secret: s, concepts: ["secret"] + Self.concepts(s.label))
            items.append(item); added.append(item)
        }
        let safe = PrivacyFirewall.normalize(userText)
        if Self.isSelfStatement(userText) {
            let stored = r.hadSecret ? r.safeText : safe
            if !stored.isEmpty, !(r.hadSecret && r.nothingLeft) {
                let item = MemoryItem(id: UUID(), text: stored, createdAt: date, turnId: turnId, kind: .statement,
                                      secret: nil, concepts: Self.concepts(stored))
                items.append(item); added.append(item)
            }
        }
        if !added.isEmpty { save() }
        return added
    }

    public func delete(_ id: UUID) { items.removeAll { $0.id == id }; save() }
    public func clear() { items.removeAll(); save() }

    func save() {
        guard let url = fileURL, let data = try? JSONEncoder().encode(items) else { return }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: url, options: [.atomic])
        #endif
    }

    // MARK: reading

    public static func concepts(_ text: String) -> [String] {
        let words = LanguageDetector.tokenize(text)
        var out = Set<String>()
        for w in words {
            for (concept, members) in conceptGroups where members.contains(w) { out.insert("#" + concept) }
            if w.count >= 3, !stopwords.contains(w) { out.insert(w) }
        }
        return Array(out)
    }

    /// The most relevant stored statements for a question, newest first among equals.
    public func evidence(for query: String, limit: Int = 3) -> [MemoryItem] {
        let q = Set(Self.concepts(query))
        guard !q.isEmpty else { return [] }
        // "name" and "like" are attributes, not subjects. If the question names a subject
        // (sister, dog, car...), the evidence must be about that subject too, so
        // "what's my sister's name?" never borrows "my name is Aditya".
        let generic: Set<String> = ["#name", "#like"]
        let querySubjects = q.filter { $0.hasPrefix("#") && !generic.contains($0) }
        let scored = items.compactMap { item -> (MemoryItem, Int)? in
            let overlap = q.intersection(item.concepts)
            if !querySubjects.isEmpty && querySubjects.isDisjoint(with: item.concepts) { return nil }
            let itemSubjects = Set(item.concepts.filter { $0.hasPrefix("#") && !generic.contains($0) })
            if querySubjects.isEmpty && !itemSubjects.isEmpty && overlap.allSatisfy({ generic.contains($0) }) {
                return nil  // "what's my name?" should not pick "my dog's name is Bruno"
            }
            // A concept match (#name) is required, or two shared words; one shared word alone is too weak.
            let conceptHits = overlap.filter { $0.hasPrefix("#") }.count
            let score = conceptHits * 3 + (overlap.count - conceptHits)
            return (conceptHits > 0 || overlap.count >= 2) ? (item, score) : nil
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.createdAt > $1.0.createdAt }
            .prefix(limit).map(\.0)
    }

    /// If the user asks for a private value they shared ("what's my bank PIN?"), the newest match.
    public func secret(for query: String) -> Secret? {
        let l = query.lowercased()
        let asked = ["pin", "पिन", "otp", "ओटीपी", "password", "पासवर्ड", "cvv", "card"].filter { l.contains($0) }
        guard !asked.isEmpty else { return nil }
        return items.reversed().compactMap(\.secret).first { s in
            asked.contains { s.label.contains($0) || s.kind.lowercased().contains($0) }
        }
    }

    /// Verification: an answer is grounded if it says "don't know" or shares a meaningful word with the evidence.
    public static func isGrounded(answer: String, evidence: [MemoryItem]) -> Bool {
        let a = answer.lowercased()
        let abstains = ["don't know", "do not know", "nahi pata", "नहीं पता", "not sure"].contains { a.contains($0) }
        if abstains { return true }
        let answerWords = Set(LanguageDetector.tokenize(a).filter { $0.count >= 3 && !stopwords.contains($0) })
        let evidenceWords = Set(evidence.flatMap { LanguageDetector.tokenize($0.text) }.filter { $0.count >= 3 && !stopwords.contains($0) })
        return !answerWords.intersection(evidenceWords).isEmpty
    }
}
