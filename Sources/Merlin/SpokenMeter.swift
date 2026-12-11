import Foundation

// Round 18, W3: the spoken loops (the quick loop, the wide loop and quick answers, spoken or typed) have their OWN day
// meter. It never takes from the agents' meter (`AgentSpend`, $3.00 a day in `AgentPool`), and the agents never take
// from it. Same rates table (`AgentLoop.Reader.rates`) and the same day boundary (this Mac's calendar day).

/// S2b: the one switch for every money check (the spoken gate, the run's money stop, `--max-budget-usd`, the pool's day
/// and unattended caps, an asked agent's money floor). Default OFF: no dollar number stops, refuses or limits anything;
/// the meters still count, as a log. Hidden UserDefaults key `moneyGatesOn`, no settings row.
enum MoneyGates {
    /// Tests set this to pin a side (`nil` = read the key).
    nonisolated(unsafe) static var testOverride: Bool? = nil
    static var on: Bool { testOverride ?? (UserDefaults.standard.object(forKey: "moneyGatesOn") as? Bool ?? false) }
}

/// The spoken loops' money and size limits, in one place.
/// The master's decision of 2026-12-07; Merlin can change these numbers. There is no settings row for them.
enum SpokenLimits {
    /// What all spoken runs together may spend in one day.
    static let dayUSD = 2.00
    /// What one wide run may spend: the wide loop stops there with a plain line.
    static let wideRunUSD = 0.25
    /// The least money that must be left today for a short command on the quick loop (or a quick answer).
    static let quickMinUSD = 0.02
    /// The wide run's token stop. It counts cache reads on every turn, so it sits above what 15 steps need; the
    /// money stop (`wideRunUSD`) is the real limit.
    static let wideTokenCap = 1_500_000
    /// The wide run's clock (not counted while a yes dialog waits): the same 10 minutes as every task.
    static let wideTimeLimit: TimeInterval = AgentLoop.taskTimeLimit

    /// The line when today's spoken money is used.
    static let dayLine = "Today's limit for spoken tasks is used. Short commands still work if a little money is left; "
        + "for a bigger task, start an agent in the Agents window, or try again tomorrow."
    /// The stop reason of a wide run at its money stop (the loop shows "Stopped: <reason>.").
    static let runStopReason = moneyReason(wideRunUSD)
    /// F1.2: the money limit that really fired, with its real amount (a run may carry another cap than the default).
    static func moneyReason(_ usd: Double) -> String { String(format: "it reached the $%.2f limit for one spoken task", usd) }

    enum Gate: Equatable { case run, refuse(String) }

    /// May a spoken run start with `spentToday` already spent? A wide run needs a full `wideRunUSD` left; a quick
    /// command (or a quick answer) needs `quickMinUSD`. A refused run is never moved to the agents' meter.
    static func gate(wide: Bool, spentToday: Double) -> Gate {
        guard MoneyGates.on else { return .run } // the switch is off: money refuses nothing
        let left = dayUSD - spentToday
        return left >= (wide ? wideRunUSD : quickMinUSD) ? .run : .refuse(dayLine)
    }

    /// What one finished run costs the meter: the larger of the CLI's own cost (0 when it sent none, as with a stopped
    /// run) and the rates-table estimate. No fixed cap: a stopped run pays what it used. The rule checks' cost is added.
    static func charge(cost: Double?, estimate: Double, review: Double) -> Double {
        max(0, max(estimate, cost ?? 0)) + max(0, review)
    }
}

/// The spoken loops' day meter (its own key; `AgentSpend` keeps the agents').
final class SpokenSpend {
    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    static let key = "spokenSpendToday"

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.defaults = defaults; self.now = now; self.calendar = calendar
    }

    /// What spoken runs spent today (0 on a new day).
    var today: Double {
        guard let d = defaults.dictionary(forKey: Self.key), let day = d["day"] as? Double,
              calendar.isDate(Date(timeIntervalSince1970: day), inSameDayAs: now()) else { return 0 }
        return d["usd"] as? Double ?? 0
    }

    func add(_ usd: Double) {
        defaults.set(["day": now().timeIntervalSince1970, "usd": today + max(0, usd)], forKey: Self.key)
    }
}
