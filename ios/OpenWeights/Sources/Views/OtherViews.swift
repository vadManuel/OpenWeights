import AVFoundation
import OpenWeightsKit
import GRDB
import SwiftUI
import UserNotifications

// MARK: History

/// The History list. Pages come in as you scroll (HistoryPages) and the List keeps only the
/// rows on screen, so years of Apple Health workouts scroll like a week's.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var sessions: [WorkoutSession] = []
    @State private var stats: [String: SessionStats] = [:]
    @State private var weekStarts: [String: String] = [:]
    @State private var items: [Item] = []
    @State private var next: HistoryPages.Cursor?
    @State private var loadingMore = false
    /// The search the loaded pages answer ("" for everything).
    @State private var shownQuery = ""
    @State private var loaded = false
    @State private var gymNames: [String: String] = [:]
    @State private var total = 0
    @State private var query = ""
    @State private var opened: String?
    @State private var standing: Standing?
    @Environment(\.dynamicTypeSize) private var type

    /// A week's heading, or a workout in it.
    enum Item: Identifiable {
        case week(title: String, totals: String, first: Bool)
        case session(WorkoutSession, last: Bool, index: Int)
        var id: String {
            switch self { case let .week(title, _, _): "w:" + title; case let .session(s, _, _): s.id }
        }
    }

    /// Shown inside Progress (its History view), which owns the navigation stack.
    var body: some View {
        ScrollViewReader { proxy in
        List {
            Group {
                if model.history.isEmpty {
                    ContentUnavailableView("No workouts yet", systemImage: "calendar",
                                           description: Text("Finished workouts show up here."))
                        .padding(.top, 60)
                } else {
                    let month = String(model.today.prefix(7))
                    StatsRow {
                        HistoryStat(value: "\(model.history.filter { $0.localDate.hasPrefix(month) }.count)", label: "this month")
                        HistoryStat(value: "\(max(total, model.history.count))", label: "all time")
                    }
                    .padding(.bottom, 2)
                    if loaded, !shownQuery.isEmpty, sessions.isEmpty {
                        ContentUnavailableView.search(text: shownQuery)
                    }
                    ForEach(items) { item in
                        switch item {
                        case let .week(title, totals, first): weekHeader(title, totals).padding(.top, first ? 16 : 26)
                        case let .session(s, last, index):
                            // The next page starts loading well before the end comes into view.
                            row(s, last: last).onAppear { if index >= sessions.count - 25 { loadMore() } }
                        }
                    }
                    if next != nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                            .onAppear(perform: loadMore)
                    }
                }
                RecentlyDeletedRow().padding(.top, 18).padding(.bottom, 24)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onChange(of: items.count) { // simulator: -OpenWeightsScrollEnd YES walks down through every page
            if DebugFlags.bool("OpenWeightsScrollEnd"), let last = items.last?.id { proxy.scrollTo(last, anchor: .bottom) }
        }
        }
        .task(id: refreshKey) {
            if let q = DebugFlags.string("OpenWeightsHistoryQuery"), query.isEmpty, shownQuery.isEmpty, !loaded { query = q; return } // screenshots
            await refresh()
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search workouts, exercises and dates")
        .navigationDestination(item: $opened) { id in
            if let s = sessions.first(where: { $0.id == id }) { SessionDetail(session: s, gymName: gymNames[s.gymId ?? ""]) }
        }
    }

    /// Changes when a workout is added, edited or deleted, or the search changes.
    var refreshKey: String {
        "\(model.history.map { "\($0.id)\($0.name ?? "")\($0.endedAt?.timeIntervalSince1970 ?? 0)" }.hashValue)/\(model.trash.count)/\(query)"
    }

    func weekHeader(_ title: String, _ totals: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(totals).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
        }
        .padding(.bottom, 6)
    }

    // MARK: Loading

    /// The first page again: a new search starts over; otherwise as many as are loaded, so
    /// the list keeps its place when a workout changes.
    func refresh() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q != shownQuery, !q.isEmpty {
            try? await Task.sleep(for: .milliseconds(250)) // typing
            if Task.isCancelled { return }
        }
        let limit = q == shownQuery ? max(HistoryPages.size, sessions.count) : HistoryPages.size
        guard let page = await Self.read(model.db, model.calendar, after: nil, query: q, limit: limit), !Task.isCancelled else { return }
        if let (count, gyms) = try? await model.db.writer.read({ db in
            (try WorkoutSession.fetchCount(db), Dictionary(uniqueKeysWithValues: try Gym.fetchAll(db).map { ($0.id, $0.name) }))
        }) { total = count; gymNames = gyms }
        sessions = page.sessions; stats = page.stats; weekStarts = page.weekStarts; next = page.next
        shownQuery = q; loaded = true
        standing = await model.loadStanding()
        rebuild()
        if DebugFlags.bool("OpenWeightsOpenSession"), opened == nil { opened = sessions.first?.id } // simulator screenshots
    }

    func loadMore() {
        guard let cursor = next, !loadingMore else { return }
        loadingMore = true
        let q = shownQuery
        Task {
            defer { loadingMore = false }
            guard let page = await Self.read(model.db, model.calendar, after: cursor, query: q, limit: HistoryPages.size),
                  q == shownQuery, next == cursor else { return }
            sessions += page.sessions
            stats.merge(page.stats) { $1 }
            weekStarts.merge(page.weekStarts) { $1 }
            next = page.next
            rebuild()
        }
    }

    nonisolated static func read(_ db: AppDatabase, _ calendar: LocalCalendar, after: HistoryPages.Cursor?,
                                 query: String, limit: Int) async -> HistoryPages.Page? {
        await Task.detached(priority: .userInitiated) {
            try? db.writer.read { try HistoryPages.page($0, after: after, matching: query, limit: limit, calendar: calendar) }
        }.value
    }

    /// Workouts by week, newest first: "This week", "Last week", "Week of Nov 23".
    func rebuild() {
        let thisWeek = model.calendar.weekStart(model.today), lastWeek = model.calendar.adding(days: -7, to: thisWeek)
        let year = String(model.today.prefix(4))
        var weeks: [(monday: String, sessions: [WorkoutSession])] = []
        for s in sessions {
            let monday = weekStarts[s.id] ?? s.localDate
            if weeks.last?.monday == monday { weeks[weeks.count - 1].sessions.append(s) } else { weeks.append((monday, [s])) }
        }
        var out: [Item] = [], index = 0
        for (i, w) in weeks.enumerated() {
            let title = w.monday == thisWeek ? "This week" : w.monday == lastWeek ? "Last week"
                : "Week of " + (model.calendar.date(w.monday)?.formatted(.dateTime.month(.abbreviated).day().year(w.monday.hasPrefix(year) ? .omitted : .defaultDigits)) ?? w.monday)
            out.append(.week(title: title, totals: totals(w.sessions), first: i == 0))
            for (j, s) in w.sessions.enumerated() {
                out.append(.session(s, last: j == w.sessions.count - 1, index: index)); index += 1
            }
        }
        items = out
    }

    /// "5 workouts, 4 h 10 min"
    func totals(_ sessions: [WorkoutSession]) -> String {
        let minutes = sessions.compactMap(\.minutes).reduce(0, +)
        let time = minutes >= 60 ? "\(minutes / 60) h\(minutes % 60 > 0 ? " \(minutes % 60) min" : "")" : "\(minutes) min"
        return "\(sessions.count) \(sessions.count == 1 ? "workout" : "workouts")" + (minutes > 0 ? ", \(time)" : "")
    }

    // MARK: Rows

    func row(_ s: WorkoutSession, last: Bool) -> some View {
        let date = model.calendar.date(s.localDate)
        return Button { opened = s.id } label: {
            HStack(alignment: type.isAccessibilitySize ? .top : .center, spacing: 12) {
                VStack(spacing: 0) {
                    Text(date?.formatted(.dateTime.weekday(.abbreviated)) ?? "").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                    Text(date?.formatted(.dateTime.day()) ?? "").font(.stamped(20)).foregroundStyle(Palette.text)
                }
                .frame(minWidth: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(ExerciseName.plain(s.displayName)).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                        if s.source == "healthkit" { TapeTag("Health", .outline).accessibilityLabel("from Apple Health") }
                    }
                    Text(meta(s)).font(.footnote).foregroundStyle(Palette.secondary).lineLimit(2)
                    if let standing {
                        EarnedStrip(awards: standing.earned(in: s.id), bests: standing.bests[s.id] ?? [], units: model.units)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .padding(.vertical, 8).frame(minHeight: 60)
            .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .overlay(alignment: .bottom) { if last { Rectangle().fill(Palette.hairline).frame(height: 1) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { opened = s.id } label: { Label("Open", systemImage: "chevron.right") }
            Button(role: .destructive) { model.deleteWorkout(s) } label: { Label("Delete workout", systemImage: "trash") }
        }
        .accessibilityAction(named: "Delete workout") { model.deleteWorkout(s) }
    }

    func meta(_ s: WorkoutSession) -> String {
        let st = stats[s.id]
        var parts: [String] = []
        // A run or a row: its own time, not the whole session's.
        if let m = (st?.sets ?? 0) == 0 && (st?.cardioS ?? 0) > 0 ? max(1, (st?.cardioS ?? 0) / 60) : s.minutes { parts.append("\(m) min") }
        if let n = st?.sets, n > 0 { parts.append("\(n) \(n == 1 ? "set" : "sets")") }
        if let d = st?.distanceM, d > 0 {
            let u = model.units.distance == .km
            parts.append("\(TrainingMath.number(d / (u ? 1000 : 1609.344), places: 1)) \(u ? "km" : "mi")")
        }
        if let rpe = s.sessionRpe { parts.append("effort \(TrainingMath.number(rpe))") }
        if let g = s.gymId.flatMap({ gymNames[$0] }), gymNames.count > 1 { parts.append(g) }
        return parts.joined(separator: ", ")
    }
}

/// Stats side by side; stacked at the largest text sizes.
struct StatsRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout { content }
    }
}

/// A stamped number over a small label, flat on the page.
struct HistoryStat: View {
    let value: String
    let label: String
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 30
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.stamped(min(size, 64))).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

extension WorkoutSession {
    var displayName: String { name ?? (source == "healthkit" ? "Imported workout" : "Workout") }
    var minutes: Int? { activeSeconds.map { max(1, Int($0 / 60)) } }
}

struct SessionDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: WorkoutSession
    let gymName: String?
    /// A workout from Recently deleted, shown read-only from its stored copy.
    var stored: StoredWorkout? = nil
    var preview: Bool { stored != nil }
    struct ExerciseRow {
        var id: String
        var exerciseId: String
        var name: String
        var sets: [String]
        /// Each set's load (kg), reps and time, to find the one that set a best.
        var raw: [(kg: Double?, reps: Int?, timeS: Int?)] = []
    }
    @State private var rows: [ExerciseRow] = []
    @State private var standing: Standing?
    @State private var cardio: [CardioLog] = []
    @State private var calories: Calories.Estimate?
    @State private var missing: [Calories.Need] = []
    @State private var explaining = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 30

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TapeTag(preview ? "Deleted" : "Done", preview ? .ink : .done)
                    Text([model.calendar.date(session.localDate)?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()), gymName]
                        .compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                }
                Text(ExerciseName.plain(session.displayName)).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                StatsRow {
                    let cardioMin = cardio.reduce(0) { $0 + $1.durationS } / 60
                    HistoryStat(value: rows.isEmpty && cardioMin > 0 ? "\(cardioMin)" : session.minutes.map { "\($0)" } ?? "–", label: "min")
                    let sets = rows.reduce(0) { $0 + $1.sets.count }
                    let meters = cardio.compactMap(\.distanceM).reduce(0, +)
                    if sets == 0 && meters > 0 {
                        // A run or a row: distance says more than "0 sets".
                        let km = model.units.distance == .km
                        HistoryStat(value: TrainingMath.number(meters / (km ? 1000 : 1609.344), places: 1), label: km ? "km" : "mi")
                    } else {
                        HistoryStat(value: "\(sets)", label: sets == 1 ? "set" : "sets")
                    }
                    HistoryStat(value: session.sessionRpe.map { TrainingMath.number($0) } ?? "–", label: "effort")
                    if let calories { HistoryStat(value: "\(Int(calories.total.rounded()))", label: "kcal, est.") }
                }
                caloriesRow
                if let standing, !preview {
                    EarnedSection(awards: standing.earned(in: session.id), bests: standing.bests[session.id] ?? [], units: model.units)
                        .padding(.top, 6)
                }
                VStack(spacing: 0) {
                    ForEach(rows, id: \.id) { r in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(ExerciseName.plain(r.name)).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                                if liftBest(r)?.kind == .firstTime { TapeTag("First time", .outline) }
                            }
                            if let b = liftBest(r), b.kind != .firstTime {
                                Text(BestText(units: model.units).line(b)).font(.subheadline).foregroundStyle(Palette.secondary)
                                    .accessibilityLabel("New best, " + BestText(units: model.units).line(b).replacingOccurrences(of: " × ", with: " for "))
                            }
                            ForEach(Array(r.sets.enumerated()), id: \.offset) { i, set in
                                HStack(spacing: 12) {
                                    Text("\(i + 1)").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary).frame(width: 22, alignment: .leading)
                                    Text(set).font(.stamped(17, weight: .bold)).foregroundStyle(Palette.text)
                                    Spacer()
                                    if bestIndex(r) == i { TapeTag("Best", .best).accessibilityLabel("A new best") }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    }
                    ForEach(cardio) { c in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(CardioSection.label(c.modality), systemImage: CardioSection.symbol(c.modality))
                                .font(.body.weight(.bold)).foregroundStyle(Palette.text)
                            Text(cardioLine(c)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
                            if let climbs = c.climbs, !climbs.isEmpty { ClimbRoutesList(climbs: climbs) }
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        .accessibilityElement(children: .combine)
                    }
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                }
                if let notes = session.notes, !notes.isEmpty { Text(notes).font(.callout).foregroundStyle(Palette.secondary) }
                if session.source == "healthkit" {
                    Text("From Apple Health" + (session.healthSource.map { ", recorded by \($0)" } ?? ""))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                if !preview {
                    Button(role: .destructive) { model.deleteWorkout(session); dismiss() } label: {
                        Label("Delete workout", systemImage: "trash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle(height: 50, fill: true))
                    .foregroundStyle(Palette.danger)
                    .padding(.top, 8)
                    if session.source == "healthkit" {
                        Text("Stays in Apple Health.").font(.footnote).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(ExerciseName.plain(session.displayName))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title) // the stamped name below says it
        .sheet(isPresented: $explaining) { CaloriesExplainer() }
        .task {
            if !preview {
                calories = try? model.db.writer.read { try Calories.estimate(sessionId: session.id, $0) }
                missing = calories == nil ? ((try? model.db.writer.read { try Calories.missing($0, on: session.localDate) }) ?? []) : []
            }
            if let stored {
                let units = model.units
                let byEx = Dictionary(grouping: stored.sets, by: \.sessionExerciseId)
                rows = stored.exercises.map { e in
                    let ex = Catalog.shared.exercise(e.exerciseId)
                    return ExerciseRow(id: e.id, exerciseId: e.exerciseId, name: ex?.name ?? e.exerciseId,
                                       sets: (byEx[e.id] ?? []).sorted { $0.position < $1.position }.map {
                        TrainingMath.setString(measure: ex?.measure ?? .loadReps, load: $0.loadKg.map { units.load(fromKg: $0) },
                                               reps: $0.reps, timeS: $0.timeS, distanceM: $0.distanceM, rpe: $0.rpe)
                    })
                }
                cardio = stored.cardio
                return
            }
            cardio = (try? model.db.writer.read { try CardioLog.filter(Column("session_id") == session.id).order(Column("position")).fetchAll($0) }) ?? []
            let units = model.units
            rows = (try? model.db.writer.read { db in
                try SessionExercise.filter(Column("session_id") == session.id).order(Column("position")).fetchAll(db).map { e in
                    let ex = Catalog.shared.exercise(e.exerciseId)
                    let logs = try SetLog.filter(Column("session_exercise_id") == e.id).order(Column("position")).fetchAll(db)
                    let sets = logs.map {
                        TrainingMath.setString(measure: ex?.measure ?? .loadReps, load: $0.loadKg.map { units.load(fromKg: $0) },
                                               reps: $0.reps, timeS: $0.timeS, distanceM: $0.distanceM, rpe: $0.rpe)
                    }
                    return ExerciseRow(id: e.id, exerciseId: e.exerciseId, name: ex?.name ?? e.exerciseId, sets: sets,
                                       raw: logs.map { ($0.isWarmup ? nil : $0.loadKg, $0.isWarmup ? nil : $0.reps, $0.isWarmup ? nil : $0.timeS) })
                }
            }) ?? []
        }
        .task { if !preview { standing = await model.loadStanding() } }
    }

    /// The best this workout set on a lift (one per lift).
    func liftBest(_ r: ExerciseRow) -> Best? {
        standing?.bests[session.id]?.first { $0.subject == r.exerciseId && [.heaviest, .e1rm, .reps, .hold, .firstTime].contains($0.kind) }
    }

    func bestIndex(_ r: ExerciseRow) -> Int? { liftBest(r).flatMap { setIndex($0, r.raw) } }

    /// The set that set it.
    func setIndex(_ b: Best, _ raw: [(kg: Double?, reps: Int?, timeS: Int?)]) -> Int? {
        let same = { (a: Double?, b: Double?) in abs((a ?? 0) - (b ?? 0)) < 0.01 }
        switch b.kind {
        case .heaviest: return raw.firstIndex { same($0.kg, b.value) && $0.reps == b.reps }
        case .e1rm: return raw.firstIndex { same($0.kg, b.loadKg) && $0.reps == b.reps }
        case .reps: return raw.firstIndex { same($0.kg, b.loadKg) && $0.reps == Int(b.value) }
        case .hold: return raw.firstIndex { $0.timeS == Int(b.value) }
        default: return nil
        }
    }
}

extension SessionDetail {
    /// The breakdown, which explains itself on tap; or what's missing for calories (#12).
    @ViewBuilder var caloriesRow: some View {
        if let c = calories {
            Button { explaining = true } label: {
                HStack {
                    Text((["Active calories, estimated"] + (c.strengthKcal > 0 ? ["strength \(Int(c.strengthKcal))"] : [])
                          + c.cardio.map { "\(CardioSection.label($0.modality).lowercased()) \(Int($0.kcal))" }).joined(separator: ", "))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "info.circle").foregroundStyle(Palette.text)
                }
                .font(.footnote).foregroundStyle(Palette.secondary)
                .frame(minHeight: 44).padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Explains how it's estimated")
        } else if !missing.isEmpty {
            Button {
                model.tab = .you
                model.youPath = [.body]
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("See calories").font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                        Text("Add your \(model.missingWords(missing)) in You › Body").font(.footnote).foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                }
                .card()
            }
            .buttonStyle(.plain)
        }
    }

    func cardioLine(_ c: CardioLog) -> String {
        var parts = ["\(max(1, c.durationS / 60)) min"]
        if let d = c.distanceM, d > 0, let u = CardioUnits.unit(c.modality, model.units) {
            parts.append("\(TrainingMath.number(d / u.meters, places: 2)) \(u.label)")
        }
        if c.indoor == true { parts.append("indoor") }
        if let i = c.inclinePct { parts.append("\(TrainingMath.number(i))% incline") }
        if let r = c.resistance, let name = WorkoutDraft.CardioItem.resistanceName(c.modality, indoor: c.indoor ?? (c.modality == "bike")) {
            parts.append("\(name.lowercased()) \(TrainingMath.number(r))")
        }
        if let climbs = c.climbs, !climbs.isEmpty {
            let tries = climbs.reduce(0) { $0 + $1.tries }, sent = climbs.reduce(0) { $0 + $1.sent }
            parts.append("\(tries) \(tries == 1 ? "try" : "tries"), \(sent) sent")
        }
        if let r = c.rpe { parts.append("effort \(TrainingMath.number(r))") }
        return parts.joined(separator: ", ")
    }
}

/// Deleted workouts, and versions from before an edit, for 30 days.
/// "Recently deleted ›" at the end of History and in You: where the assistant's
/// "undo it in Recently deleted" points.
struct RecentlyDeletedRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The link sits behind: in a List a NavigationLink adds a second chevron.
        ZStack {
            NavigationLink { RecentlyDeletedView() } label: { EmptyView() }.opacity(0)
            HStack(spacing: 12) {
                Image(systemName: "trash").foregroundStyle(Palette.secondary)
                Text("Recently deleted").foregroundStyle(Palette.text)
                Spacer()
                if !model.trash.isEmpty { Text("\(model.trash.count)").foregroundStyle(Palette.secondary) }
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct RecentlyDeletedView: View {
    @Environment(AppModel.self) private var model
    @State private var purging: TrashEntry?

    var body: some View {
        List {
            Group {
            let deleted = model.trash.filter { $0.reason != "edited" }
            let versions = model.trash.filter { $0.reason == "edited" }
            if !deleted.isEmpty {
                Section("Deleted workouts") { ForEach(deleted) { row($0, action: "Restore") } }
            }
            if !versions.isEmpty {
                Section {
                    ForEach(versions) { row($0, action: "Revert") }
                } header: { Text("Earlier versions") } footer: {
                    Text("Revert puts the earlier version back. The current one comes here, so you can switch back.")
                }
            }
            Section {} footer: { Text("Kept for 30 days, then gone for good.") }
            }
            .solidRows()
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Recently deleted")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if model.trash.isEmpty { ContentUnavailableView("Nothing deleted", systemImage: "trash") } }
        .confirmationDialog("Delete for good?", isPresented: .init(get: { purging != nil }, set: { if !$0 { purging = nil } }),
                            titleVisibility: .visible, presenting: purging) { t in
            Button("Delete for good", role: .destructive) { model.purge(t) }
        } message: { _ in Text("This can't be undone.") }
    }

    func row(_ t: TrashEntry, action: String) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                SessionDetail(session: t.payload.session, gymName: model.gyms.first { $0.id == t.payload.session.gymId }?.name, stored: t.payload)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(t)).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                    Text(subtitle(t)).font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            Button(action) { model.restoreWorkout(t.sessionId) }
                .buttonStyle(SecondaryButtonStyle(height: 44))
                .fixedSize()
                .accessibilityLabel("\(action) \(title(t))")
        }
        .frame(minHeight: 56)
        .swipeActions { Button("Delete for good", role: .destructive) { purging = t } }
    }

    func title(_ t: TrashEntry) -> String {
        let s = t.payload.session
        let day = model.calendar.date(s.localDate)?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()) ?? s.localDate
        return "\(s.displayName), \(day)"
    }

    func subtitle(_ t: TrashEntry) -> String {
        let when = t.deletedAt.formatted(.relative(presentation: .named))
        let left = max(0, WorkoutTrash.keepDays - (Calendar.current.dateComponents([.day], from: t.deletedAt, to: .now).day ?? 0))
        let what = t.reason == "edited"
            ? (t.deletedBy == "assistant" ? "Before your assistant edited it" : "Before an edit")
            : (t.deletedBy == "assistant" ? "Deleted by your assistant" : "Deleted by you")
        return "\(what) \(when), \(left) day\(left == 1 ? "" : "s") left"
    }
}

/// Injuries and things to avoid (the assistant plans around them), grouped by kind: a short
/// title, the detail under it, and Remove in each row's menu (or a swipe).
struct LimitsSection: View {
    @Environment(AppModel.self) private var model
    @State private var removing: ConstraintRecord?

    var body: some View {
        if model.constraints.isEmpty {
            Section {
                Text("None. Tell your assistant about an injury or anything to avoid.").foregroundStyle(Palette.secondary)
            }
            .solidRows()
        }
        ForEach(Self.groups, id: \.title) { g in
            let items = model.constraints.filter { g.kinds.contains($0.kind) }
            if !items.isEmpty {
                Section(g.title) {
                    ForEach(items) { c in row(c) }
                }
                .solidRows()
            }
        }
        Section {} footer: { Text("Tell your assistant about anything new.") }
            .confirmationDialog("Remove this limit?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { c in
                Button("Remove", role: .destructive) { model.removeConstraint(c) }
            } message: { c in Text("Your assistant stops planning around \u{201C}\(LimitsRow.title(c.description))\u{201D}.") }
    }

    static let groups: [(title: String, kinds: Set<String>)] = [
        ("Injuries", ["injury"]), ("Exercises to avoid", ["avoid_exercise"]), ("Movements to avoid", ["avoid_movement"]),
        ("Preferences", ["preference"]),
    ]

    func row(_ c: ConstraintRecord) -> some View {
        let title = LimitsRow.title(c.description)
        let rest = String(c.description.dropFirst(title.count)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                let detail = [rest.isEmpty ? nil : rest + ".", c.exerciseIds.isEmpty ? nil : "\(c.exerciseIds.count) \(c.exerciseIds.count == 1 ? "exercise" : "exercises")."]
                    .compactMap { $0 }.joined(separator: " ")
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Palette.secondary) }
                if let until = c.until { Text("Until \(model.calendar.date(until)?.formatted(.dateTime.month(.abbreviated).day()) ?? until)").font(.subheadline).foregroundStyle(Palette.secondary) }
            }
            Spacer(minLength: 4)
            Menu {
                Button("Remove", systemImage: "trash", role: .destructive) { removing = c }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.bold)).foregroundStyle(Palette.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(title)")
        }
        .padding(.vertical, 4)
        .swipeActions { Button("Remove", role: .destructive) { removing = c } }
        .accessibilityAction(named: "Remove") { removing = c }
    }
}

