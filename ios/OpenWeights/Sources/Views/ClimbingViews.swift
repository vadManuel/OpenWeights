import OpenWeightsKit
import SwiftUI

/// The routes of a climbing block: each a grade with its tries and sends. Optional: a climb
/// with no routes is logged by its minutes alone. Boulders and rope routes mix; the grade
/// menu offers the walls this workout's gym has, graded the way that gym grades them.
struct ClimbRoutesEditor: View {
    @Environment(AppModel.self) private var model
    let index: Int
    var height: CGFloat = 48

    var body: some View {
        let w = model.activeWorkout
        let climbs = w?.cardio[safe: index]?.climbs ?? []
        let gym = model.gyms.first { $0.id == w?.gymId }
        let grades = gym?.grades ?? .standard
        let kinds = gym?.climbKinds ?? Climb.Kind.allCases
        VStack(alignment: .leading, spacing: 8) {
            if !climbs.isEmpty {
                HStack(spacing: 8) {
                    Text("Route").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Tries").frame(width: 80, alignment: .trailing)
                    Text("Sent").frame(width: 80, alignment: .trailing)
                    Color.clear.frame(width: 36, height: 1)
                }
                .font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
                .accessibilityHidden(true)
            }
            ForEach(Array(climbs.enumerated()), id: \.offset) { k, c in
                HStack(spacing: 8) {
                    gradeMenu(c, k: k, grades: grades, kinds: kinds)
                    NumberWell(unit: "", value: count(k, \.tries), height: height, decimals: false)
                        .frame(width: 80).accessibilityLabel("\(c.grade), tries")
                    NumberWell(unit: "", value: count(k, \.sent), height: height, decimals: false)
                        .frame(width: 80).accessibilityLabel("\(c.grade), sent")
                    Button { change { $0.remove(at: k) } } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(c.grade)")
                }
            }
            Button { change { $0.append(next(climbs, grades: grades, kinds: kinds)) } } label: {
                Label("Route", systemImage: "plus").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .overlay { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add a route")
        }
    }

    func gradeMenu(_ c: Climb, k: Int, grades: ClimbingGrades, kinds: [Climb.Kind]) -> some View {
        Menu {
            ForEach(kinds, id: \.self) { kind in
                Section(kind == .boulder ? "Bouldering" : "Ropes") {
                    let list = grades.grades(kind)
                    if list.isEmpty { Text("Add this wall's colors in Gyms") }
                    ForEach(list, id: \.self) { g in
                        Button { change { $0[k] = keep(grades.climb(kind, grade: g), from: $0[k]) } } label: {
                            if c.kind == kind && c.grade == g { Label(g, systemImage: "checkmark") } else { Text(g) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                ClimbGradeLabel(climb: c)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: height)
            .background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke) }
        }
        .accessibilityLabel("Grade \(c.grade)")
    }

    /// A changed grade keeps its tries and sends.
    func keep(_ new: Climb, from old: Climb) -> Climb {
        var c = new
        c.tries = old.tries; c.sent = old.sent
        return c
    }

    /// A new row at the grade climbed last, else near the easy end of the first wall's scale.
    func next(_ climbs: [Climb], grades: ClimbingGrades, kinds: [Climb.Kind]) -> Climb {
        if let last = climbs.last {
            var c = last
            c.tries = 1; c.sent = 0
            return c
        }
        let kind = kinds.first ?? .boulder
        let list = grades.grades(kind)
        let g = list.isEmpty ? "?" : list[min(list.count - 1, list.count / 4)]
        return grades.climb(kind, grade: g)
    }

    func count(_ k: Int, _ key: WritableKeyPath<Climb, Int>) -> Binding<Double?> {
        Binding(
            get: { (model.activeWorkout?.cardio[safe: index]?.climbs?[safe: k]).map { Double($0[keyPath: key]) } },
            set: { v in
                change { list in
                    guard list.indices.contains(k) else { return }
                    list[k][keyPath: key] = max(0, Int((v ?? 0).rounded()))
                    // Sends never pass tries: more sends raise the tries; fewer tries lower the sends.
                    if key == \Climb.sent { list[k].tries = max(list[k].tries, list[k].sent) }
                    if key == \Climb.tries { list[k].sent = min(list[k].sent, list[k].tries) }
                }
            })
    }

    func change(_ f: (inout [Climb]) -> Void) {
        guard var c = model.activeWorkout?.cardio[safe: index] else { return }
        var list = c.climbs ?? []
        f(&list)
        c.climbs = list.isEmpty ? nil : list
        model.activeWorkout?.cardio[index] = c
    }
}

/// A grade as text, with its tape color when it's a color.
struct ClimbGradeLabel: View {
    let climb: Climb
    var body: some View {
        HStack(spacing: 8) {
            if climb.scale == "colors" {
                RoundedRectangle(cornerRadius: 4).fill(ClimbColors.swatch(climb.grade))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.stroke) }
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            Text(climb.grade).font(.headline).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

enum ClimbColors {
    static func swatch(_ name: String) -> Color {
        switch name.lowercased() {
        case "white": Color(hex: 0xECEEEA)
        case "yellow": Color(hex: 0xE8C33A)
        case "orange": Color(hex: 0xD9822B)
        case "pink": Color(hex: 0xD16BA5)
        case "red": Color(hex: 0xC2463A)
        case "purple": Color(hex: 0x7A4FC0)
        case "blue": Color(hex: 0x2B4FB0)
        case "teal": Color(hex: 0x2E9C9C)
        case "green": Color(hex: 0x3E9E64)
        case "brown": Color(hex: 0x8A5A35)
        case "gray": Color(hex: 0x8E949A)
        case "black": Color(hex: 0x111214)
        default: Palette.chartMark
        }
    }
}

/// A wall's grades, opened from its row in a gym's equipment: the scale it uses and, for a
/// color circuit, the colors easiest first.
struct WallGradesView: View {
    @Binding var gym: Gym
    let kind: Climb.Kind

    var body: some View {
        let grades = gym.grades
        let scales = kind == .boulder ? ClimbingGrades.boulderScales : ClimbingGrades.ropeScales
        List {
            Section("Grades") {
                ForEach(scales, id: \.self) { s in
                    Button { update { if kind == .boulder { $0.boulder = s } else { $0.rope = s } } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ClimbingGrades.scaleName(s)).foregroundStyle(Palette.text)
                                if s != "colors" {
                                    let l = ClimbingGrades.list(s)
                                    Text("\(l[min(l.count - 1, 5)]) … \(l.last ?? "")").font(.footnote).foregroundStyle(Palette.secondary)
                                }
                            }
                            Spacer()
                            if grades.scale(kind) == s { Image(systemName: "checkmark").font(.headline).foregroundStyle(Palette.text) }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(grades.scale(kind) == s ? .isSelected : [])
                }
            }
            if grades.scale(kind) == "colors" {
                Section("Colors, easiest first") {
                    ForEach(grades.colors(kind), id: \.self) { name in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 6).fill(ClimbColors.swatch(name))
                                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.stroke) }
                                .frame(width: 22, height: 22)
                            Text(name).foregroundStyle(Palette.text)
                        }
                    }
                    .onMove { from, to in update { g in
                        if kind == .boulder { g.boulderColors.move(fromOffsets: from, toOffset: to) } else { g.ropeColors.move(fromOffsets: from, toOffset: to) }
                    } }
                    .onDelete { at in update { g in
                        if kind == .boulder { g.boulderColors.remove(atOffsets: at) } else { g.ropeColors.remove(atOffsets: at) }
                    } }
                    let left = ClimbingGrades.palette.filter { !grades.colors(kind).contains($0) }
                    if !left.isEmpty {
                        Menu {
                            ForEach(left, id: \.self) { name in
                                Button(name) { update { g in if kind == .boulder { g.boulderColors.append(name) } else { g.ropeColors.append(name) } } }
                            }
                        } label: { Label("Color", systemImage: "plus").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text) }
                        .accessibilityLabel("Add a color")
                    }
                }
            }
        }
        .environment(\.editMode, .constant(grades.scale(kind) == "colors" ? .active : .inactive))
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(kind == .boulder ? "Bouldering wall" : "Rope wall")
        .navigationBarTitleDisplayMode(.inline)
    }

    func update(_ f: (inout ClimbingGrades) -> Void) {
        var g = gym.grades
        f(&g)
        gym.climbing = g == .standard ? nil : g
    }
}

/// A climb's routes in a past workout: bouldering, then ropes, each hardest first.
struct ClimbRoutesList: View {
    let climbs: [Climb]

    var body: some View {
        let sorted = climbs.hardestFirst
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Climb.Kind.allCases, id: \.self) { kind in
                let rows = sorted.filter { $0.kind == kind }
                if !rows.isEmpty {
                    Text(kind == .boulder ? "Bouldering" : "Ropes").font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                        .padding(.top, 8).padding(.bottom, 2)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, c in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            ClimbGradeLabel(climb: c).frame(minWidth: 70, alignment: .leading)
                            Text("\(c.tries) \(c.tries == 1 ? "try" : "tries")").foregroundStyle(Palette.secondary)
                            Spacer()
                            Text("\(c.sent) sent").fontWeight(.semibold).foregroundStyle(Palette.text)
                        }
                        .font(.subheadline).monospacedDigit()
                        .padding(.vertical, 6)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
