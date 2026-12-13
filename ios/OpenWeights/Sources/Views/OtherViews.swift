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

/// Injuries and things to avoid (the assistant plans around them), and the profile it uses.
struct LimitsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if model.constraints.isEmpty {
                Text("None. Tell your assistant about an injury or anything to avoid.").foregroundStyle(Palette.secondary)
            }
            ForEach(model.constraints) { c in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(severityColor(c.severity)).frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.description).foregroundStyle(Palette.text)
                        Text(detail(c)).font(.footnote).foregroundStyle(Palette.secondary)
                    }
                }
                .frame(minHeight: 44)
                .swipeActions { Button("Remove", role: .destructive) { model.removeConstraint(c) } }
                .accessibilityAction(named: "Remove") { model.removeConstraint(c) }
            }
        } header: { Text("Injuries and limits") } footer: {
            Text("Your assistant adds these when you tell it about an injury or something to avoid, and plans around them. Swipe to remove one, or ask your assistant.")
        }
    }

    func severityColor(_ s: String?) -> Color {
        switch s { case "severe": Palette.warning; case "moderate": Palette.secondary; default: Palette.accentText }
    }

    func detail(_ c: ConstraintRecord) -> String {
        var parts = [["injury": "Injury", "avoid_exercise": "Avoid exercise", "avoid_movement": "Avoid movement", "preference": "Preference"][c.kind] ?? c.kind]
        if let s = c.severity { parts.append(s) }
        let day = { (d: String) in model.calendar.date(d)?.formatted(.dateTime.month(.abbreviated).day()) ?? d }
        if let since = c.since { parts.append("since \(day(since))") }
        if let until = c.until { parts.append("until \(day(until))") }
        if !c.muscles.isEmpty { parts.append(c.muscles.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")) }
        return parts.joined(separator: ", ")
    }
}

struct ProfileSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            LabeledContent("Experience", value: model.profile.experience.capitalized)
            LabeledContent("Goal", value: goalText)
            LabeledContent("Schedule", value: "\(model.schedulePrefs.target_sessions_per_week) a week, \(model.schedulePrefs.session_minutes) min")
        } header: { Text("Profile and goals") } footer: { Text("Ask your assistant to change any of these.") }
    }

    var goalText: String {
        let g = model.goals.primary.replacingOccurrences(of: "_", with: " ").capitalized
        let focus = model.goals.focus_muscles.map { $0.replacingOccurrences(of: "_", with: " ") }
        return focus.isEmpty ? g : "\(g), focus \(focus.joined(separator: ", "))"
    }
}

// MARK: Gyms

struct GymsView: View {
    @Environment(AppModel.self) private var model
    @State private var openFirst = false

    /// Pushed from You (and from "Manage gyms…" on Today's gym menu).
    var body: some View {
            List {
                Section {
                    Text("Each workout only uses what that gym has. Your assistant can add gyms for trips.")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
                }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(gym.name).font(.title3.bold()).foregroundStyle(Palette.text)
                if gym.id == model.gymSettings?.default_gym_id { Badge(text: "Default", prominent: true) }
                if gym.updatedBy == "assistant" { Badge(text: "From assistant") }
            }
            Text(model.gymMeta(gym)).font(.subheadline).foregroundStyle(Palette.secondary)
            if !gym.items.isEmpty {
                let labels = gym.items.compactMap { id in Catalog.shared.vocab.equipment.first { $0.id == id }.map { chip(id, $0.shortLabel) } }
                FlowLayout(spacing: 6) {
                    ForEach(labels.prefix(4), id: \.self) { Text($0).chipText() }
                    if labels.count > 4 { Text("+\(labels.count - 4)").chipText() }
                }
            }
        }
        .padding(.vertical, 6)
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
            parts.append("trip \(relativeDay(from)) – \(relativeDay(until))")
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

struct GymEditor: View {
    @Environment(AppModel.self) private var model
    @State var gym: Gym

    static let groups: [(String, [String])] = [
        ("Free weights", ["barbell", "dumbbells", "adjustable_dumbbells", "kettlebells", "weight_plates", "ez_bar", "trap_bar", "landmine"]),
        ("Racks and benches", ["squat_rack", "bench", "incline_bench", "pull_up_bar", "dip_station", "smith_machine"]),
        ("Machines", ["cable_machine", "lat_pulldown", "leg_press", "machines"]),
        ("Bodyweight and accessories", ["rings", "suspension_trainer", "resistance_bands", "medicine_ball", "stability_ball",
                                        "foam_roller", "ab_wheel", "plyo_box", "jump_rope"]),
        ("Conditioning", ["sled", "battle_ropes", "strongman_implements", "specialty"]),
        ("Cardio", ["rower", "bike", "air_bike", "treadmill", "elliptical", "stair_climber", "ski_erg", "pool",
                    "outdoor_running", "outdoor_cycling"]),
    ]
    /// Each wall is a row with its grades behind it, not a chip.
    static let walls: [(id: String, kind: Climb.Kind, name: String)] = [
        ("bouldering_wall", .boulder, "Bouldering wall"), ("rope_wall", .rope, "Rope wall"),
    ]

