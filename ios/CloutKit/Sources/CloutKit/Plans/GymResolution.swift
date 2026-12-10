import Foundation

/// Which gym a session uses, the same rule as the server (server/src/snapshot.ts):
/// the session's own gym, else a trip gym whose dates cover the day, else the weekday
/// gym, else the default.
public enum GymResolution {
    public static func gym(for gymId: String?, date: String?, gyms: [Gym], settings: GymSettings?, today: String,
                           calendar: LocalCalendar) -> Gym? {
        if let id = gymId, let g = gyms.first(where: { $0.id == id }) { return g }
        let day = date ?? today
        if let trip = gyms.first(where: { g in
            guard let until = g.temporaryUntil else { return false }
            return until >= day && (g.temporaryFrom ?? "") <= day
        }) { return trip }
        if let id = settings?.by_day[calendar.weekdayKey(day)], let g = gyms.first(where: { $0.id == id }) { return g }
        return gyms.first { $0.id == settings?.default_gym_id } ?? gyms.first
    }
}