/// Profile and goals: what the assistant plans from, set here or by asking it.
struct ProfileSection: View {
    @Environment(AppModel.self) private var model
    static let goals = [("strength", "Get stronger"), ("hypertrophy", "Build muscle"), ("general_fitness", "General fitness"),
                        ("endurance", "Endurance"), ("fat_loss", "Lose fat")]

    var body: some View {
        Section {
            Picker("Goal", selection: Binding(get: { model.goals.primary }, set: { v in model.setGoals { $0.primary = v } })) {
                ForEach(Self.goals, id: \.0) { Text($0.1).tag($0.0) }
                if !Self.goals.contains(where: { $0.0 == model.goals.primary }) {
                    Text(model.goals.primary.replacingOccurrences(of: "_", with: " ").capitalizedFirst).tag(model.goals.primary)
                }
            }
            Picker("Experience", selection: Binding(get: { model.profile.experience }, set: { v in model.setProfile { $0.experience = v } })) {
                Text("Beginner").tag("beginner")
                Text("Intermediate").tag("intermediate")
                Text("Advanced").tag("advanced")
            }
            Stepper(value: Binding(get: { model.schedulePrefs.target_sessions_per_week }, set: { v in model.setSchedule { $0.target_sessions_per_week = v } }), in: 1...7) {
                LabeledContent("Days a week") { Text("\(model.schedulePrefs.target_sessions_per_week)").monospacedDigit().foregroundStyle(Palette.text) }
            }
            Stepper(value: Binding(get: { model.schedulePrefs.session_minutes }, set: { v in model.setSchedule { $0.session_minutes = v } }), in: 15...150, step: 15) {
                LabeledContent("Minutes a workout") { Text("\(model.schedulePrefs.session_minutes)").monospacedDigit().foregroundStyle(Palette.text) }
            }
        }
        .pickerStyle(.menu)
        .solidRows()
        Section("Focus") {
            NavigationLink { FocusMusclesView() } label: {
                LabeledContent("Muscles to bring up", value: FocusMusclesView.summary(model.goals.focus_muscles))
            }
        }
        .solidRows()
    }
}