    var body: some View {
        let vocab = Catalog.shared.vocab.equipment
        let grouped = Set(Self.groups.flatMap(\.1) + Self.walls.map(\.id))
        let rest = vocab.filter { $0.legacy != true }.map(\.id).filter { !grouped.contains($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                GymChangeCard(gymId: gym.id) {
                    // The change was undone or redone underneath this screen: show what's saved now.
                    if let saved = model.gyms.first(where: { $0.id == gym.id }) { gym = saved }
                }
                VStack(spacing: 0) {
                    LabeledField(label: "Name") { TextField("Name", text: $gym.name) }
                    Divider().overlay(Palette.hairline).padding(.leading, 16)
                    LabeledField(label: "Notes") {
                        TextField("e.g. racks busy 5–6pm", text: Binding(get: { gym.notes ?? "" }, set: { gym.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
                    }
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow("Train here on").padding(.horizontal, 4)
                    HStack(spacing: 6) {
                        ForEach(AppModel.weekdayKeys, id: \.self) { key in
                            Toggle(String(key.prefix(1)).uppercased(), isOn: Binding(
                                get: { model.gymSettings?.by_day[key] == gym.id },
                                set: { model.setDay(key, gym: gym, on: $0) }))
                                .toggleStyle(DayChipStyle(day: key))
                        }
                    }
                    Text("Workouts on these days use this gym unless a plan says otherwise.")
                        .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text("Equipment").font(.title3.bold()).foregroundStyle(Palette.text)
                    Spacer()
                    Text("\(gym.items.count) selected").font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
                }
                .padding(.horizontal, 4)

                ForEach(Self.groups + (rest.isEmpty ? [] : [("Other", rest)]), id: \.0) { name, ids in
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(name).padding(.horizontal, 4)
                        FlowLayout(spacing: 8) {
                            ForEach(ids, id: \.self) { id in
                                if let item = vocab.first(where: { $0.id == id }) {
                                    Toggle(item.shortLabel, isOn: Binding(
                                        get: { gym.items.contains(id) },
                                        set: { on in if on { gym.items.append(id) } else { gym.items.removeAll { $0 == id } } }))
                                        .toggleStyle(ChipToggleStyle())
                                }
                            }
                        }
                    }
                }
                climbing
                BarWeights(gym: $gym)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle(gym.name)
        .navigationBarTitleDisplayMode(.inline)
        // Only an edit makes it the user's: looking at it doesn't.
        .onDisappear { if model.gyms.first(where: { $0.id == gym.id }) != gym { model.save(gym: gym) } }
    }
}

extension GymEditor {
    /// Bouldering wall and Rope wall: ticked here, and when ticked, how it's graded (›).
    var climbing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Climbing").padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(Self.walls.enumerated()), id: \.offset) { n, wall in
                    if n > 0 { Divider().overlay(Palette.hairline).padding(.leading, 16) }
                    let on = gym.items.contains(wall.id)
                    HStack(spacing: 12) {
                        Button {
                            if on { gym.items.removeAll { $0 == wall.id } } else { gym.items.append(wall.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                                    .foregroundStyle(on ? Palette.text : Palette.tertiary)
                                Text(wall.name).foregroundStyle(Palette.text)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 50).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        if on {
                            NavigationLink { WallGradesView(gym: $gym, kind: wall.kind) } label: {
                                HStack(spacing: 6) {
                                    Text(ClimbingGrades.scaleName(gym.grades.scale(wall.kind))).foregroundStyle(Palette.secondary)
                                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                                }
                                .frame(minHeight: 50).contentShape(Rectangle())
                            }
                            .accessibilityLabel("\(wall.name) grades: \(ClimbingGrades.scaleName(gym.grades.scale(wall.kind)))")
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

/// What each bar at this gym weighs. Loads and "Each side" count the bar, so a light
/// Smith bar or a heavy trap bar changes what goes on.
struct BarWeights: View {
    @Environment(AppModel.self) private var model
    @Binding var gym: Gym

    var body: some View {
        let lb = model.units.load == .lb
        let rows: [(String, String, WritableKeyPath<AvailableWeights, Double?>, Double)] = [
            ("barbell", "Barbell", \.barbell, lb ? 45 : 20),
            ("ez_bar", "EZ bar", \.ez_bar, lb ? 25 : 10),
            ("trap_bar", "Trap bar", \.trap_bar, lb ? 55 : 25),
            ("smith_machine", "Smith bar", \.smith_bar, gym.weights?.barbell ?? (lb ? 45 : 20)),
        ].filter { gym.items.contains($0.0) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Bars").font(.title3.bold()).foregroundStyle(Palette.text).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { n, row in
                        if n > 0 { Divider().overlay(Palette.hairline).padding(.leading, 16) }
                        HStack {
                            Text(row.1).foregroundStyle(Palette.text)
                            Spacer()
                            NumberWell(unit: model.units.load.rawValue, value: Binding(
                                get: { gym.weights?[keyPath: row.2] ?? row.3 },
                                set: { v in
                                    var w = gym.weights ?? AvailableWeights()
                                    w[keyPath: row.2] = v.flatMap { $0 > 0 && $0 != row.3 ? $0 : nil } ?? (row.0 == "barbell" ? v : nil)
                                    gym.weights = w
                                }), height: 44)
                                .frame(width: 130)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 56)
                    }
                }
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                Text(model.units.load == .kg ? "Smith bars vary: many weigh 7–11 kg, some are counterbalanced. Use what yours counts as."
                     : "Smith bars vary: many weigh 15–25 lb, some are counterbalanced. Use what yours counts as.")
                    .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
            }
        }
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

/// The You tab: profile, gyms, limits, then settings and your data.
/// The You tab: a short list (profile, training, workout, assistant and data, account);
/// each row opens its own screen.
struct YouView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false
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
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
                }
                Section("Training") {
                    row(.body, "Body", "figure", model.caloriesMissing.isEmpty ? "Calories on" : "Add for calories")
                    row(.gyms, "Gyms", "house", model.gyms.count == 1 ? model.gyms[0].name : "\(model.gyms.count)")
                    row(.limits, "Injuries and limits", "shield", model.constraints.isEmpty ? "None" : "\(model.constraints.count)")
                    if model.healthAvailable { row(.health, "Apple Health", "heart", healthLine) }
                }
                Section("Workout") {
                    row(.guided, "Guided mode", "speaker.wave.2", cueLine)
                    RestAlertsRow()
                    Picker(selection: Binding(get: { model.units.load == .kg }, set: { model.setUnits($0 ? .metric : .imperial) })) {
                        Text("kg and km").tag(true)
                        Text("lb and mi").tag(false)
                    } label: { Label("Units", systemImage: "ruler") }
                    .pickerStyle(.menu)
                }
                Section("Assistant and data") {
                    row(.assistant, "Assistant connection", "link", model.account?.lastSyncAt == nil ? "Not synced" : "Synced")
                    row(.deleted, "Recently deleted", "trash", model.trash.isEmpty ? "" : "\(model.trash.count)")
                    row(.backup, "iCloud backup", "icloud", "")
                    row(.export, "Export", "square.and.arrow.up", "")
                }
                SupportRow()
                Section {
                    row(.sharing, "Shared with your assistant", "person.2", sharingLine)
                    Button("Delete my data from the server", role: .destructive) { confirmDelete = true }
                } header: { Text("Account") }
            }
            .tint(Palette.text)
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("You")
            .navigationDestination(for: YouRoute.self) { YouScreen(route: $0) }
            .refreshable { await model.syncNow() }
            .sheet(isPresented: $debugSupport) { SupportSheet() }
            .confirmationDialog("Delete everything the server holds for you?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete server data", role: .destructive) { Task { await model.deleteServerData() } }
            } message: {
                Text("Your assistant loses access until this phone syncs again. Nothing on this phone or in iCloud is touched.")
            }
        }
    }

    func row(_ route: YouRoute, _ title: String, _ icon: String, _ value: String) -> some View {
        NavigationLink(value: route) {
            LabeledContent { Text(value) } label: { Label(title, systemImage: icon) }
        }
    }

    var goalName: String { model.goals.primary.replacingOccurrences(of: "_", with: " ").capitalizedFirst }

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
        if h.readBackTo != nil { return "Reading…" }
        return h.failed || h.nothingCameIn || (h.saveDenied && h.settings.saveWorkouts) ? "Check" : "On"
    }

    var sharingLine: String {
        let on = [model.sharing.body ? "Body" : nil, model.sharing.notes ? "notes" : nil].compactMap { $0 }
        return on.isEmpty ? "Workouts only" : on.joined(separator: ", ").capitalizedFirst
    }
}

/// The top of You: the goal you train for, how, and what you've done so far.
struct YouHeader: View {
    @Environment(AppModel.self) private var model
    let goal: String
    let line: String
    @State private var total = 0
    @State private var streak = 0
    @State private var since: String?
    @ScaledMetric(relativeTo: .title) private var goalSize: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { model.youPath.append(.profile) } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        TapeTag("Goal", .ink)
                        Text(goal).font(.stamped(goalSize)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
                        Text(line).font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 3) {
                        Text("Edit").font(.subheadline.weight(.bold))
                        Image(systemName: "chevron.right").font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(Palette.text).padding(.top, 28)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Goal: \(goal). \(line)")
            .accessibilityHint("Edits your profile and goals")
            if total > 0 {
                StatsRow {
                    HistoryStat(value: "\(total)", label: total == 1 ? "workout" : "workouts")
                    HistoryStat(value: "\(streak)", label: streak == 1 ? "week in a row" : "weeks in a row")
                    if let since { HistoryStat(value: since, label: "first workout") }
                }
            }
        }
        .padding(.top, 4)
        .task(id: model.history.count) {
            total = (try? model.db.writer.read { try WorkoutSession.fetchCount($0) }) ?? 0
            streak = (try? ProgressStats(db: model.db).consistency(.year, today: model.today).streak) ?? 0
            let first = try? model.db.writer.read { try String.fetchOne($0, sql: "SELECT MIN(local_date) FROM session") }
            since = first.flatMap { $0 }.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).year())
        }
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

