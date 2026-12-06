import Foundation
import SwiftData
import UserNotifications

// MARK: - Areas and metrics

enum MobilityAreaKind: String, CaseIterable, Identifiable, Codable {
    case ankles, hips, shoulders, hamstrings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Trained on leg days; shoulders come up on upper-body days.
    var isLower: Bool { self != .shoulders }
    /// Self-test logged in the warm-up check.
    var warmup: MobilityMetric {
        switch self {
        case .ankles: .kneeToWall
        case .hips: .butterfly
        case .shoulders: .backScratch
        case .hamstrings: .sitReach
        }
    }
    /// Metric shown on the problem-area list and the area's chart.
    var primary: MobilityMetric {
        switch self {
        case .ankles: .kneeToWall
        case .hips: .squatDepth
        case .shoulders: .overheadReach
        case .hamstrings: .toeTouch
        }
    }
    var flagWhere: FlagWhere {
        switch self {
        case .ankles: .ankles
        case .hips: .hips
        case .shoulders: .shoulders
        case .hamstrings: .lowerBack
        }
    }
    var defaultDrills: [(String, String, Double)] {
        switch self {
        case .ankles: [("Knee-to-wall rocks", "2 × 10 each side · left first", 3), ("Wall calf stretch", "2 × 45 s each side", 3)]
        case .hips: [("90/90 switches", "2 × 8 each side", 3), ("Couch stretch", "2 × 45 s each side", 4)]
        case .shoulders: [("Wall slides", "2 × 10", 3), ("Doorway pec stretch", "2 × 30 s each side", 2)]
        case .hamstrings: [("Jefferson curl, light", "2 × 8 slow", 3), ("Banded leg lowers", "2 × 10 each side", 3)]
        }
    }
}

enum MobilitySource { case warmup, camera }

enum MobilityMetric: String, CaseIterable, Identifiable {
    case kneeToWall, butterfly, backScratch, sitReach
    case squatDepth, hipShift, ankleBend, overheadReach, toeTouch
    var id: String { rawValue }

    static let camera: [MobilityMetric] = [.squatDepth, .hipShift, .ankleBend, .overheadReach, .toeTouch]

    var source: MobilitySource { Self.camera.contains(self) ? .camera : .warmup }
    var title: String {
        switch self {
        case .kneeToWall: "Knee-to-wall"
        case .butterfly: "Butterfly knee height"
        case .backScratch: "Back-scratch gap"
        case .sitReach: "Sit and reach"
        case .squatDepth: "Squat depth"
        case .hipShift: "Hip shift"
        case .ankleBend: "Ankle bend"
        case .overheadReach: "Overhead reach"
        case .toeTouch: "Toe touch"
        }
    }
    var how: String {
        switch self {
        case .kneeToWall: "Foot a set distance from the wall, knee touches it, heel down"
        case .butterfly: "Soles together, knee to floor"
        case .backScratch: "Gap between fingers behind your back, that arm on top"
        case .sitReach: "One leg straight, fingertips past toes"
        default: "Measured by the camera"
        }
    }
    var areaLabel: String {
        switch self {
        case .squatDepth, .hipShift, .butterfly: "Hips"
        case .ankleBend, .kneeToWall: "Ankles"
        case .overheadReach, .backScratch: "Shoulders"
        case .toeTouch, .sitReach: "Hamstrings"
        }
    }
    var unit: String { [.ankleBend, .overheadReach].contains(self) ? "°" : "cm" }
    var bilateral: Bool { ![.squatDepth, .hipShift, .toeTouch].contains(self) }
    var higherIsBetter: Bool { ![.butterfly, .backScratch, .hipShift].contains(self) }
    var step: Double { 1 }
    /// Changes smaller than this are noise ("Same").
    var noise: Double { source == .camera ? (unit == "°" ? 3 : 1.5) : 0.5 }
    /// Default goal and the "very tight" end of the 0–10 tightness scale.
    var goal: Double {
        switch self {
        case .kneeToWall: 10
        case .butterfly: 10
        case .backScratch: 0
        case .sitReach: 10
        case .squatDepth: 5
        case .hipShift: 0
        case .ankleBend: 40
        case .overheadReach: 175
        case .toeTouch: 10
        }
    }
    var floor: Double {
        switch self {
        case .kneeToWall: 0
        case .butterfly: 35
        case .backScratch: 25
        case .sitReach: -15
        case .squatDepth: -25
        case .hipShift: 8
        case .ankleBend: 15
        case .overheadReach: 140
        case .toeTouch: -20
        }
    }
}

// MARK: - Models

