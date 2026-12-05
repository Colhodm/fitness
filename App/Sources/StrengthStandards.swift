import Foundation

enum StrengthLevel: Int, CaseIterable, Comparable {
    case beginner, novice, intermediate, advanced, elite
    var title: String { ["Beginner", "Novice", "Intermediate", "Advanced", "Elite"][rawValue] }
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Where a lift's recent est. 1RM sits against bodyweight-ratio standards.
struct StrengthStanding {
    let lift: String
    let level: StrengthLevel
    /// Est. 1RM ÷ trend bodyweight.
    let ratio: Double
    /// Pounds. Total load (bodyweight + added, or bodyweight − assist) for bodyweight lifts.
    let e1RM: Double
    let bodyweight: Double
    /// Ratio at which Novice, Intermediate, Advanced and Elite start.
    let thresholds: [Double]
    let bodyweightLift: Bool

    var next: StrengthLevel? { StrengthLevel(rawValue: level.rawValue + 1) }
    /// Pounds of est. 1RM still needed to reach the next level.
    var toNext: Double? { next.map { max(0, thresholds[$0.rawValue - 1] * bodyweight - e1RM) } }
    /// Position on the five-segment Beginner…Elite scale, 0–1.
    var scale: Double {
        let i = level.rawValue
        let lo = i == 0 ? 0 : thresholds[i - 1]
        let hi = i < thresholds.count ? thresholds[i] : thresholds[thresholds.count - 1] * 1.2
        return (Double(i) + min(1, max(0, (ratio - lo) / max(0.01, hi - lo)))) / 5
    }
}

enum StrengthStandards {
    /// One-rep max ÷ bodyweight at which Novice, Intermediate, Advanced and Elite start (Beginner is below Novice).
    ///
    /// Source: Strength Level (strengthlevel.com) bodyweight-ratio standards for men, built from user-logged lifts,
    /// rounded to 0.05. Pull-up, chin-up and dip use total load (bodyweight + added weight) and are approximated from
    /// its rep standards: ~3 reps Novice, ~9 Intermediate, ~15 Advanced, ~25 Elite.
    static let table: [String: [Double]] = [
        "bench press": [0.75, 1.25, 1.75, 2.0],
        "back squat": [1.25, 1.5, 2.25, 2.75],
        "squat": [1.25, 1.5, 2.25, 2.75],
        "deadlift": [1.5, 2.0, 2.5, 3.0],
        "overhead press": [0.55, 0.8, 1.05, 1.35],
        "barbell row": [0.75, 1.0, 1.5, 1.75],
        "front squat": [1.0, 1.25, 1.75, 2.25],
        "incline bench press": [0.65, 1.0, 1.4, 1.75],
        "romanian deadlift": [1.0, 1.25, 1.75, 2.25],
        "hip thrust": [1.0, 1.75, 2.5, 3.5],
        "pull-up": [1.1, 1.3, 1.5, 1.8],
        "chin-up": [1.1, 1.3, 1.55, 1.85],
        "dip": [1.2, 1.45, 1.75, 2.0],
    ]
    /// Display order for Trends.
    static let order = ["bench press", "back squat", "squat", "deadlift", "overhead press", "barbell row", "pull-up", "chin-up",
                        "front squat", "incline bench press", "romanian deadlift", "hip thrust", "dip"]

    static func key(_ ex: Exercise) -> String? {
        guard [.weightReps, .bodyweight].contains(ex.kind) else { return nil }
        let n = ex.name.lowercased()
        return table[n] != nil ? n : nil
    }

    static func thresholds(_ ex: Exercise) -> [Double]? { key(ex).flatMap { table[$0] } }

    /// Best est. 1RM of a session in pounds; bodyweight lifts include bodyweight at that date.
    static func e1RM(_ s: Session, kind: ExerciseKind, bodyweight bw: Double) -> Double {
        // Bodyweight tiers are based on high-rep sets (~15–25 reps): count them, capping very long sets at 30 reps.
        if kind == .bodyweight {
            return s.sets.filter { $0.reps > 0 }.map { Analytics.e1RM(bw + $0.weight, min($0.reps, 30)) }.max() ?? 0
        }
        return s.sets.filter { $0.reps > 0 && $0.reps <= 12 }.map { Analytics.e1RM($0.weight, $0.reps) }.max() ?? 0
    }

    /// Standing from the best est. 1RM in the `days` before `date`. Nil without a standard, sessions or bodyweight.
    static func standing(_ ex: Exercise, sessions: [Session], trend: [TrendPoint], at date: Date = Date(), days: Int = 56) -> StrengthStanding? {
        guard let t = thresholds(ex), let bw = BodyMath.trend(at: date, trend), bw > 0 else { return nil }
        let from = date.addingTimeInterval(-Double(days) * 86_400)
        let recent = sessions.filter { $0.date > from && $0.date <= date }
        let best = recent.map { e1RM($0, kind: ex.kind, bodyweight: BodyMath.trend(at: $0.date, trend) ?? bw) }.max() ?? 0
        guard best > 0 else { return nil }
        let ratio = best / bw
        let level = StrengthLevel(rawValue: t.lastIndex { ratio >= $0 }.map { $0 + 1 } ?? 0) ?? .beginner
        return StrengthStanding(lift: ex.name, level: level, ratio: ratio, e1RM: best, bodyweight: bw, thresholds: t,
                                bodyweightLift: ex.kind == .bodyweight)
    }

    static func nextText(_ s: StrengthStanding) -> String {
        guard let next = s.next, let need = s.toNext else { return "Top level" }
        return "+\(Fmt.wu(need)) to \(next.title)"
    }
}
