import Foundation
import SwiftData
import UserNotifications

struct LevelUp: Hashable {
    let lift: String
    let level: StrengthLevel
}

struct LiftForecast: Hashable {
    let lift: String
    let text: String
}

/// Summary of one Monday–Sunday week.
struct WeeklyRecap {
    let start: Date
    let sessions: Int
    let goal: Int
    /// Pounds.
    let volume: Double
    let prevVolume: Double
    /// Display units (mi or km).
    let runDistance: Double
    let runGoal: Double
    let runTime: TimeInterval
    let runs: Int
    let prs: [PRResult]
    /// Pounds, trend weight end of week minus start.
    let weightChange: Double?
    let weightEnd: Double?
    let leanChange: Double?
    let levelUps: [LevelUp]
    let forecasts: [LiftForecast]
    let muscles: [Muscle: MuscleVolume]
    var suggestion: String

    var end: Date { Calendar.mondayFirst.date(byAdding: .day, value: 7, to: start)! }
    var isEmpty: Bool { sessions == 0 && runs == 0 }
}

enum WeeklyRecaps {
    static let notificationID = "weekly-recap"
    /// Recaps unlock at 6 pm on Sunday.
    static let unlockHour = 18

    /// Start of the most recent week whose recap is out.
    static func latestWeek(now: Date = Date()) -> Date {
        let cal = Calendar.mondayFirst
        let thisWeek = Analytics.weekStart(now)
        let sundayEvening = cal.date(byAdding: .hour, value: 6 * 24 + unlockHour, to: thisWeek)!
        return now >= sundayEvening ? thisWeek : cal.date(byAdding: .day, value: -7, to: thisWeek)!
    }

    @MainActor
    static func build(week start: Date, workouts: [Workout], exercises: [Exercise], health: HealthStore,
                      settings: AppSettings = .shared, data: StatsData? = nil) -> WeeklyRecap {
        let cal = Calendar.mondayFirst
        let end = cal.date(byAdding: .day, value: 7, to: start)!
        let prevStart = cal.date(byAdding: .day, value: -7, to: start)!
        let data = data ?? StatsData(workouts: workouts, weights: health.weights)
        let week = Analytics.finished(workouts).filter { $0.startedAt >= start && $0.startedAt < end }
        let sets = data.sets(from: start, to: end)
        let volume = sets.reduce(0) { $0 + $1.volume }
        let prevVolume = data.sets(from: prevStart, to: start).reduce(0) { $0 + $1.volume }
        let runs = health.runs.filter { $0.start >= start && $0.start < end }
        let runDistance = runs.reduce(0) { $0 + Units.runDisplay($1.meters) }
        let runGoal = settings.unit == .lb ? settings.weeklyRunGoal : settings.weeklyRunGoal * 1.609344
        let prs = week.sorted { $0.startedAt < $1.startedAt }.flatMap { Analytics.workoutPRs($0) }

        let trend = BodyMath.trend(health.weights)
        let weighedIn = health.weights.contains { $0.date >= start && $0.date < end }
        var weightChange: Double?, weightEnd: Double?
        if weighedIn, trend.contains(where: { $0.date < start }), let a = BodyMath.trend(at: start, trend), let b = BodyMath.trend(at: end, trend) {
            weightChange = b - a; weightEnd = b
        }
        var leanChange: Double?
        if let last = health.lean.last(where: { $0.date >= start && $0.date < end }),
           let before = health.lean.last(where: { $0.date < start && $0.date > start.addingTimeInterval(-30 * 86_400) }) {
            leanChange = last.value - before.value
        }

        var levelUps: [LevelUp] = [], forecasts: [LiftForecast] = []
        var stalled: [(Exercise, Guidance)] = [], ready: [(Exercise, Guidance)] = []
        let trained = Set(sets.map { $0.exercise.persistentModelID })
        for ex in exercises where trained.contains(ex.persistentModelID) {
            let all = Analytics.sessions(ex).filter { $0.date < end }
            if let after = StrengthStandards.standing(ex, sessions: all, trend: trend, at: end) {
                let before = StrengthStandards.standing(ex, sessions: all, trend: trend, at: start)
                if after.level > (before?.level ?? .beginner) && after.level > .beginner { levelUps.append(LevelUp(lift: ex.name, level: after.level)) }
            }
            if ex.kind == .weightReps, let p = PRForecast.forecast(all, now: end).projection {
                forecasts.append(LiftForecast(lift: ex.name, text: "\(Fmt.w(p.target)) × \(p.reps) around \(Fmt.date(p.date, "MMM d"))"))
            }
            if let last = all.last, let g = Progression.guidance(kind: ex.kind, config: ProgressionConfig(last.entry), sessions: all) {
                if g.status == .stalled { stalled.append((ex, g)) }
                if g.status == .ready || g.status == .tooEasy { ready.append((ex, g)) }
            }
        }
        let order = { (n: String) in StrengthStandards.order.firstIndex(of: n.lowercased()) ?? 99 }
        forecasts.sort { order($0.lift) < order($1.lift) }
        let muscles = MuscleBalance.volumes(sets)

        var r = WeeklyRecap(start: start, sessions: week.count, goal: settings.weeklyLiftGoal, volume: volume, prevVolume: prevVolume,
                            runDistance: runDistance, runGoal: runGoal, runTime: runs.reduce(0) { $0 + $1.duration }, runs: runs.count,
                            prs: prs, weightChange: weightChange, weightEnd: weightEnd, leanChange: leanChange,
                            levelUps: levelUps, forecasts: Array(forecasts.prefix(4)), muscles: muscles, suggestion: "")
        r.suggestion = suggestion(r, stalled: stalled, ready: ready, history: data.sets)
        return r
    }