/// Muscles to bring up: the assistant gives them more work. Grouped like Progress; up to 8.
struct FocusMusclesView: View {
    @Environment(AppModel.self) private var model
    static let limit = 8

    static func label(_ id: String) -> String {
        let raw = Catalog.shared.vocab.muscle_groups.first { $0.id == id }?.label ?? id.replacingOccurrences(of: "_", with: " ")
        return raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
    }

    /// "None", "Side delts and calves", "3 muscles"
    static func summary(_ ids: [String]) -> String {
        switch ids.count {
        case 0: "None"
        case 1: label(ids[0])
        case 2: label(ids[0]) + " and " + label(ids[1]).lowercased()
        default: "\(ids.count) muscles"
        }
    }

    var groups: [(name: String, muscles: [String])] {
        let known = Set(Catalog.shared.vocab.muscle_groups.map(\.id))
        var out = ProgressStats.groups.map { g in
            (g.name, Catalog.shared.vocab.muscle_groups.map(\.id).filter { g.muscles.contains($0) })
        }
        let grouped = Set(ProgressStats.groups.flatMap(\.muscles))
        let other = Catalog.shared.vocab.muscle_groups.map(\.id).filter { known.contains($0) && !grouped.contains($0) }
        if !other.isEmpty { out.append(("Other", other)) }
        return out
    }