@Model
final class MobilityArea {
    var uuid: UUID = UUID()
    var kindRaw: String = MobilityAreaKind.ankles.rawValue
    var order: Int = 0
    var createdAt: Date = Date()
    var goal: Double = 0
    var lastSkipped: Date?
    @Relationship(deleteRule: .cascade, inverse: \MobilityDrill.area) var drills: [MobilityDrill] = []

    init(kind: MobilityAreaKind, order: Int) {
        kindRaw = kind.rawValue
        self.order = order
        goal = kind.primary.goal
    }
    var kind: MobilityAreaKind { MobilityAreaKind(rawValue: kindRaw) ?? .ankles }
    var sortedDrills: [MobilityDrill] { drills.sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) } }
}

@Model
final class MobilityEntry {
    var uuid: UUID = UUID()
    var date: Date = Date()
    var metricRaw: String = MobilityMetric.kneeToWall.rawValue
    var left: Double?
    var right: Double?
    var value: Double?
    /// Set when the entry came from a camera check.
    var checkID: UUID?

    init(date: Date, metric: MobilityMetric, left: Double? = nil, right: Double? = nil, value: Double? = nil, checkID: UUID? = nil) {
        self.date = date
        metricRaw = metric.rawValue
        self.left = left
        self.right = right
        self.value = value
        self.checkID = checkID
    }
    var metric: MobilityMetric { MobilityMetric(rawValue: metricRaw) ?? .kneeToWall }
    /// Worst side for bilateral metrics, else the value.
    var score: Double? {
        let vals = [left, right].compactMap { $0 }
        if vals.isEmpty { return value }
        return metric.higherIsBetter ? vals.min() : vals.max()
    }
}

@Model
final class MobilityCheck {
    var uuid: UUID = UUID()
    var date: Date = Date()
    /// TightSpot raw values picked after the check.
    var tightRaw: [String] = []
    /// File name in `Mobility.clipDirectory`, kept for 90 days when the user turns it on.
    var clipFile: String?
    init(date: Date) { self.date = date }
}

@Model
final class MobilityDrill {
    var name: String = ""
    var detail: String = ""
    var minutes: Double = 3
    var order: Int = 0
    var createdAt: Date = Date()
    var completions: [Date] = []
    var area: MobilityArea?
    init(name: String, detail: String, minutes: Double, order: Int) {
        self.name = name
        self.detail = detail
        self.minutes = minutes
        self.order = order
    }
}

enum FlagWhere: String, CaseIterable, Identifiable {
    case hips, knees, ankles, lowerBack, shoulders, other
    var id: String { rawValue }
    var title: String { self == .lowerBack ? "Lower back" : rawValue.capitalized }
    var noun: String { self == .lowerBack ? "lower-back" : String(rawValue.dropLast(rawValue.hasSuffix("s") ? 1 : 0)) }
}
enum FlagWhat: String, CaseIterable, Identifiable {
    case tight, pinch, pain
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
enum FlagWhen: String, CaseIterable, Identifiable {
    case atDepth, wholeRep
    var id: String { rawValue }
    var title: String { self == .atDepth ? "At depth" : "Whole rep" }
}

/// How a set felt: tight, pinch or pain, attached to the set.
@Model
final class SetFlag {
    var date: Date = Date()
    var whereRaw: String = FlagWhere.hips.rawValue
    var whatRaw: String = FlagWhat.tight.rawValue
    var whenRaw: String = FlagWhen.atDepth.rawValue
    /// 1 barely noticed … 5 had to stop.
    var severity: Int = 1
    var sharp: Bool = false
    var exerciseName: String = ""
    var weight: Double = 0
    var reps: Int = 0
    var set: SetRecord?

    init(date: Date, where w: FlagWhere, what: FlagWhat, when: FlagWhen, severity: Int, sharp: Bool, set: SetRecord?) {
        self.date = date
        whereRaw = w.rawValue
        whatRaw = what.rawValue
        whenRaw = when.rawValue
        self.severity = severity
        self.sharp = sharp
        exerciseName = set?.entry?.exercise?.name ?? ""
        weight = set?.weight ?? 0
        reps = set?.reps ?? 0
    }
    var whereKind: FlagWhere { FlagWhere(rawValue: whereRaw) ?? .other }
    var what: FlagWhat { FlagWhat(rawValue: whatRaw) ?? .tight }
    var when: FlagWhen { FlagWhen(rawValue: whenRaw) ?? .atDepth }
}

enum TightSpot: String, CaseIterable, Identifiable {
    case leftAnkle, rightAnkle, hips, shoulders, hamstrings, nothing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .leftAnkle: "Left ankle"
        case .rightAnkle: "Right ankle"
        case .nothing: "Nothing"
        default: rawValue.capitalized
        }
    }
    var area: MobilityAreaKind? {
        switch self {
        case .leftAnkle, .rightAnkle: .ankles
        case .hips: .hips
        case .shoulders: .shoulders
        case .hamstrings: .hamstrings
        case .nothing: nil
        }
    }
}