    var body: some View {
        switch route {
        case .gyms: GymsView()
        case .deleted: RecentlyDeletedView()
        case .body: BodyView()
        case .health: HealthView()
        default:
            Form { content }
                .tint(Palette.text)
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
        case .assistant: "Assistant connection"
        case .backup: "iCloud backup"
        case .export: "Export"
        case .sharing: "Shared with your assistant"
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
            Section {
                Toggle("Body data (weight, sleep, heart rate)", isOn: Binding(get: { model.sharing.body }, set: { model.setSharing(Sharing(body: $0, notes: model.sharing.notes)) }))
                Toggle("Notes", isOn: Binding(get: { model.sharing.notes }, set: { model.setSharing(Sharing(body: model.sharing.body, notes: $0)) }))
            } footer: {
                Text("Workouts, goals, gyms and injuries are always shared: your assistant needs them to plan.")
            }
        case .assistant:
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Circle().fill(model.account?.lastSyncAt == nil ? Palette.warning : Palette.accentText).frame(width: 10, height: 10)
                        Text(syncTitle).font(.headline).foregroundStyle(Palette.text)
                        Spacer()
                        if model.syncing { ProgressView() }
                    }
                    HStack(spacing: 8) {
                        if let url = model.connectorURL {
                            Button {
                                UIPasteboard.general.string = url.absoluteString; copied = true
                            } label: { Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                                .buttonStyle(SecondaryButtonStyle(height: 44, fill: true))
                        }
                        Button { Task { await model.syncNow() } } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
                            .buttonStyle(SecondaryButtonStyle(height: 44, fill: true))
                            .disabled(model.syncing)
                    }
                    Text("Server: \(model.account?.server.host() ?? model.serverURL.host() ?? "")")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                .padding(.vertical, 6)
            } footer: {
                Text("Paste the connector link into Claude: Settings → Connectors → Add custom connector. It's private to you. The server holds an encrypted summary for your assistant and deletes it after 90 days without a sync.")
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
            Toggle(isOn: $sounds) { labeled("Sounds", "Go, rest, countdown pips") }
            Toggle(isOn: $voice) { labeled("Voice", "Reads the next set aloud") }
            if voice {
                NavigationLink { VoicePicker() } label: {
                    LabeledContent("Voice", value: CuePlayer.voice()?.name ?? "Default")
                }
                Button("Preview voice") { CuePlayer.shared.preview() }
            }
            Toggle(isOn: $haptics) { labeled("Haptics", "A tap with every cue") }
            Toggle(isOn: $speaker) { labeled("Sounds on speaker", "Headphones always play them") }
            Toggle(isOn: $flash) { labeled("Flash screen with cues", "For when you can't hear or feel them") }
        } header: { Text("Guided workout") } footer: {
            if voice && !CuePlayer.hasNaturalVoice {
                Text("For a more natural voice, download an Enhanced or Premium one in Settings › Accessibility › Read & Speak › Voices.")
            } else {
                Text("Music keeps playing and dips under each cue.")
            }
        }
    }

    func labeled(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(sub).font(.footnote).foregroundStyle(Palette.secondary)
        }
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
            Button { export(json: true) } label: {
                Label("Export everything", systemImage: "square.and.arrow.up")
            }
            Button { export(json: false) } label: {
                Label("Export workouts as CSV", systemImage: "tablecells")
            }
        } header: { Text("Your data") } footer: {
            Text("Everything is one JSON file: workouts, gyms, plans, programs, settings, notes and body data (your connector link is left out). The CSV has one row per set, for spreadsheets.\n\nComing from Fitbod, Strong or Hevy? Give your assistant the export file and ask it to import it into OpenWeights. An OpenWeights export imports the same way on a new phone.")
        }
        .sheet(item: $shared) { ShareSheet(items: [$0.url]).ignoresSafeArea() }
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
