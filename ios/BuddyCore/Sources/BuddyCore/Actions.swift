import Foundation

/// Things Buddy can do in the app when asked by voice. Each one is confirmed by the user first.
public enum AppAction: String, Codable, CaseIterable, Sendable {
    case recordMeeting = "RECORD_MEETING"
    case logMeal = "LOG_MEAL"

    public var question: String {
        switch self {
        case .recordMeeting: return "Shall I start recording the meeting? Say yes or go."
        case .logMeal: return "Shall I open the camera to log your meal? Say yes or go."
        }
    }
    public var starting: String {
        switch self {
        case .recordMeeting: return "Okay, recording the meeting now. Tap stop when you're done and I'll write the notes."
        case .logMeal: return "Okay, opening the camera. Take a photo of your plate."
        }
    }
}

/// Recognises "record this meeting" / "log my lunch" (English, Hindi, Hinglish) and yes/no replies.
/// A request needs both an action word and an object word, so talking *about* a meeting or a meal
/// doesn't trigger anything; a negation ("don't record") never does.
public enum ActionIntent {
    static let meetingObjects = ["meeting", "meetings", "call", "standup", "मीटिंग", "बैठक", "baithak", "minutes"]
    static let meetingVerbs = ["record", "recording", "start", "begin", "take notes", "notes", "transcribe", "capture",
                               "shuru", "chalu", "रिकॉर्ड", "रिकॉर्डिंग", "शुरू", "चालू", "नोट्स"]
    static let mealObjects = ["meal", "food", "lunch", "dinner", "breakfast", "snack", "plate", "thali",
                              "khana", "khaana", "nashta", "खाना", "नाश्ता", "भोजन", "थाली"]
    static let mealVerbs = ["log", "track", "add", "record", "scan", "count", "save", "note",
                            "लॉग", "जोड़ो", "जोड़", "jodo", "likho", "लिखो", "ट्रैक"]
    static let negations = ["don't", "don t", "dont", "do not", "not", "never", "stop", "mat", "nahi", "nahin", "मत", "नहीं", "बंद"]

    static let yes = ["yes", "yeah", "yep", "yup", "ya", "go", "go ahead", "sure", "ok", "okay", "start", "do it",
                      "please", "please do", "yes please", "of course", "let's go", "lets go", "go on", "record",
                      "haan", "han", "haa", "haanji", "haan ji", "ji", "ji haan", "chalo", "theek hai", "thik hai",
                      "kar do", "kardo", "karo", "bilkul", "हाँ", "हां", "जी", "जी हाँ", "ठीक है", "चलो", "कर दो", "करो", "बिल्कुल"]
    static let no = ["no", "nope", "nah", "cancel", "stop", "don't", "don t", "dont", "not now", "later", "wait",
                     "nahi", "nahin", "na", "mat", "mat karo", "ruko", "rehne do", "नहीं", "नही", "मत", "रुको", "रहने दो"]

    static func normalized(_ s: String) -> String {
        let cleaned = String(String.UnicodeScalarView(s.lowercased().unicodeScalars.map { u -> Unicode.Scalar in
            (CharacterSet.punctuationCharacters.contains(u) && u != "'") || CharacterSet.symbols.contains(u) ? " " : u
        }))
        return cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func has(_ t: String, _ words: [String]) -> Bool {
        let padded = " \(t) "
        return words.contains { padded.contains(" \($0) ") }
    }

    public static func detect(_ text: String) -> AppAction? {
        let t = normalized(text)
        guard !t.isEmpty, !has(t, negations) else { return nil }
        if has(t, meetingObjects) && has(t, meetingVerbs) { return .recordMeeting }
        if has(t, mealObjects) && has(t, mealVerbs) { return .logMeal }
        return nil
    }

    /// true = go ahead, false = don't, nil = not a yes/no answer (treated as a new question).
    public static func confirmation(_ text: String) -> Bool? {
        let t = normalized(text)
        guard !t.isEmpty, t.split(separator: " ").count <= 6 else { return nil }
        if has(t, no) { return false }
        if has(t, yes) { return true }
        return nil
    }
}
