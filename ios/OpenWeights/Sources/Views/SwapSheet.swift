import OpenWeightsKit
import SwiftUI

/// Swap an exercise mid-workout: the plan's alternatives, similar moves the gym can do, or
/// search. A system sheet (its toolbar and close button are glass); the list stays solid.
struct SwapSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let index: Int
    @State private var query = ""
    @State private var suggestions: [SwapCandidate] = []
    @State private var results: [SwapCandidate] = []

    var body: some View {
        NavigationStack {
            List {
                if let item = model.activeWorkout?.items[safe: index] {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Replacing").font(.footnote).foregroundStyle(Palette.secondary)
                            Text(item.name).font(.headline).foregroundStyle(Palette.text)
                            Text(scope(item)).font(.footnote).foregroundStyle(Palette.secondary)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                }
                if query.isEmpty {
                    let plan = suggestions.filter { $0.source == .plan }
                    let similar = suggestions.filter { $0.source != .plan }
                    if !plan.isEmpty { Section("Your plan's alternatives") { ForEach(plan) { row($0) } } }
                    if !similar.isEmpty { Section("Similar · at \(gymName)") { ForEach(similar) { row($0) } } }
                    if suggestions.isEmpty {
                        Text("Nothing similar at \(gymName). Search for any exercise.").foregroundStyle(Palette.secondary)
                    }
                } else if results.isEmpty {
                    Text("No exercise at \(gymName) matches “\(query)”.").foregroundStyle(Palette.secondary)
                } else {
                    Section { ForEach(results) { row($0) } }
                }
                Section {} footer: {
                    Text("Same reps and effort as planned. Starting weights come from your history with each exercise. You can undo a swap for a few seconds.")
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search all exercises")
            .navigationTitle("Swap exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
            }
            .task { load() }
            .onChange(of: query) { search() }
        }
    }

    var gym: Gym? { model.gyms.first { $0.id == model.activeWorkout?.gymId } ?? model.todaysGym }
    var gymName: String { gym?.name ?? "your gym" }

    func scope(_ item: WorkoutDraft.Item) -> String {
        let real = item.sets.filter { $0.standIn != true }
        let done = real.filter { $0.done || $0.skipped == true }.count
        let left = real.count - done
        if done == 0 { return left == 1 ? "Its set moves to what you pick." : "All \(left) sets move to what you pick." }
        return "\(done) of \(real.count) sets done. Those stay logged as \(item.name); the \(left) left move to what you pick."
    }

    func row(_ c: SwapCandidate) -> some View {
        Button {
            model.swap(item: index, to: c.exerciseId)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                    Text(c.lastTime.map { "Last · \($0)" } ?? "New to you").font(.footnote).foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(start(c)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Swaps the remaining sets to \(c.name)")
    }

    func start(_ c: SwapCandidate) -> String {
        switch c.measure {
        case .loadReps:
            if let l = c.suggestedLoad { return "Start at \(TrainingMath.number(l)) \(model.units.load.rawValue)" }
            return "Start light"
        case .bodyweight, .reps: return "Bodyweight"
        case .time, .loadTime: return "Timed"
        case .loadDistance: return "Carry"
        }
    }

    func load() {
        guard let item = model.activeWorkout?.items[safe: index] else { return }
        suggestions = (try? model.workouts.swapCandidates(for: item, gym: gym)) ?? []
    }

    func search() {
        guard let item = model.activeWorkout?.items[safe: index] else { return }
        results = (try? model.workouts.swapSearch(query, for: item, gym: gym)) ?? []
    }
}

extension WorkoutDraft.Item {
    /// Sets still to do (swapping only moves these).
    var hasOpenSets: Bool { sets.contains { !$0.done && $0.skipped != true } }
}