// MARK: - Logic

enum Mobility {
    static let warmupEveryDays = 14
    static let cameraEveryDays = 28
    static let clipDays = 90

    // MARK: Values

    static func entries(_ metric: MobilityMetric, _ all: [MobilityEntry]) -> [MobilityEntry] {
        all.filter { $0.metricRaw == metric.rawValue }.sorted { $0.date < $1.date }
    }
    static func latest(_ metric: MobilityMetric, _ all: [MobilityEntry], before: Date = .distantFuture) -> MobilityEntry? {
        entries(metric, all).last { $0.date < before }
    }

    static func num(_ v: Double) -> String { Fmt.num(v.rounded(), maxDecimals: 0) }

    static func valueText(_ e: MobilityEntry, short: Bool = true) -> String {
        let m = e.metric
        switch m {
        case .squatDepth:
            let d = e.value ?? 0
            if short && abs(d) <= 2.5 { return "Near parallel" }
            if abs(d) < 0.5 { return "At parallel" }
            return d > 0 ? "\(num(d)) cm below knee" : "\(num(-d)) cm above knee"
        case .hipShift:
            let d = e.value ?? 0
            return abs(d) < 0.5 ? "Even" : "\(num(abs(d))) cm \(d > 0 ? "right" : "left")"
        case .toeTouch:
            let d = e.value ?? 0
            return d >= 0 ? "+\(num(d)) cm past toes" : "\(num(-d)) cm to toes"
        default:
            if m.bilateral {
                let l = e.left.map(num) ?? "–", r = e.right.map(num) ?? "–"
                return "L \(l) · R \(r)\(m.unit == "°" ? "°" : " cm")"
            }
            return "\(num(e.value ?? 0))\(m.unit == "°" ? "°" : " \(m.unit)")"
        }
    }

    /// Positive = better. Bilateral metrics compare the worst side.
    static func improvement(_ m: MobilityMetric, from a: Double, to b: Double) -> Double {
        let d = m == .hipShift ? abs(a) - abs(b) : b - a
        return m.higherIsBetter || m == .hipShift ? d : -d
    }

    static func changeText(_ m: MobilityMetric, from a: MobilityEntry, to b: MobilityEntry) -> (String, Bool?) {
        if m.bilateral, let al = a.left, let ar = a.right, let bl = b.left, let br = b.right {
            let dl = improvement(m, from: al, to: bl), dr = improvement(m, from: ar, to: br)
            let main = abs(dl) >= abs(dr) ? (dl, "left") : (dr, "right")
            if abs(main.0) < m.noise { return ("Same", nil) }
            return ("\(main.0 > 0 ? "+" : "−")\(num(abs(main.0)))\(m.unit == "°" ? "°" : " cm") \(main.1)", main.0 > 0)
        }
        guard let x = a.score, let y = b.score else { return ("–", nil) }
        let d = improvement(m, from: x, to: y)
        if abs(d) < m.noise { return ("Same", nil) }
        let mag = "\(num(abs(d)))\(m.unit == "°" ? "°" : " cm")"
        switch m {
        case .squatDepth: return ("\(mag) \(d > 0 ? "deeper" : "shallower")", d > 0)
        case .hipShift: return ("\(mag) \(d > 0 ? "less" : "more")", d > 0)
        case .toeTouch, .sitReach: return ("\(d > 0 ? "+" : "−")\(mag)", d > 0)
        default: return ("\(d > 0 ? "+" : "−")\(mag)", d > 0)
        }
    }

    // MARK: Tightness

    /// 0 = at goal, 10 = very tight; +1 when marked tight in the last camera check.
    static func tightness(_ area: MobilityArea, entries all: [MobilityEntry], checks: [MobilityCheck], at date: Date = .distantFuture) -> Int? {
        let m = area.kind.primary
        guard let v = latest(m, all, before: date)?.score else { return nil }
        let goal = area.goal, floor = m.floor
        let span = m.higherIsBetter ? goal - floor : floor - goal
        guard span != 0 else { return nil }
        let raw = m.higherIsBetter ? (goal - v) / span : (v - goal) / span
        var t = Int((raw * 10).rounded())
        if let last = checks.filter({ $0.date < date }).max(by: { $0.date < $1.date }),
           last.tightRaw.compactMap({ TightSpot(rawValue: $0)?.area }).contains(area.kind) { t += 1 }
        return max(0, min(10, t))
    }

