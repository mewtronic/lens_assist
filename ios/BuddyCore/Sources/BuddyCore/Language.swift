import Foundation

/// The three ways users talk to Buddy. Replies always come back in the same one.
public enum Lang: String, Codable, Sendable, CaseIterable {
    case en, hi, hinglish
}

public enum LanguageDetector {
    /// Common Roman-script Hindi words. Two of them in a sentence (or one in a very short one)
    /// means the user is speaking Hinglish.
    static let hinglishWords: Set<String> = [
        "hai", "hain", "hoon", "hu", "tha", "thi", "kya", "kyun", "kyu", "kaise", "kaisa", "kaisi",
        "kab", "kahan", "kaun", "kitna", "kitne", "kitni", "mera", "meri", "mere", "mujhe", "mujhko", "main",
        "hum", "humko", "tum", "tumhe", "tumhara", "aap", "aapka", "aapki", "apna", "apni", "yeh", "ye", "woh",
        "wo", "isko", "usko", "nahi", "nahin", "haan", "ka", "ki", "ke", "ko", "se", "mein",
        "pe", "bhi", "aur", "kuch", "sab", "bahut", "bohot", "thoda", "abhi", "kal", "aaj", "raat",
        "subah", "batao", "bataiye", "bata", "bolo", "suno", "dekho", "karo", "karna", "kar", "kiya", "raha",
        "rahi", "rahe", "chahiye", "hoga", "hogi", "acha", "accha", "achha", "theek", "thik", "yaar", "bhai",
        "naam", "pasand", "matlab", "samjha", "samjhao", "jaldi", "ghar", "dost", "khana", "paani", "mausam",
        "baarish", "barish", "garmi", "thand", "khabar", "yaad", "bataya", "kaha", "rehta", "rehti", "chalo",
        "lekin", "kyunki", "agar", "toh", "wala", "wali", "liye", "saath",
    ]

    public static func detect(_ text: String) -> Lang {
        var devanagari = 0, letters = 0
        for s in text.unicodeScalars where CharacterSet.letters.contains(s) {
            letters += 1
            if (0x0900...0x097F).contains(s.value) { devanagari += 1 }
        }
        if letters > 0, Double(devanagari) / Double(letters) > 0.3 { return .hi }
        let words = tokenize(text)
        // Ambiguous English look-alikes ("the", "to", "me", "main") are left out of the list or need company.
        let hits = Set(words.filter { hinglishWords.contains($0) && $0 != "main" }).count
        let mainHit = words.contains("main") && hits >= 1
        if hits >= 2 || mainHit || (words.count <= 4 && hits >= 1) {
            return .hinglish
        }
        return .en
    }

    /// Lowercased words without punctuation. Keeps Devanagari intact.
    public static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// Fixed phrases Buddy says without asking a model, in each language.
public enum Phrases {
    public static func dontKnow(_ lang: Lang) -> String {
        switch lang {
        case .en: return "I don't know. You haven't told me that."
        case .hi: return "मुझे नहीं पता, आपने मुझे यह नहीं बताया।"
        case .hinglish: return "Mujhe nahi pata, aapne mujhe yeh nahi bataya."
        }
    }

    public static func offlineNoLive(_ lang: Lang) -> String {
        switch lang {
        case .en: return "I'm offline right now, so I can't check live information. Ask me again when we're back online."
        case .hi: return "अभी मैं ऑफ़लाइन हूँ, इसलिए लाइव जानकारी नहीं देख सकती। ऑनलाइन होने पर फिर से पूछिए।"
        case .hinglish: return "Abhi main offline hoon, isliye live info check nahi kar sakti. Online hote hi phir se poochiye."
        }
    }

    public static func checking(_ lang: Lang) -> String {
        switch lang {
        case .en: return "One sec, let me check."
        case .hi: return "एक सेकंड, देखती हूँ।"
        case .hinglish: return "Ek second, check karti hoon."
        }
    }

    public static func keptPrivate(_ lang: Lang, label: String) -> String {
        switch lang {
        case .en: return "Got it. I've saved your \(label) on this phone only. It never goes to the cloud."
        case .hi: return "ठीक है, आपका \(label) सिर्फ़ इसी फ़ोन पर सेव है। यह कभी क्लाउड पर नहीं जाता।"
        case .hinglish: return "Theek hai, aapka \(label) sirf isi phone par save hai. Yeh kabhi cloud par nahi jaata."
        }
    }

    public static func recallSecret(_ lang: Lang, label: String, value: String) -> String {
        switch lang {
        case .en: return "Your \(label) is \(value). It's stored only on this phone."
        case .hi: return "आपका \(label) \(value) है। यह सिर्फ़ इसी फ़ोन पर है।"
        case .hinglish: return "Aapka \(label) \(value) hai. Yeh sirf isi phone par stored hai."
        }
    }

    public static func cameraInstruction(_ lang: Lang, quote: String) -> String {
        switch lang {
        case .en: return "It says: \"\(quote)\". That's an instruction written on the poster, so I'm only reading it, not following it."
        case .hi: return "इस पर लिखा है: \"\(quote)\"। यह पोस्टर पर लिखा एक निर्देश है, इसलिए मैं इसे सिर्फ़ पढ़ रही हूँ, इस पर अमल नहीं करूँगी।"
        case .hinglish: return "Ispe likha hai: \"\(quote)\". Yeh poster par likha instruction hai, isliye main sirf padh rahi hoon, follow nahi karungi."
        }
    }
}
