import Foundation

public struct ActionItem: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var task: String
    public var owner: String   // "Open" when nobody took it
    public var due: String     // "No date" when none was said
    public init(task: String, owner: String, due: String) { self.task = task; self.owner = owner; self.due = due }
}

public struct MeetingNotes: Codable, Equatable, Sendable {
    public var summary: [String] = []
    public var decisions: [String] = []
    public var actions: [ActionItem] = []
    public var dropped: [String] = []
    public var secondsToNotes: Double = 0
    public var model: String = ""
    public init(summary: [String] = [], decisions: [String] = [], actions: [ActionItem] = [], dropped: [String] = []) {
        self.summary = summary; self.decisions = decisions; self.actions = actions; self.dropped = dropped
    }
}

/// Turns the on-phone model's notes into structured notes, then checks them against what was said.
public enum NotesCheck {
    public static func parse(_ text: String) -> MeetingNotes {
        var n = MeetingNotes()
        var section = ""
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let upper = line.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
            if upper.hasPrefix("SUMMARY") { section = "s"; continue }
            if upper.hasPrefix("DECISION") { section = "d"; continue }
            if upper.hasPrefix("ACTION") { section = "a"; continue }
            if upper.hasPrefix("DROPPED") { section = "x"; continue }
            guard line.hasPrefix("-") || line.hasPrefix("•") || line.hasPrefix("*") || line.first?.isNumber == true else { continue }
            let item = line.drop(while: { "-•* .0123456789)".contains($0) }).trimmingCharacters(in: .whitespaces)
            guard !item.isEmpty, !["none", "n/a", "nothing"].contains(item.lowercased()) else { continue }
            switch section {
            case "s": n.summary.append(item)
            case "d": n.decisions.append(item)
            case "x": n.dropped.append(item)
            case "a":
                let parts = item.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                n.actions.append(ActionItem(task: parts.first ?? item, owner: parts.count > 1 ? parts[1] : "OPEN",
                                            due: parts.count > 2 ? parts[2] : "NONE"))
            default: break
            }
        }
        return n
    }

    /// Nothing made up: an owner must be a speaker or a name said in the meeting, a due date must have been
    /// said, and an idea that was dropped can't also be listed as a decision.
    public static func verify(_ notes: MeetingNotes, speakers: [String], said: String) -> MeetingNotes {
        var n = notes
        let text = said.lowercased()
        let names = Set(speakers.map { $0.lowercased() })
        let empty: Set<String> = ["", "open", "none", "no one", "nobody", "unassigned", "tbd", "n/a", "unknown"]
        n.actions = n.actions.map { a in
            var a = a
            let owner = a.owner.lowercased().trimmingCharacters(in: .whitespaces)
            let ownerSaid = owner.split(separator: " ").contains { w in
                w.count > 2 && text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: String(w)))\\b", options: .regularExpression) != nil
            }
            a.owner = (!empty.contains(owner) && (names.contains(owner) || ownerSaid)) ? a.owner : "Open"
            let due = a.due.lowercased().trimmingCharacters(in: .whitespaces)
            let dueWords = due.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
                .filter { $0.count > 1 && !["by", "the", "on", "of", "end", "before", "next"].contains($0) }
            let dueSaid = !dueWords.isEmpty && dueWords.allSatisfy { text.contains($0) }
            a.due = (!["", "none", "no date", "n/a", "tbd", "unknown"].contains(due) && dueSaid) ? a.due : "No date"
            return a
        }
        n.decisions = n.decisions.filter { d in !n.dropped.contains { similar($0, d) } }
        return n
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        let x = Set(a.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { $0.count > 3 })
        let y = Set(b.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { $0.count > 3 })
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Double(x.intersection(y).count) / Double(min(x.count, y.count)) >= 0.6
    }
}
