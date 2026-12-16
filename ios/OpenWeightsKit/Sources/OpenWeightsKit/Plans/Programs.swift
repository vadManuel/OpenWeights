import Foundation
import GRDB

/// A multi-week program expanded into dated sessions (docs/plan-schema.md → Program).
/// Each week applies its `rpe_offset` and `volume_scale` to the templates.
public struct ProgramSchedule: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: String // "w2-3": week 2, third session of the rotation
        public var week: Int
        /// The template it comes from ("A").
        public var template: String = ""
        public var index: Int
        public var date: String
        public var phase: String
        public var note: String?
        public var session: SessionPlan
    }

    public var entries: [Entry]
    public var weeks: Int

    public init(_ program: ProgramPlan, calendar: LocalCalendar) {
        weeks = program.weeks.count
        let templates = Dictionary(uniqueKeysWithValues: program.templates.map { ($0.ref, $0) })
        let useDays = (program.days?.count ?? 0) == program.rotation.count
        var out: [Entry] = []
        for week in program.weeks {
            let weekStart = program.weekStart(week.week, calendar: calendar)
            // Days left in this week: 7, or fewer in a first week that starts mid-week.
            let monday = program.calendar_weeks == true ? calendar.weekStart(weekStart) : weekStart
            let span = 7 - calendar.days(from: monday, to: weekStart)
            for (i, ref) in program.rotation.enumerated() {
                guard var s = templates[ref] else { continue }
                var date: String
                if useDays, let day = program.days?[i] {
                    // Its weekday in this week; a first week that starts after it has none.
                    guard let d = (0..<span).map({ calendar.adding(days: $0, to: weekStart) }).first(where: { calendar.weekdayKey($0) == day }) else { continue }
                    date = d
                } else {
                    date = calendar.adding(days: i * span / max(1, program.rotation.count), to: weekStart)
                }
                s.ref = "w\(week.week)-\(i + 1)"
                if let moved = program.moved?[s.ref] { date = moved }
                s.date = date
                s.encouragement = week.encouragement.flatMap { i < $0.count ? $0[i] : nil }
                s.blocks = s.blocks.enumerated().map { k, b in
                    guard b.type == "cardio" else { return Self.adjust(b, rpeOffset: week.rpe_offset ?? 0, volume: week.volume_scale ?? 1) }
                    // Warm-up and cool-down cardio stays as planned; the rest follows the week's
                    // cardio scale and, for "auto" blocks, how the last sessions went.
                    guard b.phase == nil || b.phase == "main" else { return b }
                    let auto = b.progression == "auto" ? program.cardio_progress?[CardioProgress.key(template: ref, block: k)]?.factor ?? 1 : 1
                    return b.scalingCardio(by: (week.cardio_scale ?? 1) * auto)
                }
                out.append(Entry(id: s.ref, week: week.week, template: ref, index: i, date: date, phase: week.phase, note: week.note, session: s))
            }
        }
        entries = out.sorted { ($0.date, $0.index) < ($1.date, $1.index) }
    }

    static func adjust(_ block: Block, rpeOffset: Double, volume: Double) -> Block {
        var b = block
        b.exercises = b.exercises?.map { p in
            var p = p
            p.sets = p.sets.map { g in
                var g = g
                g.count = max(1, Int((Double(g.count) * volume).rounded()))
                if let rpe = g.intensity.rpe { g.intensity.rpe = min(10, max(5, rpe + rpeOffset)) }
                return g
            }
            return p
        }
        return b
    }

    public func week(containing day: String) -> Int? {
        guard let first = entries.first?.date, day >= first else { return entries.isEmpty ? nil : 1 }
        return entries.last { $0.date <= day }?.week
    }

    public var lastDate: String? { entries.last?.date }
}

/// Program lifecycle: accept an incoming program (replacing the active one), track which
/// sessions are done, and finish it once its last week has passed.
public struct Programs: Sendable {
    public let db: AppDatabase
    public let calendar: LocalCalendar

    public init(db: AppDatabase, timeZone: TimeZone = .current) {
        self.db = db
        calendar = LocalCalendar(timeZone: timeZone)
    }

    /// Sessions logged from a program carry this as their plan id.
    public static func sessionPlanId(program: String, entry: String) -> String { "\(program):\(entry)" }

    public func active() throws -> PlanRecord? {
        try db.writer.read { try PlanRecord.filter(Column("kind") == "program" && Column("status") == "active").fetchOne($0) }
    }

    public func incoming() throws -> [PlanRecord] {
        try db.writer.read {
            try PlanRecord.filter(Column("kind") == "program" && Column("status") == "inbox").order(Column("received_at").desc).fetchAll($0)
        }
    }

    public func accept(_ id: String) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE plan SET status = 'replaced' WHERE kind = 'program' AND status = 'active' AND id != ?", arguments: [id])
            try db.execute(sql: "UPDATE plan SET status = 'active' WHERE id = ? AND kind = 'program'", arguments: [id])
        }
    }

    public func decline(_ id: String) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE plan SET status = 'skipped' WHERE id = ?", arguments: [id]) }
    }

    /// Entry ids with a logged session.
    public func completed(_ programId: String) throws -> Set<String> {
        try db.writer.read { db in
            let ids = try String.fetchAll(db, sql: "SELECT plan_id FROM session WHERE plan_id LIKE ?", arguments: ["\(programId):%"])
            return Set(ids.map { String($0.dropFirst(programId.count + 1)) })
        }
    }

    /// Moves one planned workout to another day: a program's entry ("w2-3") or a plan's
    /// session (by ref). Kept in the plan as received, so backups and the week views carry it.
    public func move(planId: String, ref: String, to day: String) throws {
        try db.writer.write { db in
            guard var record = try PlanRecord.fetchOne(db, key: planId) else { return }
            if record.kind == "program" {
                guard case .object(var root) = record.payload, case .object(var program)? = root["program"] else { return }
                var moved: [String: JSONValue] = [:]
                if case .object(let m)? = program["moved"] { moved = m }
                moved[ref] = .string(day)
                program["moved"] = .object(moved)
                root["program"] = .object(program)
                record.payload = .object(root)
            } else {
                guard case .object(var root) = record.payload, case .object(var plan)? = root["plan"],
                      case .array(var sessions)? = plan["sessions"] else { return }
                for i in sessions.indices {
                    guard case .object(var o) = sessions[i], o["ref"] == .string(ref) else { continue }
                    o["date"] = .string(day)
                    sessions[i] = .object(o)
                }
                plan["sessions"] = .array(sessions)
                root["plan"] = .object(plan)
                record.payload = .object(root)
            }
            try record.update(db)
        }
    }

    /// Marks the active program completed once its last scheduled day has passed.
    public func finishIfOver(today: String) throws {
        guard let p = try active(), let program = p.programPlan,
              let last = ProgramSchedule(program, calendar: calendar).lastDate, today > last else { return }
        try db.writer.write { try $0.execute(sql: "UPDATE plan SET status = 'completed' WHERE id = ?", arguments: [p.id]) }
    }
}
