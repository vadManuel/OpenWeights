import Foundation

/// Exercise names as people read them: without the numbering some plans put in front
/// ("1a. Bench Press", "A1: Row", "A1 Bench Press"). Blocks already set the order and
/// supersets. Names like "T-Bar Row" or "21s Curl" are left alone. Mirrors the server's
/// plainExerciseName, which cleans new plans; this cleans plans saved before it did.
public enum ExerciseName {
    public static func plain(_ name: String) -> String {
        var s = name
        if let r = s.firstMatch(of: /^\s*[A-Za-z]?\d{1,2}[A-Za-z]?\s*[.):\u{2013}\u{2014}-]\s+/) { s.removeSubrange(r.range) }
        if let r = s.firstMatch(of: /^\s*[A-Za-z]\d{1,2}[a-z]?\s+(?=[A-Z])/) { s.removeSubrange(r.range) }
        // "Run: easy (Thursday)": the day is already on the row.
        if let r = s.firstMatch(of: /\s*\((Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day\)\s*$/) { s.removeSubrange(r.range) }
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? name.trimmingCharacters(in: .whitespaces) : t
    }
}
