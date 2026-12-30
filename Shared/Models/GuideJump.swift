import Foundation

/// The places a viewer can jump to in a week of guide: now, tonight, and the
/// next six days at prime time. Pure so the calendar rules can be tested.
struct GuideJump: Identifiable, Equatable {
    enum Kind: Equatable { case now, tonight, day }

    let kind: Kind
    let label: String
    /// Rows jump to the first programme still airing at this instant.
    let target: Date

    var id: String { label }

    /// "Saturday" for "Sat", which isn't always read as a day.
    var spokenLabel: String {
        kind == .day ? target.formatted(.dateTime.weekday(.wide)) : label
    }

    static let primeTimeHour = 18

    /// Whether `chip` is the one picked (nil: Now). By kind and moment, never
    /// by label: labels are localized, and a day's label is only its weekday.
    static func isPicked(_ chip: GuideJump, picked: GuideJump?) -> Bool {
        guard let picked else { return chip.kind == .now }
        return chip.kind == picked.kind && (chip.kind == .now || chip.target == picked.target)
    }

    static func chips(now: Date, calendar: Calendar = .current) -> [GuideJump] {
        var chips = [GuideJump(kind: .now, label: String(localized: "Now", comment: "guide jump chip"), target: now)]

        let today = calendar.startOfDay(for: now)
        if let tonight = calendar.date(byAdding: .hour, value: primeTimeHour, to: today), tonight > now {
            // "Tonight" only while it is still ahead; after 18:00 it is "Now".
            chips.append(GuideJump(kind: .tonight, label: String(localized: "Tonight", comment: "guide jump chip"), target: tonight))
        }

        let weekday = DateFormatter()
        weekday.calendar = calendar
        // The formatter does not inherit the calendar's zone. Without this a
        // machine in another zone labels 18:00 Denver as the next day — which
        // is exactly what a UTC CI runner did.
        weekday.timeZone = calendar.timeZone
        weekday.dateFormat = "EEE"
        for offset in 1...6 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let prime = calendar.date(byAdding: .hour, value: primeTimeHour, to: day) else { continue }
            chips.append(GuideJump(kind: .day, label: weekday.string(from: prime), target: prime))
        }
        return chips
    }
}