    var body: some View {
        let chosen = model.goals.focus_muscles
        Form {
            ForEach(groups, id: \.name) { g in
                Section(g.name) {
                    ForEach(g.muscles, id: \.self) { m in
                        let on = chosen.contains(m)
                        Button {
                            model.setGoals { goals in
                                if on { goals.focus_muscles.removeAll { $0 == m } } else { goals.focus_muscles.append(m) }
                            }
                        } label: {
                            HStack {
                                Text(Self.label(m)).foregroundStyle(Palette.text)
                                Spacer()
                                if on { Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Palette.text) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!on && chosen.count >= Self.limit)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .solidRows()
            }
            if chosen.count >= Self.limit {
                Section {} footer: { Text("Up to \(Self.limit). Untick one to pick another.") }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Muscles to bring up")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension AppModel {
    func setGoals(_ change: (inout Goals) -> Void) {
        var g = goals
        change(&g)
        try? db.setSetting(.goals, g)
        reload()
        Task { await syncNow() }
    }

    func setSchedule(_ change: (inout SchedulePrefs) -> Void) {
        var s = schedulePrefs
        change(&s)
        try? db.setSetting(.schedule, s)
        reload()
        Task { await syncNow() }
    }
}

extension View {
    /// Rows on solid cards: content is solid, glass is only for controls.
    func solidRows() -> some View { listRowBackground(Palette.surface) }
}

/// The on/off switch in chalk and ink: iOS's white knob vanishes on a chalk track.
struct ChalkToggleStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        let flip = { withAnimation(.snappy(duration: 0.2)) { configuration.isOn.toggle() } }
        // A tap on the row, not a Button: a Button in a Form row adds height.
        return HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Palette.accent : Palette.well)
                Circle().fill(configuration.isOn ? Palette.onAccent : Palette.steel).padding(2.5)
            }
            .frame(width: 52, height: 28)
            .padding(.vertical, -3) // the row's own padding already makes the target 44 pt
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: flip)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isButton, .isToggle])
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAction { flip() }
    }
}

