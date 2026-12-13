import Foundation

/// The four tabs.
enum AppTab: String, Hashable {
    case today, plan, progress, you
}

/// Progress shows trends or the workout history.
enum ProgressSegment: String, Hashable, CaseIterable, Identifiable {
    case trends, history
    var id: String { rawValue }
    var label: String { self == .trends ? "Trends" : "History" }
}

extension AppModel {
    /// Opens a tab by name, including the names of the tabs before there were four
    /// (history, gyms, settings), so older launch arguments and links still land.
    func open(tabNamed name: String) {
        switch name {
        case "plan": tab = .plan
        case "progress": tab = .progress; progressView = .trends
        case "history": tab = .progress; progressView = .history
        case "gyms": tab = .you; youPath = [.gyms]
        case "body": tab = .you; youPath = [.body]
        case "health": tab = .you; youPath = [.health]
        case "profile": tab = .you; youPath = [.profile]
        case "limits": tab = .you; youPath = [.limits]
        case "guided": tab = .you; youPath = [.guided]
        case "assistant": tab = .you; youPath = [.assistant]
        case "sharing": tab = .you; youPath = [.sharing]
        case "deleted": tab = .you; youPath = [.deleted]
        case "backup": tab = .you; youPath = [.backup]
        case "export": tab = .you; youPath = [.export]
        case "appcolor": tab = .you; youPath = [.appColor]
        case "you", "settings": tab = .you
        case "start":
            // The Next up widget's Start: the running workout if there is one, else the next session.
            tab = .today
            if activeWorkout != nil { workoutOpen = true }
            else if let s = upNext { start(s, gym: gymFor(session: s.session)) }
        default: tab = .today
        }
    }

    /// New things from the assistant on the Plan tab: programs waiting for an answer, and
    /// plans that arrived since Plan was last opened.
    var planBadge: Int {
        _ = planSeenTick // observed, so opening Plan clears the badge
        let seen = UserDefaults.standard.object(forKey: "plan.seenAt") as? Date ?? .distantPast
        return incomingPrograms.count + inbox.filter { $0.receivedAt > seen }.count
    }

    /// Plan is on screen: its plans aren't new any more.
    func planSeen() {
        UserDefaults.standard.set(Date.now, forKey: "plan.seenAt")
        planSeenTick += 1
    }

    /// Opens Gyms on the You tab.
    func manageGyms() {
        tab = .you
        youPath = [.gyms]
    }

    /// Opens Injuries and limits on the You tab (from Plan's "Planning around").
    func openLimits() {
        tab = .you
        youPath = [.limits]
    }
}
