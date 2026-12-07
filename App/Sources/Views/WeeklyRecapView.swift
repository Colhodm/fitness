import SwiftData
import SwiftUI

enum RecapFmt {
    static func volume(_ pounds: Double) -> String {
        let v = Units.display(pounds)
        return v >= 10_000 ? "\(Fmt.fixed(v / 1000, 1))k" : Fmt.num(v, maxDecimals: 0)
    }
}

struct WeeklyRecapView: View {
    @EnvironmentObject var health: HealthStore
    @EnvironmentObject var router: Router
    @ObservedObject private var settings = AppSettings.shared
    @Query(sort: \Workout.startedAt) private var workouts: [Workout]
    @Query private var exercises: [Exercise]
    @State private var week: Date?

    var body: some View {
        let latest = WeeklyRecaps.latestWeek()
        let start = week ?? latest
        let data = StatsData(workouts: workouts, weights: health.weights)
        let r = WeeklyRecaps.build(week: start, workouts: workouts, exercises: exercises, health: health, data: data)
        let past = WeeklyRecaps.history(latest: latest, workouts: workouts, health: health)
        Screen {
            VStack(alignment: .leading, spacing: 4) {
                Text("Weekly recap").font(.system(size: 34, weight: .bold))
                Text(Fmt.weekRange(start)).font(.system(size: 15)).foregroundStyle(Palette.secondary)
            }
            if r.isEmpty {
                NoticeCard(icon: "calendar", tint: Palette.orange, title: "Nothing logged this week",
                           message: "Workouts and runs from Monday to Sunday show up here, with one suggestion for the week after.")
            } else {
                suggestionCard(r)
                liftingCard(r)
                if r.runs > 0 || r.runGoal > 0 { runningCard(r) }
                if r.weightChange != nil || r.leanChange != nil { bodyCard(r) }
                if !r.levelUps.isEmpty || !r.forecasts.isEmpty { strengthCard(r) }
                MuscleMapCard(data: data, compact: true, fixedWeek: start)
            }
            if !past.isEmpty { historyCard(past, selected: start) }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func suggestionCard(_ r: WeeklyRecap) -> some View {
        Card {
            Label("Next week", systemImage: "arrow.forward.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.orange)
            Text(r.suggestion).font(.system(size: 17, weight: .semibold)).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func liftingCard(_ r: WeeklyRecap) -> some View {
        Card {
            CardTitle(title: "Lifting", trailing: "\(r.prs.count) PR\(r.prs.count == 1 ? "" : "s")")
            HStack(spacing: 10) {
                stat("Sessions", "\(r.sessions)", "/ \(r.goal)", r.sessions >= r.goal ? Palette.orange : .white)
                stat("Volume", RecapFmt.volume(r.volume), Units.unitLabel, .white)
                if r.prevVolume > 0 {
                    let pct = (r.volume - r.prevVolume) / r.prevVolume * 100
                    stat("vs last week", "\(Fmt.signed(pct, decimals: 0))%", "", pct >= 0 ? Palette.orange : Palette.cyan)
                }
            }
            .padding(.top, 12)
            ProgressView(value: min(1, Double(r.sessions) / Double(max(1, r.goal)))).tint(Palette.orange).padding(.top, 12)
            if !r.prs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(r.prs.prefix(6).enumerated()), id: \.element.id) { i, pr in
                        if i > 0 { RowDivider() }
                        HStack {
                            Image(systemName: "trophy.fill").foregroundStyle(Palette.yellow).font(.system(size: 13))
                            Text(pr.exerciseName).font(.system(size: 15))
                            Spacer()
                            Text(pr.value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func runningCard(_ r: WeeklyRecap) -> some View {
        Card {
            CardTitle(title: "Running", trailing: "\(r.runs) run\(r.runs == 1 ? "" : "s")")
            HStack(spacing: 10) {
                stat("Distance", Fmt.fixed(r.runDistance, 1), r.runGoal > 0 ? "/ \(Fmt.num(r.runGoal)) \(Units.runLabel)" : Units.runLabel, r.runGoal > 0 && r.runDistance >= r.runGoal ? Palette.cyan : .white)
                stat("Time", Fmt.duration(r.runTime), "", .white)
            }
            .padding(.top, 12)
            if r.runGoal > 0 { ProgressView(value: min(1, r.runDistance / r.runGoal)).tint(Palette.cyan).padding(.top, 12) }
        }
    }

    private func bodyCard(_ r: WeeklyRecap) -> some View {
        Card {
            CardTitle(title: "Body", trailing: r.weightEnd.map { "Trend \(Fmt.wu($0))" })
            HStack(spacing: 10) {
                if let w = r.weightChange { stat("Trend weight", Fmt.signedW(w), Units.unitLabel, .white) }
                if let l = r.leanChange { stat("Lean mass", Fmt.signedW(l), Units.unitLabel, l >= 0 ? Palette.cyan : .white) }
            }
            .padding(.top, 12)
        }
    }

    private func strengthCard(_ r: WeeklyRecap) -> some View {
        Card {
            CardTitle(title: "Strength")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(r.levelUps, id: \.self) { u in
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.circle.fill").foregroundStyle(Palette.orange)
                        Text("\(u.lift) reached ").font(.system(size: 15)) + Text(u.level.title).font(.system(size: 15, weight: .semibold))
                    }
                }
                ForEach(r.forecasts, id: \.self) { f in
                    HStack(spacing: 8) {
                        Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Palette.cyan)
                        Text(f.lift).font(.system(size: 15))
                        Spacer()
                        Text(f.text).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    private func historyCard(_ weeks: [Date], selected: Date) -> some View {
        Card {
            CardTitle(title: "Past weeks")
            VStack(spacing: 0) {
                ForEach(Array(weeks.enumerated()), id: \.element) { i, w in
                    if i > 0 { RowDivider() }
                    let n = Analytics.workouts(workouts, inWeekOf: w).count
                    let dist = health.runs.filter { $0.start >= w && $0.start < Calendar.mondayFirst.date(byAdding: .day, value: 7, to: w)! }
                        .reduce(0) { $0 + Units.runDisplay($1.meters) }
                    Button { week = w } label: {
                        HStack {
                            Text(Fmt.weekRange(w)).font(.system(size: 15, weight: w == selected ? .semibold : .regular))
                            Spacer()
                            Text("\(n) lift\(n == 1 ? "" : "s") · \(Fmt.fixed(dist, 1)) \(Units.runLabel)").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                            Image(systemName: w == selected ? "checkmark" : "chevron.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(w == selected ? Palette.orange : Palette.tertiary)
                        }
                        .padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
    }

    private func stat(_ label: String, _ value: String, _ unit: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(Palette.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit().foregroundStyle(color)
                if !unit.isEmpty { Text(unit).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Palette.field, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Dismissable Today card for the latest recap.
struct WeeklyRecapCard: View {
    let recap: WeeklyRecap
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text("Your week in review").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(Fmt.weekRange(recap.start)).font(.system(size: 13)).foregroundStyle(Palette.secondary)
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.secondary)
                        .frame(width: 26, height: 26).background(Palette.fieldHigh, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Dismiss recap")
            }
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 18) {
                        mini("\(recap.sessions)/\(recap.goal)", "sessions")
                        mini(RecapFmt.volume(recap.volume), "\(Units.unitLabel) volume")
                        mini(Fmt.fixed(recap.runDistance, 1), Units.runLabel)
                        mini("\(recap.prs.count)", recap.prs.count == 1 ? "PR" : "PRs")
                    }
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "arrow.forward.circle.fill").foregroundStyle(Palette.orange)
                        Text(recap.suggestion).font(.system(size: 15)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.tertiary)
                    }
                }
                .padding(.top, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func mini(_ v: String, _ l: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.system(size: 20, weight: .bold)).monospacedDigit()
            Text(l).font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
    }
}