// MARK: Gyms

struct GymsView: View {
    @Environment(AppModel.self) private var model
    @State private var openFirst = false

    /// Pushed from You (and from "Manage gyms…" on Today's gym menu).
    var body: some View {
            List {
                ForEach(model.gyms) { g in
                    Section {
                        NavigationLink { GymEditor(gym: g) } label: { GymCard(gym: g) }
                            .listRowBackground(Palette.surface)
                            .swipeActions {
                                if g.id != model.gymSettings?.default_gym_id {
                                    Button("Archive", role: .destructive) { model.archive(g) }
                                    Button("Default") { model.makeDefault(g) }.tint(Palette.accent)
                                }
                            }
                            .contextMenu {
                                if g.id != model.gymSettings?.default_gym_id {
                                    Button { model.makeDefault(g) } label: { Label("Make default", systemImage: "star") }
                                    Button(role: .destructive) { model.archive(g) } label: { Label("Archive", systemImage: "archivebox") }
                                }
                            }
                    }
                }
            }
            .listSectionSpacing(12)
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationDestination(isPresented: $openFirst) { if let g = model.gyms.first { GymEditor(gym: g) } }
            .task { if DebugFlags.bool("OpenWeightsOpenGym") { openFirst = true } } // simulator screenshots
            .navigationTitle("Gyms")
            .toolbar {
                Menu {
                    Section("Start from") {
                        ForEach(Catalog.shared.presets) { p in
                            Button(p.name) {
                                model.save(gym: Gym(name: p.name, items: p.items, weights: p.default_weights?[model.units.load.rawValue], notes: p.notes))
                            }
                        }
                    }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add gym")
            }
    }
}

struct GymCard: View {
    @Environment(AppModel.self) private var model
    let gym: Gym
    @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 26

