import Foundation
import Testing
@testable import OpenWeightsKit

/// Each machine keeps its own numbers: a kg stack in a pound gym, uneven pins, add-ons,
/// plates on horns, and the cable stack the lat pulldown comes with.
struct MachineWeightsTests {
    let lb = LoadResolver(units: .imperial)

    func gym(_ items: [String], _ machines: [String: MachineWeights], step: Double? = nil) -> Gym {
        Gym(id: "g", name: "Gym", items: items, weights: AvailableWeights(plates: [45, 25, 10, 5], machine_step: step, machines: machines))
    }

    @Test func namedMachinesReplaceTheOldItem() {
        let c = Catalog.shared
        #expect(c.exercise("machine_chest_press")?.equipment == ["chest_press_machine"])
        #expect(c.exercise("iso_lateral_row")?.equipment == ["row_machine"])
        #expect(c.exercise("dip_machine")?.equipment == ["seated_dip_machine"])
        #expect(c.exercise("back_extension")?.equipment == ["back_extension_bench"])
        // The old tick still covers every named machine, so old gyms keep working.
        let old = c.owned(["machines"])
        for id in ["hack_squat_machine", "pec_deck_machine", "assisted_pull_up_machine", "ghd", "back_extension_bench"] {
            #expect(old.contains(id))
        }
        #expect(!c.owned(["chest_press_machine"]).contains("leg_extension_machine"))
        #expect(c.owned(["specialty"]).contains("chains"))
        #expect(c.owned(["strongman_implements"]).contains("atlas_stones"))
    }

    @Test func aMachineWithoutNumbersUsesTheGymStep() {
        let press = Catalog.shared.exercise("machine_chest_press")!
        #expect(lb.implement(for: press, gym: gym(["chest_press_machine"], [:], step: 10)) == .stack(step: 10, max: nil))
        #expect(lb.implement(for: press, gym: gym(["machines"], [:], step: 10)) == .stack(step: 10, max: nil))
        // Even steps in the user's unit stay a plain stack.
        let even = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(step: 5, max: 150)])
        #expect(lb.implement(for: press, gym: even) == .stack(step: 5, max: 150))
    }

    @Test func aKilogramStackInAPoundGym() throws {
        let pulldown = Catalog.shared.exercise("lat_pulldown")!
        let g = gym(["lat_pulldown"], ["lat_pulldown": MachineWeights(unit: "kg", min: 5, step: 5, max: 100, addons: [2.5])])
        guard case let .machine(m) = lb.implement(for: pulldown, gym: g) else { Issue.record("expected a machine stack"); return }
        #expect(m.unit == "kg" && m.pins.first == 5 && m.pins.last == 100 && m.pins.count == 20)
        // 47.5 kg (45 + 2.5) is a real setting; 104.5 lb from an old log rounds onto it.
        let load = lb.round(105, with: .machine(m))
        #expect(m.onStack(load) == 47.5)
        let s = try #require(m.setting(for: load))
        #expect(s.pin == 45 && s.addons == [2.5])
        #expect(LoadResolver.nextLoad(after: load, up: true, implement: .machine(m)).rounded() == 110) // 50 kg
    }

    @Test func anUnevenStack() {
        let abduct = Catalog.shared.exercise("hip_abduction_machine")!
        let g = gym(["hip_abductor_machine"], ["hip_abductor_machine": MachineWeights(values: [10, 15, 25, 35, 45])])
        guard case let .machine(m) = lb.implement(for: abduct, gym: g) else { Issue.record("expected a machine stack"); return }
        #expect(m.loads == [10, 15, 25, 35, 45])
        #expect(lb.round(32, with: .machine(m)) == 25)
        #expect(lb.round(5, with: .machine(m)) == 10)
        #expect(LoadResolver.nextLoad(after: 15, up: true, implement: .machine(m)) == 25)
    }

    @Test func plateLoadedWithAndWithoutTheSled() {
        let press = Catalog.shared.exercise("machine_chest_press")!
        let plates = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(plates: true)])
        #expect(lb.implement(for: press, gym: plates) == .plateLoaded(sled: nil, platePairs: [45, 25, 10, 5]))
        let sled = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(unit: "kg", plates: true, sled: 20)])
        guard case let .plateLoaded(s?, _) = lb.implement(for: press, gym: sled) else { Issue.record("expected a counted sled"); return }
        #expect(abs(s - 44.09) < 0.01)
        // The leg press loads with plates until it's told it has a stack.
        let leg = Catalog.shared.exercise("leg_press")!
        #expect(lb.implement(for: leg, gym: gym(["leg_press"], [:])) == .plateLoaded(sled: nil, platePairs: [45, 25, 10, 5]))
        #expect(lb.implement(for: leg, gym: gym(["leg_press"], ["leg_press": MachineWeights(plates: false, step: 10)])) == .stack(step: 10, max: nil))
    }

    @Test func theLatPulldownUsesTheCableStackItComesWith() {
        let pulldown = Catalog.shared.exercise("lat_pulldown")!
        let g = gym(["cable_machine"], ["cable_machine": MachineWeights(step: 5, max: 200, stacks: 2)])
        #expect(lb.implement(for: pulldown, gym: g) == .stack(step: 5, max: 200))
    }

    @Test func assistantWeightsMergeMachineByMachine() {
        let a = AvailableWeights(machines: ["lat_pulldown": MachineWeights(unit: "kg", step: 5)])
        let b = AvailableWeights(smith_bar: 15, machines: ["pec_deck_machine": MachineWeights(unit: "kg", step: 5)])
        let out = InboxApplier.merge(a, b)
        #expect(out.machines?.keys.sorted() == ["lat_pulldown", "pec_deck_machine"])
        #expect(out.smith_bar == 15)
    }
}
