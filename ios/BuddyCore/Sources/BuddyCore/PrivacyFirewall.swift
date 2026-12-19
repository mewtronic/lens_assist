import Foundation

/// A private value the user said (bank PIN, OTP, password, card number). It stays on the phone.
public struct Secret: Codable, Equatable, Sendable {
    public var kind: String   // "PIN", "OTP", "password", "card number", "key"
    public var value: String
    public var label: String  // what the user called it, e.g. "bank PIN"
}

public struct Redaction: Sendable {
    /// Text that is safe to send to the cloud. Secret values are replaced with [PRIVATE].
    public var safeText: String
    public var secrets: [Secret]
    public var hadSecret: Bool { !secrets.isEmpty }
    /// True when nothing meaningful is left once private sentences are dropped.
    public var nothingLeft: Bool
}

/// Runs on the phone before any network call. Detects PINs, OTPs, passwords, card numbers and
/// API keys in English, Hindi and Hinglish, including numbers spoken as words ("char aath do ek").
public enum PrivacyFirewall {
    static let secretWord = #"(?:(?:bank|atm|upi|card|debit|credit)\s+)?(?:pin|otp|one[- ]time(?:\s+password)?|password|passcode|pass code|cvv|पिन|ओटीपी|पासवर्ड|पासकोड)"#
    static let digitRun = #"\d(?:[ ,.\-]?\d){2,7}"#

    static let valueAfter = try! NSRegularExpression(
        pattern: "(" + secretWord + #")\b[^\d\n]{0,30}?("# + digitRun + ")", options: [.caseInsensitive])
    static let valueBefore = try! NSRegularExpression(
        pattern: "(" + digitRun + #")[^\d\n]{0,20}?("# + secretWord + ")", options: [.caseInsensitive])
    static let passwordText = try! NSRegularExpression(
        pattern: #"((?:password|passcode|पासवर्ड))\s*(?:is|hai|=|:|है)\s*(\S{3,})"#, options: [.caseInsensitive])
    static let apiKey = try! NSRegularExpression(pattern: #"\b(AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_\-]{16,})\b"#)
    static let cardCandidate = try! NSRegularExpression(pattern: #"(?:\d[ \-]?){13,19}"#)

    // Spoken digits, so "my pin is four eight two one" is caught too.
    static let numberWords: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9", "oh": "0",
        "shunya": "0", "ek": "1", "do": "2", "teen": "3", "char": "4", "chaar": "4", "paanch": "5", "panch": "5",
        "chhe": "6", "chheh": "6", "che": "6", "saat": "7", "aath": "8", "nau": "9",
        "शून्य": "0", "एक": "1", "दो": "2", "तीन": "3", "चार": "4", "पांच": "5", "पाँच": "5", "छह": "6", "छः": "6",
        "सात": "7", "आठ": "8", "नौ": "9",
    ]

    /// Converts Devanagari digits and runs of 3+ spoken digit words into ASCII digits.
    public static func normalize(_ text: String) -> String {
        var s = ""
        for ch in text {
            if let v = ch.unicodeScalars.first?.value, (0x0966...0x096F).contains(v) {
                s.append(Character(UnicodeScalar(v - 0x0966 + 0x30)!))
            } else { s.append(ch) }
        }
        // Replace runs of number words (3 or more in a row) with digits.
        let parts = s.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out: [String] = []
        var run: [String] = []
        func flush() {
            if run.count >= 3 { out.append(run.map { numberWords[$0.lowercased().trimmingCharacters(in: .punctuationCharacters)]! }.joined()) }
            else { out.append(contentsOf: run) }
            run.removeAll()
        }
        for p in parts {
            let key = p.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if numberWords[key] != nil { run.append(p) } else { flush(); out.append(p) }
        }
        flush()
        return out.joined(separator: " ")
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0, alt = false
        for ch in digits.reversed() {
            guard var d = ch.wholeNumberValue else { return false }
            if alt { d *= 2; if d > 9 { d -= 9 } }
            sum += d; alt.toggle()
        }
        return sum % 10 == 0
    }

    static func kind(of word: String) -> String {
        let w = word.lowercased()
        if w.contains("otp") || w.contains("one") || w.contains("ओटीपी") { return "OTP" }
        if w.contains("password") || w.contains("pass") || w.contains("पासवर्ड") || w.contains("पासकोड") { return "password" }
        if w.contains("cvv") { return "CVV" }
        return "PIN"
    }

    /// Finds every secret in `text` and returns a copy that is safe to send.
    public static func redact(_ text: String) -> Redaction {
        var s = normalize(text)
        var secrets: [Secret] = []

        func replace(_ re: NSRegularExpression, valueGroup: Int, labelGroup: Int?) {
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let valueRange = m.range(at: valueGroup)
                let value = ns.substring(with: valueRange)
                if value == "[PRIVATE]" { continue }
                let label = labelGroup.map { ns.substring(with: m.range(at: $0)).trimmingCharacters(in: .whitespaces) } ?? "key"
                secrets.append(Secret(kind: labelGroup == nil ? "key" : kind(of: label), value: value.filter { !$0.isWhitespace && $0 != "," && $0 != "-" && $0 != "." || labelGroup == nil },
                                      label: label.lowercased()))
                s = (s as NSString).replacingCharacters(in: valueRange, with: "[PRIVATE]")
            }
        }
        replace(passwordText, valueGroup: 2, labelGroup: 1)
        replace(valueAfter, valueGroup: 2, labelGroup: 1)
        replace(valueBefore, valueGroup: 1, labelGroup: 2)
        replace(apiKey, valueGroup: 1, labelGroup: nil)

        // Card numbers: 13-19 digits that pass the Luhn check.
        let ns = s as NSString
        for m in cardCandidate.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let raw = ns.substring(with: m.range)
            let digits = raw.filter(\.isNumber)
            if (13...19).contains(digits.count), luhn(digits) {
                secrets.append(Secret(kind: "card number", value: digits, label: "card number"))
                s = (s as NSString).replacingCharacters(in: m.range, with: "[PRIVATE] ")
            }
        }

        // Drop sentences that only state a secret ("My OTP is [PRIVATE].") when other sentences remain.
        let sentences = splitSentences(s)
        let kept = sentences.filter { !$0.contains("[PRIVATE]") || isRequest($0) }
        var safe = (kept.isEmpty ? sentences : kept).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !secrets.isEmpty && kept.isEmpty { safe = "" }
        let meaningful = safe.replacingOccurrences(of: "[PRIVATE]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return Redaction(safeText: safe, secrets: secrets, nothingLeft: meaningful.count < 3)
    }

    /// True when the text still contains something that looks secret. Used to fail closed.
    public static func containsSecret(_ text: String) -> Bool {
        let r = redact(text)
        return r.hadSecret
    }

    static func splitSentences(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in text {
            cur.append(ch)
            if ".?!।\n".contains(ch) {
                let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(t) }
                cur = ""
            }
        }
        let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { out.append(t) }
        return out
    }

    /// A sentence that asks for something, so it must survive even if it mentions a secret.
    static func isRequest(_ s: String) -> Bool {
        let l = s.lowercased()
        if l.contains("?") { return true }
        let markers = ["what", "how", "why", "when", "where", "which", "who", "can you", "could you", "please",
                       "tell me", "explain", "kya", "kaise", "kyun", "kab", "kahan", "batao", "bataiye", "samjhao",
                       "क्या", "कैसे", "क्यों", "बताओ", "बताइए", "समझाओ"]
        return markers.contains { l.contains($0) }
    }
}