    var body: some View {
        let areas = GymArea.allCases.filter { !GymSummary(gym: gym, unit: model.units.load.rawValue).ticked($0).isEmpty }
        VStack(alignment: .leading, spacing: 10) {
            Text(gym.name).font(.stamped(nameSize)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
            let isDefault = gym.id == model.gymSettings?.default_gym_id
            if isDefault || gym.temporaryFrom != nil {
                HStack(spacing: 8) {
                    if isDefault { TapeTag("Default").fixedSize() }
                    if gym.temporaryFrom != nil { TapeTag("Trip", .outline).fixedSize() }
                }
            }
            Text(model.gymMeta(gym)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
            if !areas.isEmpty {
                // Three drawn, then a count: four tiles always fit beside the row's chevron.
                let shown = areas.count > 4 ? 3 : areas.count
                HStack(spacing: 8) {
                    ForEach(areas.prefix(shown)) { a in
                        GymAreaDrawing(area: a, gym: gym, size: .tile)
                            .frame(width: 112, height: 78).scaleEffect(0.5)
                            .frame(width: 60, height: 52)
                            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if areas.count > shown {
                        Text("+\(areas.count - shown)").font(.headline).foregroundStyle(Palette.secondary)
                            .frame(width: 60, height: 52)
                            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
    }

    /// "Dumbbells to 50 lb", "Kettlebells to 20 kg": the heaviest one, where it matters.
    func chip(_ id: String, _ label: String) -> String {
        let unit = model.units.load.rawValue
        let w = gym.weights
        let top: Double? = switch id {
        case "dumbbells", "adjustable_dumbbells": w?.dumbbells?.available.max()
        case "kettlebells": w?.kettlebells?.max()
        default: nil
        }
        return top.map { "\(label) to \(TrainingMath.number($0)) \(unit)" } ?? label
    }
}

extension Text {
    func chipText() -> some View {
        self.font(.footnote).foregroundStyle(Palette.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Palette.raised, in: Capsule())
    }
}

extension AppModel {
    static let weekdayKeys = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    /// "9 items · Mon, Thu" or "4 items · trip Dec 14–17"
    func gymMeta(_ g: Gym) -> String {
        var parts = [g.items.isEmpty ? "Bodyweight only" : "\(g.items.count) \(g.items.count == 1 ? "item" : "items")"]
        if let from = g.temporaryFrom, let until = g.temporaryUntil {
            parts.append("\(relativeDay(from)) to \(relativeDay(until))")
        }
        let days = Self.weekdayKeys.filter { gymSettings?.by_day[$0] == g.id }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        if !days.isEmpty { parts.append(days.joined(separator: ", ")) }
        return parts.joined(separator: ", ")
    }

    /// Train at `gym` on that weekday, or stop.
    func setDay(_ key: String, gym: Gym, on: Bool) {
        guard var s = gymSettings else { return }
        if on { s.by_day[key] = gym.id } else if s.by_day[key] == gym.id { s.by_day[key] = nil }
        try? db.setSetting(.gymSettings, s)
        reload()
    }
}

struct LabeledField<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 12) {
            Text(label).font(.subheadline).foregroundStyle(Palette.secondary).frame(width: 56, alignment: .leading)
            content.font(.body).foregroundStyle(Palette.text)
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
    }
}

struct DayChipStyle: ToggleStyle {
    let day: String
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .font(.subheadline.weight(.bold))
                .foregroundStyle(configuration.isOn ? Palette.onAccent : Palette.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(configuration.isOn ? Palette.accent : Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(day.capitalized))
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

// MARK: Settings

/// The You tab: who you are here (goal, what you've done, your rank plate), then settings
/// grouped on solid cards; each row opens its own screen.
struct YouView: View {
    @Environment(AppModel.self) private var model
    @State private var debugSupport = DebugFlags.bool("OpenWeightsSupport") // simulator screenshots
    @AppStorage(CueSettings.sounds) private var sounds = true
    @AppStorage(CueSettings.voice) private var voice = false
    @AppStorage(CueSettings.haptics) private var haptics = true

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.youPath) {
            Form {
                if DebugFlags.bool("OpenWeightsBackupFirst") { BackupSection() } // simulator screenshots
                Section {
                    YouHeader(goal: goalName, line: profileLine)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    RankCard()
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                }
                Section("Your training") {
                    row(.gyms, "Gyms", "house", model.gyms.count == 1 ? model.gyms[0].name : "\(model.gyms.count)")
                    row(.body, "Body", "figure", model.caloriesMissing.isEmpty ? "Calories on" : "Add for calories")
                    row(.limits, "Injuries and limits", "shield", model.constraints.isEmpty ? "None" : "\(model.constraints.count)")
                    if model.healthAvailable { row(.health, "Apple Health", "heart", healthLine) }
                }
                .solidRows()
                Section("During a workout") {
                    row(.guided, "Guided mode", "speaker.wave.2", cueLine)
                    RestAlertsRow()
                    UnitsRow()
                }
                .solidRows()
                Section("Assistant") {
                    row(.assistant, "Connection", "link", syncLine)
                    row(.sharing, "Sharing", "person.2", sharingLine)
                    row(.deleted, "Recently deleted", "trash", model.trash.isEmpty ? "" : "\(model.trash.count)")
                }
                .solidRows()
                Section("Your data") {
                    row(.backup, "iCloud backup", "icloud", backupLine)
                    row(.export, "Export", "square.and.arrow.up", "")
                }
                .solidRows()
                SupportRow().solidRows()
            }
            .tint(Palette.text)
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("You")
            .navigationDestination(for: YouRoute.self) { YouScreen(route: $0) }
            .refreshable { await model.syncNow() }
            .sheet(isPresented: $debugSupport) { SupportSheet() }
        }
    }

    func row(_ route: YouRoute, _ title: String, _ icon: String, _ value: String) -> some View {
        NavigationLink(value: route) {
            LabeledContent { Text(value) } label: { Label(title, systemImage: icon) }
        }
    }

    var goalName: String {
        ProfileSection.goals.first { $0.0 == model.goals.primary }.map { $0.0 == "general_fitness" ? "General fitness" : $0.1 }
            ?? model.goals.primary.replacingOccurrences(of: "_", with: " ").capitalizedFirst
    }

    var profileLine: String {
        [model.profile.experience.capitalizedFirst, "\(model.schedulePrefs.target_sessions_per_week) days a week",
         "\(model.schedulePrefs.session_minutes) min"].joined(separator: ", ")
    }

    var cueLine: String {
        let on = [sounds ? "Sound" : nil, voice ? "voice" : nil, haptics ? "haptics" : nil].compactMap { $0 }
        return on.isEmpty ? "Silent" : on.joined(separator: ", ").capitalizedFirst
    }

    var healthLine: String {
        let h = model.health
        guard h.settings.connected else { return "Off" }
        if h.readBackTo != nil { return "Reading" }
        return h.failed || h.nothingCameIn || (h.saveDenied && h.settings.saveWorkouts) ? "Check" : "On"
    }

    var syncLine: String {
        guard let last = model.account?.lastSyncAt else { return "Not connected" }
        return "Synced " + last.formatted(.relative(presentation: .named))
    }

    var sharingLine: String {
        (["Workouts", model.sharing.body ? "body" : nil, model.sharing.notes ? "notes" : nil] as [String?]).compactMap { $0 }.joined(separator: ", ")
    }

    var backupLine: String {
        switch model.backup.status {
        case .done(let d):
            let day = model.relativeDay(model.calendar.day(d))
            return (day == "Today" ? "Today, " : day == "Yesterday" ? "Yesterday, " : "") +
                (day == "Today" || day == "Yesterday" ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.month(.abbreviated).day()))
        case .failed, .signedOut: return "Check"
        case .never: return model.backup.enabled ? "Not yet" : "Off"
        default: return model.backup.enabled ? "" : "Off"
        }
    }
}

/// Units as a two-way switch, right in the row.
struct UnitsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let kg = model.units.load == .kg
        HStack(spacing: 12) {
            Label("Units", systemImage: "ruler").foregroundStyle(Palette.text)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                option("lb, mi", on: !kg) { model.setUnits(.imperial) }
                option("kg, km", on: kg) { model.setUnits(.metric) }
            }
            .padding(2)
            .background(Palette.well, in: Capsule())
        }
        .accessibilityElement(children: .contain)
    }

    func option(_ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(on ? .bold : .semibold))
                .foregroundStyle(on ? Palette.onAccent : Palette.text)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(on ? Palette.accent : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The top of You, on a solid card: the goal you train for and how, then what you've done.
struct YouHeader: View {
    @Environment(AppModel.self) private var model
    let goal: String
    let line: String
    @State private var total = 0
    @State private var streak = 0
    @State private var since: String?
    @ScaledMetric(relativeTo: .title) private var goalSize: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.youPath.append(.profile) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Goal").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                        Text(goal).font(.stamped(goalSize)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
                        Text(line).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.body.weight(.bold)).foregroundStyle(Palette.secondary)
                }
                .padding(18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Goal: \(goal). \(line)")
            .accessibilityHint("Edits your profile and goals")
            if total > 0 {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                StatsRow {
                    stat("\(total)", total == 1 ? "workout" : "workouts")
                    stat("\(streak)", streak == 1 ? "week in a row" : "weeks in a row")
                    if let since { stat(since, "first workout") }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .task(id: model.history.count) {
            total = (try? model.db.writer.read { try WorkoutSession.fetchCount($0) }) ?? 0
            streak = (try? ProgressStats(db: model.db).consistency(.year, today: model.today).streak) ?? 0
            let first = try? model.db.writer.read { try String.fetchOne($0, sql: "SELECT MIN(local_date) FROM session") }
            since = first.flatMap { $0 }.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).year())
        }
    }

    /// Every stat the same size, so a date doesn't outshout a count.
    func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Your rank plate: the highest strength rank reached, where you are now, and the next one.
/// Opens Strength and cardio.
struct RankCard: View {
    @Environment(AppModel.self) private var model
    @State private var score: Score?

    var body: some View {
        Group { card }
            .task(id: model.history.count) { score = await model.loadStanding().score }
    }

    @ViewBuilder var card: some View {
        if let score, score.points.count > 1 {
            let rank = score.rank
            Button {
                model.tab = .progress
                model.progressPath = NavigationPath()
                model.progressPath.append(ScoreRoute())
            } label: {
                HStack(spacing: 14) {
                    RankDisc(rank: rank).frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rank.name).font(.headline).foregroundStyle(Palette.text)
                        Text(line(score)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens strength and cardio")
        } else {
            Color.clear.frame(height: 1)
        }
    }

    /// "Strength 1,554. Red at 1,800."
    func line(_ s: Score) -> String {
        let now = "Strength \(Int(s.current.rounded()).formatted())."
        guard let next = s.rank.next else { return now }
        return now + " \(next.short) at \(Int(next.threshold).formatted())."
    }
}

/// The screens behind You's rows.
/// The assistant's latest change to a gym, with Undo (then Redo), while the gym is as it left it.
struct GymChangeCard: View {
    @Environment(AppModel.self) private var model
    let gymId: String
    let changed: () -> Void
    @State private var change: GymChangeRecord?

    var body: some View {
        // A stack, not a Group: an empty Group has nothing to run the task on.
        VStack(spacing: 0) {
            if let c = change {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "text.bubble").font(.body.weight(.semibold)).foregroundStyle(Palette.text).padding(.top, 2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.undoneAt == nil ? "Your assistant changed this \(when(c.appliedAt))" : "You undid your assistant\u{2019}s change")
                                .font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                            Text(c.summary(units: model.units)).font(.callout.weight(.medium)).foregroundStyle(Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button(c.undoneAt == nil ? "Undo this change" : "Redo") { model.setGymChange(undone: c.undoneAt == nil, c); load(); changed() }
                        .buttonStyle(SecondaryButtonStyle(height: 44))
                }
                .padding(16)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .contain)
            }
        }
        .task(id: model.gyms) { load() }
    }

    func load() { change = try? model.db.undoableGymChange(gymId: gymId) }

    /// "today, 6:40", "yesterday", "Dec 4"
    func when(_ d: Date) -> String {
        let day = model.relativeDay(model.calendar.day(d))
        return day == "Today" ? "today, \(d.formatted(date: .omitted, time: .shortened))" : day.prefix(1).lowercased() + day.dropFirst()
    }
}

/// "Rest alerts: On / Off". Off and never asked: asks. Off after a no: opens the app's
/// notification settings, the only place iOS lets it change.
struct RestAlertsRow: View {
    @Environment(\.scenePhase) private var phase
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        Button(action: tap) {
            LabeledContent {
                Text(on ? "On" : "Off").foregroundStyle(Palette.secondary)
            } label: {
                Label("Rest alerts", systemImage: "bell")
            }
        }
        .foregroundStyle(Palette.text)
        .accessibilityHint(on ? "Opens notification settings" : "Turns on alerts when rest is done")
        .task(id: phase) { status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
    }

    var on: Bool { [.authorized, .provisional, .ephemeral].contains(status) }

    func tap() {
        UserDefaults.standard.set(false, forKey: AppModel.alertsNotNowKey)
        if status == .notDetermined {
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            }
        } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

enum YouRoute: Hashable {
    case profile, body, gyms, limits, guided, assistant, deleted, backup, export, sharing, health
}

struct YouScreen: View {
    @Environment(AppModel.self) private var model
    let route: YouRoute
    @State private var copied = false
    @State private var confirmDelete = false

    var body: some View {
        switch route {
        case .gyms: GymsView()
        case .deleted: RecentlyDeletedView()
        case .body: BodyView()
        case .health: HealthView()
        default:
            Form { content }
                .tint(Palette.text)
                .toggleStyle(ChalkToggleStyle())
                .scrollContentBackground(.hidden)
                .screenBackground()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    var title: String {
        switch route {
        case .profile: "Profile and goals"
        case .body: "Body"
        case .limits: "Injuries and limits"
        case .guided: "Guided mode"
        case .assistant: "Connection"
        case .backup: "iCloud backup"
        case .export: "Export"
        case .sharing: "Sharing"
        case .gyms: "Gyms"
        case .deleted: "Recently deleted"
        case .health: "Apple Health"
        }
    }

    @ViewBuilder var content: some View {
        switch route {
        case .profile: ProfileSection()
        case .body: EmptyView()
        case .limits: LimitsSection()
        case .guided: GuidedSettingsSection()
        case .backup: BackupSection()
        case .export: YourDataSection()
        case .sharing:
            Section("Always shared") {
                ForEach(["Workouts", "Goals and schedule", "Gyms", "Injuries and limits"], id: \.self) { item in
                    LabeledContent(item) {
                        Image(systemName: "lock.fill").font(.footnote).foregroundStyle(Palette.secondary).accessibilityLabel("Always shared")
                    }
                }
            }
            .solidRows()
            Section("You choose") {
                Toggle(isOn: Binding(get: { model.sharing.body }, set: { model.setSharing(Sharing(body: $0, notes: model.sharing.notes)) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Body data")
                        Text("Weight, sleep, heart rate").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                }
                Toggle("Notes", isOn: Binding(get: { model.sharing.notes }, set: { model.setSharing(Sharing(body: model.sharing.body, notes: $0)) }))
            }
            .solidRows()
        case .assistant:
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        if model.account?.lastSyncAt == nil {
                            Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Palette.danger)
                        } else {
                            DoneMark(size: 26)
                        }
                        Text(syncTitle).font(.headline).foregroundStyle(Palette.text)
                        Spacer()
                        if model.syncing { ProgressView() }
                    }
                    HStack(spacing: 8) {
                        if let url = model.connectorURL {
                            Button {
                                UIPasteboard.general.string = url.absoluteString; copied = true
                            } label: { Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                                .buttonStyle(SecondaryButtonStyle(height: 48, emphasized: true))
                        }
                        Button { Task { await model.syncNow() } } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
                            .buttonStyle(SecondaryButtonStyle(height: 48, emphasized: true))
                            .disabled(model.syncing)
                    }
                }
                .padding(.vertical, 8)
            }
            .solidRows()
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Copy link.")
                    Text("2. In Claude: Settings, Connectors, Add custom connector.")
                    Text("3. Paste it. It\u{2019}s private to you; don\u{2019}t share it.")
                }
                .padding(.vertical, 6)
            } header: { Text("Set up in Claude") } footer: {
                Text("The server holds an encrypted summary for your assistant and deletes it after 90 days without a sync.")
            }
            .solidRows()
            Section {
                Button("Delete my data from the server", role: .destructive) { confirmDelete = true }
                    .foregroundStyle(Palette.danger)
            } footer: {
                Text("Your assistant loses access until this phone syncs again. Nothing on this phone or in iCloud is touched.")
            }
            .solidRows()
            .confirmationDialog("Delete everything the server holds for you?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete server data", role: .destructive) { Task { await model.deleteServerData() } }
            }
        case .gyms, .deleted, .health: EmptyView()
        }
    }

    var syncTitle: String {
        guard let last = model.account?.lastSyncAt else { return "Not synced yet" }
        return "Synced \(last.formatted(.relative(presentation: .named)))"
    }
}


// MARK: Guided workout settings

struct GuidedSettingsSection: View {
    @AppStorage(CueSettings.sounds) private var sounds = true
    @AppStorage(CueSettings.voice) private var voice = false
    @AppStorage(CueSettings.haptics) private var haptics = true
    @AppStorage(CueSettings.speaker) private var speaker = true
    @AppStorage(CueSettings.flash) private var flash = false
    @AppStorage(CueSettings.voiceId) private var voiceId = ""

