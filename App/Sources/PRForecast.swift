import Foundation

/// Projects the est. 1RM trend to the next round-number rep target.
enum PRForecast {
    static let weeks = 12
    static let minSessions = 4
    static let reps = 5

    struct Projection {
        /// Pounds.
        let target: Double
        let reps: Int
        let date: Date
        /// Est. 1RM change per week, pounds.
        let perWeek: Double
        /// Fitted est. 1RM (pounds) at the last session, and the est. 1RM the target needs.
        let from: (date: Date, e1RM: Double)
        let to: (date: Date, e1RM: Double)
        let sessions: Int
    }

    enum Result {
        case notEnoughData(sessions: Int)
        case flat(perWeek: Double, sessions: Int)
        case tooFar(target: Double, perWeek: Double)
        case projected(Projection)

        var projection: Projection? { if case .projected(let p) = self { p } else { nil } }
    }

    static func forecast(_ all: [Session], now: Date = Date()) -> Result {
        let from = now.addingTimeInterval(-Double(weeks * 7) * 86_400)
        let pts = all.filter { $0.date >= from && $0.date <= now && $0.bestE1RM > 0 }
        guard pts.count >= minSessions, let first = pts.first, let last = pts.last else { return .notEnoughData(sessions: pts.count) }
        let xs = pts.map { $0.date.timeIntervalSince(first.date) / 86_400 }
        let ys = pts.map(\.bestE1RM)
        // Theil–Sen: median of pairwise slopes, robust to a single bad or great day.
        var slopes: [Double] = []
        for i in 0..<xs.count { for j in (i + 1)..<xs.count where xs[j] - xs[i] >= 0.5 { slopes.append((ys[j] - ys[i]) / (xs[j] - xs[i])) } }
        guard !slopes.isEmpty else { return .notEnoughData(sessions: pts.count) }
        let slope = median(slopes)
        let intercept = median(zip(xs, ys).map { $1 - slope * $0 })
        let fitted = intercept + slope * xs[xs.count - 1]
        let perWeek = slope * 7
        // Under ~0.25 % of est. 1RM (min 0.5 lb) a week is noise, not a trend.
        guard perWeek >= max(0.5, fitted * 0.0025) else { return .flat(perWeek: perWeek, sessions: pts.count) }
        let factor = 1 + Double(reps) / 30
        let current = Units.display(fitted / factor)
        // Never forecast a weight already lifted for the target reps in this window.
        let done = Units.display(pts.flatMap(\.sets).filter { $0.reps >= reps }.map(\.weight).max() ?? 0)
        let base = max(current, done)
        let step: Double = AppSettings.shared.unit == .lb ? (base >= 100 ? 25 : 10) : (base >= 50 ? 10 : 5)
        let targetDisplay = (base / step).rounded(.down) * step + step
        let target = Units.pounds(fromDisplay: targetDisplay)
        let need = target * factor
        let days = (need - fitted) / slope
        guard days <= 365 else { return .tooFar(target: target, perWeek: perWeek) }
        let date = last.date.addingTimeInterval(days * 86_400)
        return .projected(Projection(target: target, reps: reps, date: date, perWeek: perWeek,
                                     from: (last.date, fitted), to: (date, need), sessions: pts.count))
    }

    static func headline(_ r: Result) -> String {
        switch r {
        case .notEnoughData: "Not enough data"
        case .flat: "Trend flat"
        case .tooFar(let t, _): "\(Fmt.w(t)) × \(reps) is over a year out"
        case .projected(let p): "At this rate: \(Fmt.w(p.target)) × \(p.reps) around \(Fmt.date(p.date, "MMM d"))"
        }
    }

    static func detail(_ r: Result) -> String {
        switch r {
        case .notEnoughData(let n):
            "Needs \(minSessions) sessions in the last \(weeks) weeks to fit a trend; you have \(n)."
        case .flat(let w, let n):
            "Est. 1RM is moving \(rate(w))/week over your last \(n) sessions, too little to forecast a new target."
        case .tooFar(_, let w):
            "Est. 1RM is up \(rate(w))/week. Keep adding reps and the forecast will come in."
        case .projected(let p):
            "Est. 1RM \(rate(p.perWeek))/week over your last \(p.sessions) sessions (robust fit, \(weeks) weeks)."
        }
    }

    /// Weekly est. 1RM change with one decimal, e.g. "+0.3 lb".
    static func rate(_ pounds: Double) -> String { "\(Fmt.signed(Units.display(pounds), decimals: 1)) \(Units.unitLabel)" }

    private static func median(_ v: [Double]) -> Double {
        let s = v.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }
}