    static func sideNote(_ e: MobilityEntry) -> String? {
        guard e.metric.bilateral, let l = e.left, let r = e.right, abs(l - r) >= e.metric.noise * 2 else { return nil }
        let leftWorse = e.metric.higherIsBetter ? l < r : l > r
        return "\(leftWorse ? "left" : "right") is tighter"
    }

    // MARK: Warm-up check

    static func isLegDay(_ w: Workout) -> Bool {
        var exs = w.entries.compactMap(\.exercise)
        if exs.isEmpty { exs = w.routine?.items.compactMap(\.exercise) ?? [] }
        let lower = exs.filter { !$0.isUpperBody }.count
        return !exs.isEmpty && lower * 2 >= exs.count
    }

    /// One area per workout: the most overdue area this workout trains, due every other week.
    static func warmupArea(for w: Workout, areas: [MobilityArea], entries all: [MobilityEntry], now: Date = Date()) -> MobilityArea? {
        guard !w.isPastLog else { return nil }
        let leg = isLegDay(w)
        let cal = Calendar.current
        let minGap = Double(warmupEveryDays - 1) * 86_400
        var best: (MobilityArea, Date)?
        for a in areas where a.kind.isLower == leg {
            if let s = a.lastSkipped, cal.isDate(s, inSameDayAs: now) { continue }
            let last: Date? = latest(a.kind.warmup, all)?.date
            if let last, now.timeIntervalSince(last) < minGap || cal.isDate(last, inSameDayAs: now) { continue }
            let key = last ?? .distantPast
            if best == nil || key < best!.1 { best = (a, key) }
        }
        return best?.0
    }

    // MARK: Camera check

    static func lastCheck(_ checks: [MobilityCheck]) -> MobilityCheck? { checks.max { $0.date < $1.date } }
    static func cameraDueDate(_ checks: [MobilityCheck]) -> Date? {
        lastCheck(checks).flatMap { Calendar.current.date(byAdding: .day, value: cameraEveryDays, to: $0.date) }
    }
    static func cameraDue(_ checks: [MobilityCheck], now: Date = Date()) -> Bool { (cameraDueDate(checks) ?? .distantPast) <= now }
    /// After two skips the reminder moves to the start of the next leg day instead of a notification.
    static var cameraMovedToLegDay: Bool { AppSettings.shared.mobilityCameraSkips >= 2 }