    var body: some View {
        Section {
            Toggle("Sounds", isOn: $sounds)
            Toggle("Voice", isOn: $voice)
            if voice {
                NavigationLink { VoicePicker() } label: {
                    LabeledContent("Which voice", value: CuePlayer.voice()?.name ?? "Default")
                }
                Button("Preview voice") { CuePlayer.shared.preview() }
            }
            Toggle("Haptics", isOn: $haptics)
            Toggle(isOn: $speaker) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sounds on the speaker")
                    Text("Headphones always play them").font(.subheadline).foregroundStyle(Palette.secondary)
                }
            }
            Toggle("Flash the screen with cues", isOn: $flash)
        } footer: {
            if voice && !CuePlayer.hasNaturalVoice {
                Text("For a more natural voice, download an Enhanced or Premium one in Settings, Accessibility, Read & Speak, Voices.")
            } else {
                Text("Music keeps playing and dips under each cue.")
            }
        }
        .solidRows()
    }
}

struct VoicePicker: View {
    @AppStorage(CueSettings.voiceId) private var voiceId = ""

    var body: some View {
        let voices = CuePlayer.voices()
        let chosen = CuePlayer.voice()?.identifier
        List {
            Section {
                ForEach(voices, id: \.identifier) { v in
                    Button {
                        voiceId = v.identifier
                        CuePlayer.shared.preview()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(v.name).foregroundStyle(Palette.text)
                                Text([quality(v), v.language].joined(separator: ", ")).font(.footnote).foregroundStyle(Palette.secondary)
                            }
                            Spacer()
                            if v.identifier == chosen { Image(systemName: "checkmark").foregroundStyle(Palette.accentText) }
                        }
                        .frame(minHeight: 44)
                    }
                }
            } footer: {
                Text("Tap a voice to hear it. More voices: Settings › Accessibility › Read & Speak › Voices.")
            }
        }
        .navigationTitle("Voice")
    }

    func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality { case .premium: "Premium"; case .enhanced: "Enhanced"; default: "Default" }
    }
}