    /// One concrete thing to do next week, most important first.
    static func suggestion(_ r: WeeklyRecap, stalled: [(Exercise, Guidance)], ready: [(Exercise, Guidance)], history: [StatSet]) -> String {
        if r.isEmpty { return "Log one workout or run next week to start a streak." }
        if r.sessions < r.goal {
            let missing = r.goal - r.sessions
            return "You lifted \(r.sessions) of \(r.goal) sessions. Book \(missing == 1 ? "one more session" : "\(missing) more sessions") on your calendar now to hit \(r.goal) next week."
        }
        if let (ex, g) = stalled.first {
            let kind = ex.kind
            if kind == .weightReps {
                let step = AppSettings.shared.unit == .lb ? 5.0 : Units.lbPerKg * 2.5
                let deload = (g.weight * 0.9 / step).rounded() * step
                return "\(ex.name) has stalled at \(Fmt.wu(g.weight)). Drop to \(Fmt.wu(deload)) next week and build back up to \(g.sets) × \(g.repHigh)."
            }
            return "\(ex.name) has stalled. Switch to an easier variation or slower tempo next week and build reps back up."
        }
        let under = MuscleBalance.major.compactMap { r.muscles[$0] }.filter { $0.sets < MuscleBalance.target($0.muscle).lowerBound / 2 }
            .sorted { $0.sets < $1.sets }.first
        if let v = under {
            let add = Int(MuscleBalance.target(v.muscle).lowerBound - v.sets.rounded(.down))
            let pick = Dictionary(grouping: history.filter { $0.primary == v.muscle }) { $0.exercise.name }.max { $0.value.count < $1.value.count }?.key
            return "\(v.muscle.title) got \(Fmt.num(v.sets)) sets. Add \(add) next week\(pick.map { ", e.g. \(min(add, 4)) sets of \($0)" } ?? "")."
        }
        if let (ex, g) = ready.first {
            return "\(ex.name) is ready to move up: start next week at \(ex.kind == .weightReps ? Fmt.wu(g.nextWeight) : Progression.weightText(g.nextWeight, kind: ex.kind))."
        }
        if r.runGoal > 0 && r.runDistance < r.runGoal * 0.8 {
            let gap = r.runGoal - r.runDistance
            return "You ran \(Fmt.fixed(r.runDistance, 1)) of \(Fmt.num(r.runGoal)) \(Units.runLabel). Add one easy \(Fmt.num(max(2, gap.rounded()))) \(Units.runLabel) run."
        }
        return "Everything hit target. Repeat the plan and aim for one more rep per set on your main lifts."
    }

    /// Weeks with any lifting or running, newest first, ending at `latest`.
    @MainActor
    static func history(latest: Date, workouts: [Workout], health: HealthStore, weeks: Int = 12) -> [Date] {
        let cal = Calendar.mondayFirst
        return (0..<weeks).compactMap { i -> Date? in
            let s = cal.date(byAdding: .day, value: -7 * i, to: latest)!
            let e = cal.date(byAdding: .day, value: 7, to: s)!
            let any = workouts.contains { $0.endedAt != nil && $0.startedAt >= s && $0.startedAt < e } || health.runs.contains { $0.start >= s && $0.start < e }
            return any ? s : nil
        }
    }

    /// Repeating Sunday 6 pm reminder; removed when turned off in Settings.
    static func scheduleNotification(enabled: Bool = AppSettings.shared.weeklyRecapNotify, ask: Bool = false) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        guard enabled else { return }
        func add() {
            let content = UNMutableNotificationContent()
            content.title = "Your weekly recap is ready"
            content.body = "Sessions, volume, miles, PRs and one thing to try next week."
            var comps = DateComponents()
            comps.weekday = 1
            comps.hour = unlockHour
            center.add(UNNotificationRequest(identifier: notificationID, content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)))
        }
        center.getNotificationSettings { s in
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: add()
            case .notDetermined where ask: center.requestAuthorization(options: [.alert, .sound]) { ok, _ in if ok { add() } }
            default: break
            }
        }
    }
}