    static let cameraNotificationID = "mobility-camera-check"
    static func scheduleCameraReminder(_ checks: [MobilityCheck]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [cameraNotificationID])
        guard !cameraMovedToLegDay, let due = cameraDueDate(checks), due > Date() else { return }
        center.getNotificationSettings { s in
            guard [.authorized, .provisional, .ephemeral].contains(s.authorizationStatus) else { return }
            let c = UNMutableNotificationContent()
            c.title = "Mobility camera check"
            c.body = "30 seconds: 3 squats, 2 arm raises and a toe touch, phone on the floor."
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: due)
            comps.hour = 18
            center.add(UNNotificationRequest(identifier: cameraNotificationID, content: c,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }

    // MARK: Weekly work

    struct Week { let days: Int; let goal: Int; let minutes: Double; let streak: Int }

    static func activityDays(drills: [MobilityDrill], entries all: [MobilityEntry], checks: [MobilityCheck]) -> [(Date, Double)] {
        var out: [(Date, Double)] = []
        for d in drills { for c in d.completions { out.append((c, d.minutes)) } }
        for e in all where e.metric.source == .warmup { out.append((e.date, 0.2)) }
        for c in checks { out.append((c.date, 0.5)) }
        return out
    }

    static func week(drills: [MobilityDrill], entries all: [MobilityEntry], checks: [MobilityCheck], goal: Int, now: Date = Date()) -> Week {
        let acts = activityDays(drills: drills, entries: all, checks: checks)
        let cal = Calendar.mondayFirst
        func days(_ start: Date) -> Int {
            let end = cal.date(byAdding: .day, value: 7, to: start)!
            return Set(acts.filter { $0.0 >= start && $0.0 < end }.map { cal.startOfDay(for: $0.0) }).count
        }
        let start = Analytics.weekStart(now)
        let end = cal.date(byAdding: .day, value: 7, to: start)!
        let minutes = acts.filter { $0.0 >= start && $0.0 < end }.reduce(0) { $0 + $1.1 }
        var streak = days(start) >= goal ? 1 : 0
        var w = cal.date(byAdding: .day, value: -7, to: start)!
        while days(w) >= goal { streak += 1; w = cal.date(byAdding: .day, value: -7, to: w)! }
        return Week(days: days(start), goal: goal, minutes: minutes, streak: streak)
    }

    static func doneThisWeek(_ d: MobilityDrill, now: Date = Date()) -> Int {
        let start = Analytics.weekStart(now)
        return d.completions.filter { $0 >= start }.count
    }

    // MARK: Flags

    static func recent(_ flags: [SetFlag], days: Int = 14, now: Date = Date()) -> [SetFlag] {
        flags.filter { $0.date > now.addingTimeInterval(-Double(days) * 86_400) && $0.date <= now }
    }

    static func flagLabel(where w: FlagWhere, what: FlagWhat, when: FlagWhen) -> String {
        "\(w.title.prefix(1).uppercased() + w.noun.dropFirst()) \(what.rawValue)\(when == .atDepth ? " at depth" : " through the rep")"
    }

    /// The most frequent kind of flag in the last two weeks.
    static func topFlag(_ flags: [SetFlag], now: Date = Date()) -> (text: String, count: Int, exercise: String?)? {
        let groups = Dictionary(grouping: recent(flags, now: now)) { "\($0.whereRaw)|\($0.whatRaw)|\($0.whenRaw)" }
        guard let top = groups.values.max(by: { $0.count < $1.count }), let f = top.first else { return nil }
        let names = Set(top.map(\.exerciseName))
        var text = flagLabel(where: f.whereKind, what: f.what, when: f.when)
        if names.count == 1, let n = names.first, !n.isEmpty, f.when == .atDepth { text = "\(f.whereKind.noun.capitalized) \(f.what.rawValue) at \(n.lowercased().replacingOccurrences(of: "back ", with: "")) depth" }
        return (text, top.count, names.count == 1 ? names.first : nil)
    }

    /// Physio nudge: sharp pain, or 3+ flags in one spot in two weeks. Never a diagnosis.
    static func physioAdvice(_ flags: [SetFlag], where w: FlagWhere, now: Date = Date()) -> String? {
        let spot = recent(flags, now: now).filter { $0.whereKind == w }
        if spot.contains(where: \.sharp) {
            return "Sharp \(w.noun) pain is worth getting checked by a physio before you load it again."
        }
        guard spot.count >= 3 else { return nil }
        let ordinals = ["", "First", "Second", "Third", "Fourth", "Fifth", "Sixth"]
        let n = spot.count < ordinals.count ? ordinals[spot.count] : "\(spot.count)th"
        let what = Set(spot.map(\.whatRaw)).count == 1 ? spot[0].what.rawValue : "flag"
        let names = Set(spot.map(\.exerciseName)).filter { !$0.isEmpty }
        var s = "\(n) \(w.noun) \(what)"
        if names.count == 1, let name = names.first {
            s += " on \(name.lowercased().replacingOccurrences(of: "back ", with: ""))s"
        }
        s += " in 2 weeks"
        if names.count == 1, let lo = spot.map(\.weight).filter({ $0 > 0 }).min(), spot.allSatisfy({ $0.weight > 0 }) {
            s += spot.allSatisfy({ $0.weight == lo }) ? ", all at \(Fmt.wu(lo))" : ", all at \(Fmt.wu(lo)) or more"
        }
        return s + ". If it turns sharp or lingers after training, it's worth getting checked by a physio."
    }

    static func flagsPerWeek(_ flags: [SetFlag], where w: FlagWhere, weeksEnding end: Date, weeks: Int = 4) -> Double {
        let start = end.addingTimeInterval(-Double(weeks * 7) * 86_400)
        return Double(flags.filter { $0.whereKind == w && $0.date > start && $0.date <= end }.count) / Double(weeks)
    }

    // MARK: Clips

    static var clipDirectory: URL {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sampleData") { base = FileManager.default.temporaryDirectory }
        #endif
        let dir = base.appendingPathComponent("MobilityClips", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var u = dir
            var v = URLResourceValues(); v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
        }
        return dir
    }

    /// Kept clips stay on this iPhone for 90 days.
    @MainActor
    static func pruneClips(_ context: ModelContext, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(clipDays) * 86_400)
        for c in (try? context.fetch(FetchDescriptor<MobilityCheck>())) ?? [] where c.clipFile != nil && c.date < cutoff {
            try? FileManager.default.removeItem(at: clipDirectory.appendingPathComponent(c.clipFile!))
            c.clipFile = nil
        }
        try? context.save()
    }
}