// MARK: Export and import

struct YourDataSection: View {
    @Environment(AppModel.self) private var model
    @State private var shared: SharedFile?

    struct SharedFile: Identifiable { let url: URL; var id: URL { url } }

    var body: some View {
        Section {
            Button { export(json: true) } label: { exportRow("Everything", "One JSON file: workouts, gyms, plans, settings, notes, body") }
            Button { export(json: false) } label: { exportRow("Workouts for a spreadsheet", "CSV, one row per set") }
        } footer: {
            Text("Coming from Fitbod, Strong or Hevy? Give your assistant the export file and ask it to import it. An OpenWeights export imports the same way on a new phone.")
        }
        .solidRows()
        .sheet(item: $shared) { ShareSheet(items: [$0.url]).ignoresSafeArea() }
    }

    func exportRow(_ title: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Palette.text)
                Text(sub).font(.subheadline).foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "square.and.arrow.up").font(.body.weight(.semibold)).foregroundStyle(Palette.text)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    func export(json: Bool) {
        let day = model.today
        let url = FileManager.default.temporaryDirectory.appending(path: "OpenWeights-\(json ? "export" : "workouts")-\(day).\(json ? "json" : "csv")")
        do {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            let data = json ? try DataExport.json(model.db, appVersion: version)
                            : Data(try DataExport.csv(model.db, units: model.units).utf8)
            try data.write(to: url, options: .atomic)
            shared = SharedFile(url: url)
        } catch {
            model.message = "Couldn't export: \(error.localizedDescription)"
        }
    }
}

/// The system share sheet (Save to Files, AirDrop, Mail…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
