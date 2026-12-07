import Charts
import SwiftData
import SwiftUI

// MARK: - Shared bits

struct MobilityChip: View {
    let title: String
    let selected: Bool
    var tint: Color = Palette.green
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .black : .white)
                .padding(.horizontal, 14).frame(height: 34)
                .background(selected ? tint : Palette.fieldHigh, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct TightnessBadge: View {
    let value: Int
    var body: some View {
        Text("\(value)/10").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            .foregroundStyle(value >= 4 ? Palette.yellow : Palette.secondary)
            .padding(.horizontal, 6).frame(height: 22)
            .background(value >= 4 ? Palette.yellow.opacity(0.18) : Palette.fieldHigh, in: RoundedRectangle(cornerRadius: 6))
    }
}

private func caption(_ t: String) -> some View {
    Text(t.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.secondary)
}

// MARK: - Mobility home (Body → Mobility)

struct MobilityHome: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject var router: Router
    @ObservedObject private var settings = AppSettings.shared
    @Query(sort: \MobilityArea.order) private var areas: [MobilityArea]
    @Query(sort: \MobilityEntry.date) private var entries: [MobilityEntry]
    @Query(sort: \MobilityCheck.date) private var checks: [MobilityCheck]
    @Query private var drills: [MobilityDrill]
    @Query(sort: \SetFlag.date) private var flags: [SetFlag]
    @State private var adding = false
    @State private var checking = false
    @State private var comparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            cameraCard
            areasCard
            HStack(alignment: .top, spacing: 12) { weekCard; flagsCard }
            if let advice = FlagWhere.allCases.lazy.compactMap({ Mobility.physioAdvice(flags, where: $0) }).first {
                PhysioBanner(text: advice)
            }
        }
        .sheet(isPresented: $adding) { AddAreaSheet(existing: Set(areas.map(\.kind)), nextOrder: (areas.map(\.order).max() ?? -1) + 1) }
        .fullScreenCover(isPresented: $checking) { CameraCheckView() }
        .sheet(isPresented: $comparing) { ClipCompareView(checks: checks.filter { $0.clipFile != nil }) }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-cameraCheck") || ProcessInfo.processInfo.arguments.contains("-cameraSetup") || ProcessInfo.processInfo.arguments.contains("-cameraResults") { checking = true }
        }
        #endif
    }

    // MARK: Camera check
    private var cameraCard: some View {
        let last = Mobility.lastCheck(checks)
        let due = Mobility.cameraDue(checks)
        let clips = checks.filter { $0.clipFile != nil }.count
        return Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(last == nil ? "First camera check" : due ? "Camera check due" : "Camera check")
                        .font(.system(size: 17, weight: .semibold))
                    Text(subtitle(last: last, due: due)).font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                Spacer()
                Button { checking = true } label: {
                    Text("Start").font(.system(size: 15, weight: .semibold)).foregroundStyle(due ? .black : .white)
                        .padding(.horizontal, 20).frame(height: 36)
                        .background(due ? Palette.green : Palette.fieldHigh, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if due && last != nil {
                HStack {
                    if Mobility.cameraMovedToLegDay {
                        Text("Skipped twice: it'll come up at the start of your next leg day.")
                    } else {
                        Button("Not now") { settings.mobilityCameraSkips += 1; Mobility.scheduleCameraReminder(checks) }
                            .foregroundStyle(Palette.green)
                    }
                    Spacer()
                }
                .font(.system(size: 13)).foregroundStyle(Palette.secondary).padding(.top, 10)
            }
            if clips >= 2 {
                Button { comparing = true } label: {
                    Label("Compare form side by side", systemImage: "rectangle.split.2x1").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Palette.green)
                }
                .buttonStyle(.plain).padding(.top, 10)
            }
        }
    }

    private func subtitle(last: MobilityCheck?, due: Bool) -> String {
        guard let last else { return "3 moves · about 30 s · phone on the floor" }
        if due { return "3 moves · about 30 s · last one \(Fmt.date(last.date, "MMM d"))" }
        return "Next one \(Fmt.date(Mobility.cameraDueDate(checks) ?? Date(), "MMM d")) · last \(Fmt.date(last.date, "MMM d"))"
    }

    // MARK: Problem areas
    private var areasCard: some View {
        Card {
            HStack {
                Text("Your problem areas").font(.system(size: 17, weight: .semibold))
                Spacer()
                if !areas.isEmpty { Text("vs 3 months ago").font(.system(size: 13)).foregroundStyle(Palette.secondary) }
            }
            if areas.isEmpty {
                Text("Add the areas that hold back your lifts. Each one gets a 10-second check in your warm-up every other week.")
                    .font(.system(size: 15)).foregroundStyle(Palette.secondary).padding(.top, 8)
            }
            VStack(spacing: 0) {
                ForEach(Array(areas.enumerated()), id: \.element.persistentModelID) { i, a in
                    if i > 0 { RowDivider() }
                    Button { router.push(.mobilityArea(a.persistentModelID)) } label: { row(a) }.buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
            if areas.count < MobilityAreaKind.allCases.count {
                Button { adding = true } label: {
                    Text("+ Add a problem area").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.green)
                }
                .buttonStyle(.plain).padding(.top, 10)
            }
        }
    }

    private func row(_ a: MobilityArea) -> some View {
        let m = a.kind.primary
        let now = Mobility.latest(m, entries)
        let then = Mobility.latest(m, entries, before: Date().addingTimeInterval(-90 * 86_400))
            ?? Mobility.entries(m, entries).first.flatMap { $0.date < Date().addingTimeInterval(-14 * 86_400) && $0 !== now ? $0 : nil }
        let change = now.flatMap { n in then.map { Mobility.changeText(m, from: $0, to: n) } }
        let sub = m.source == .warmup
            ? "Warm-up check\(now.flatMap(Mobility.sideNote).map { " · \($0)" } ?? "")"
            : "Camera: \(m.title.lowercased())"
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(a.kind.title).font(.system(size: 17, weight: .semibold))
                Text(sub).font(.system(size: 13)).foregroundStyle(Palette.secondary).lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(now.map { Mobility.valueText($0) } ?? "No reading yet").font(.system(size: 15, weight: .semibold)).monospacedDigit()
                if let change { Text(change.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(change.1 == true ? Palette.green : Palette.secondary) }
            }
            if let t = Mobility.tightness(a, entries: entries, checks: checks) { TightnessBadge(value: t) }
        }
        .padding(.vertical, 10).contentShape(Rectangle())
    }

    // MARK: Week + flags
    private var weekCard: some View {
        let w = Mobility.week(drills: drills, entries: entries, checks: checks, goal: settings.mobilityWeeklyGoal)
        return Card(padding: 14) {
            Text("Mobility work this week").font(.system(size: 13)).foregroundStyle(Palette.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(w.days)").font(.system(size: 28, weight: .bold)).monospacedDigit()
                Text("of \(w.goal)").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.secondary)
            }
            .padding(.top, 4)
            ProgressView(value: min(1, Double(w.days) / Double(max(1, w.goal)))).tint(Palette.green).padding(.vertical, 6)
            Text("\(Int(w.minutes.rounded())) min\(w.streak > 1 ? " · \(w.streak)-week streak" : "")").font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var flagsCard: some View {
        let top = Mobility.topFlag(flags)
        return Card(padding: 14) {
            Text("Flagged in workouts").font(.system(size: 13)).foregroundStyle(Palette.secondary)
            if let top {
                Text(top.text).font(.system(size: 15, weight: .semibold)).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                Text("\(top.count == 1 ? "Once" : "\(top.count) times") in 2 weeks").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.yellow).padding(.top, 4)
            } else {
                Text("Nothing in 2 weeks").font(.system(size: 15, weight: .semibold)).padding(.top, 4)
                Text("Long-press a set to flag how it felt").font(.system(size: 12)).foregroundStyle(Palette.secondary).padding(.top, 4)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct PhysioBanner: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.yellow)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Area detail

struct MobilityAreaView: View {
    @Bindable var area: MobilityArea
    @Environment(\.modelContext) private var context
    @Query(sort: \MobilityEntry.date) private var entries: [MobilityEntry]
    @Query(sort: \MobilityCheck.date) private var checks: [MobilityCheck]
    @Query(sort: \SetFlag.date) private var flags: [SetFlag]
    @State private var editing = false
    @State private var addingDrill = false

    var body: some View {
        let m = area.kind.primary
        let series = Mobility.entries(m, entries).filter { $0.date > Date().addingTimeInterval(-120 * 86_400) }
        Screen {
            VStack(alignment: .leading, spacing: 4) {
                Text(area.kind.title).font(.system(size: 34, weight: .bold))
                Text(m.source == .warmup ? "\(m.title) test · every 2 weeks" : "Camera: \(m.title.lowercased()) · monthly")
                    .font(.system(size: 15)).foregroundStyle(Palette.secondary)
            }
            chartCard(m, series)
            HStack(alignment: .top, spacing: 12) { tightnessCard; flagCard }
            drillsCard
            readingsCard
            if let advice = Mobility.physioAdvice(flags, where: area.kind.flagWhere) { PhysioBanner(text: advice) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Edit") { editing = true }.tint(Palette.green) } }
        .sheet(isPresented: $editing) { EditAreaSheet(area: area) }
        .sheet(isPresented: $addingDrill) { AddDrillSheet(area: area) }
    }

    private func headline(_ m: MobilityMetric, _ s: [MobilityEntry]) -> (String, String?) {
        guard let first = s.first, let last = s.last, s.count >= 2 else { return (s.isEmpty ? "No readings yet" : "First reading saved", nil) }
        if m.bilateral, let fl = first.left, let fr = first.right, let ll = last.left, let lr = last.right {
            let g0 = abs(fl - fr), g1 = abs(ll - lr)
            let weak = (m.higherIsBetter ? ll < lr : ll > lr) ? "Left" : "Right"
            let other = weak == "Left" ? "right" : "left"
            let detail = "Gap to the \(other) side: \(Mobility.num(g0)) \(m.unit) in \(Fmt.date(first.date, "MMM")), \(Mobility.num(g1)) \(m.unit) now"
            if g1 < g0 - m.noise { return ("\(weak) is catching up", detail) }
            if g1 > g0 + m.noise { return ("\(weak) is falling behind", detail) }
        }
        guard let a = first.score, let b = last.score else { return ("Holding steady", nil) }
        let d = Mobility.improvement(m, from: a, to: b)
        let since = "Since \(Fmt.date(first.date, "MMM d")): \(Mobility.changeText(m, from: first, to: last).0)"
        return (abs(d) < m.noise ? "Holding steady" : d > 0 ? "Loosening up" : "Getting tighter", since)
    }

    private func chartCard(_ m: MobilityMetric, _ s: [MobilityEntry]) -> some View {
        let h = headline(m, s)
        var pts: [(Date, Double, String)] = []
        for e in s {
            if m.bilateral {
                if let l = e.left { pts.append((e.date, l, "L")) }
                if let r = e.right { pts.append((e.date, r, "R")) }
            } else if let v = e.value { pts.append((e.date, v, "")) }
        }
        let vals = pts.map(\.1) + [area.goal]
        let lo = (vals.min() ?? 0) - 2, hi = (vals.max() ?? 1) + 2
        return Card {
            Text(h.0).font(.system(size: 17, weight: .semibold))
            if let d = h.1 { Text(d).font(.system(size: 13)).foregroundStyle(Palette.secondary) }
            if pts.isEmpty {
                Text(m.source == .warmup ? "Log it in the warm-up check on your next \(area.kind.isLower ? "leg" : "upper-body") day."
                     : "Do a camera check to get your first reading.")
                    .font(.system(size: 15)).foregroundStyle(Palette.secondary).padding(.top, 10)
            } else {
                Chart {
                    RuleMark(y: .value("Goal", area.goal)).foregroundStyle(Palette.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("Goal \(Mobility.num(area.goal)) \(m.unit)").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                        }
                    ForEach(Array(pts.enumerated()), id: \.offset) { _, p in
                        LineMark(x: .value("Date", p.0), y: .value("Value", p.1), series: .value("Side", p.2))
                            .foregroundStyle(p.2 == "R" ? Palette.secondary : Palette.green).lineStyle(StrokeStyle(lineWidth: 2.5))
                        PointMark(x: .value("Date", p.0), y: .value("Value", p.1))
                            .foregroundStyle(p.2 == "R" ? Palette.secondary : Palette.green).symbolSize(p.2 == "R" ? 0 : 24)
                    }
                    ForEach(["L", "R", ""], id: \.self) { side in
                        if let last = pts.last(where: { $0.2 == side }), m.bilateral {
                            PointMark(x: .value("Date", last.0), y: .value("Value", last.1)).symbolSize(0)
                                .annotation(position: .trailing, spacing: 4) {
                                    Text("\(side) \(Mobility.num(last.1))").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(side == "R" ? Palette.secondary : Palette.green)
                                }
                        }
                    }
                }
                .chartYScale(domain: lo...hi)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { AxisGridLine().foregroundStyle(Palette.separator); AxisValueLabel() } }
                .frame(height: 170).padding(.top, 12).padding(.trailing, 24)
            }
        }
    }

    private var tightnessCard: some View {
        let now = Mobility.tightness(area, entries: entries, checks: checks)
        let past = Date().addingTimeInterval(-90 * 86_400)
        let then = Mobility.tightness(area, entries: entries, checks: checks, at: past)
        return Card(padding: 14) {
            Text("Tightness").font(.system(size: 13)).foregroundStyle(Palette.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(now.map(String.init) ?? "–").font(.system(size: 28, weight: .bold)).monospacedDigit()
                Text("/10").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.secondary)
            }
            if let now, let then, then != now {
                Text("\(now < then ? "down" : "up") from \(then) in \(Fmt.date(past, "MMM"))").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(now < then ? Palette.green : Palette.yellow)
            } else {
                Text("0 = at your goal").font(.system(size: 12)).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var flagCard: some View {
        let w = area.kind.flagWhere
        let now = Mobility.flagsPerWeek(flags, where: w, weeksEnding: Date())
        let pastEnd = Date().addingTimeInterval(-60 * 86_400)
        let then = Mobility.flagsPerWeek(flags, where: w, weeksEnding: pastEnd)
        let names = Dictionary(grouping: flags.filter { $0.whereKind == w }, by: \.exerciseName).max { $0.value.count < $1.value.count }?.key
        return Card(padding: 14) {
            Text(names.map { "Flags on \($0.lowercased().replacingOccurrences(of: "back ", with: ""))s" } ?? "Flags · \(w.title.lowercased())")
                .font(.system(size: 13)).foregroundStyle(Palette.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Fmt.num(now, maxDecimals: 1)).font(.system(size: 28, weight: .bold)).monospacedDigit()
                Text("a week").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.secondary)
            }
            if then > 0 && abs(then - now) >= 0.25 {
                Text("\(now < then ? "down" : "up") from \(Fmt.num(then, maxDecimals: 1)) in \(Fmt.date(pastEnd, "MMM"))")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(now < then ? Palette.green : Palette.yellow)
            } else {
                Text("last 4 weeks").font(.system(size: 12)).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var drillsCard: some View {
        Card {
            HStack {
                Text("Your drills").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("This week").font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(area.sortedDrills.enumerated()), id: \.element.persistentModelID) { i, d in
                    if i > 0 { RowDivider() }
                    drillRow(d)
                }
            }
            .padding(.top, 4)
            Button { addingDrill = true } label: {
                Text("+ Add a drill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.green)
            }
            .buttonStyle(.plain).padding(.top, 10)
        }
    }

    private func drillRow(_ d: MobilityDrill) -> some View {
        let doneToday = d.completions.contains { Calendar.current.isDateInToday($0) }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.system(size: 15, weight: .semibold))
                Text(d.detail).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Text("\(Mobility.doneThisWeek(d)) of 4").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.green).monospacedDigit()
            Button {
                if doneToday { d.completions.removeAll { Calendar.current.isDateInToday($0) } } else { d.completions.append(Date()) }
                try? context.save()
            } label: {
                Image(systemName: doneToday ? "checkmark.circle.fill" : "circle").font(.system(size: 22))
                    .foregroundStyle(doneToday ? Palette.green : Palette.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(doneToday ? "Done today" : "Mark done today")
        }
        .padding(.vertical, 10)
        .contextMenu {
            Button("Delete drill", systemImage: "trash", role: .destructive) { context.delete(d); try? context.save() }
        }
    }

    private var readingsCard: some View {
        let mine = entries.filter { [area.kind.warmup, area.kind.primary].contains($0.metric) || $0.metric.areaLabel == area.kind.title }
            .sorted { $0.date > $1.date }.prefix(6)
        return Card {
            Text("Recent readings").font(.system(size: 17, weight: .semibold))
            if mine.isEmpty { Text("None yet").font(.system(size: 15)).foregroundStyle(Palette.secondary).padding(.top, 8) }
            VStack(spacing: 0) {
                ForEach(Array(mine.enumerated()), id: \.element.persistentModelID) { i, e in
                    if i > 0 { RowDivider() }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.metric.title).font(.system(size: 15))
                            Text("\(Fmt.date(e.date, "MMM d")) · \(e.metric.source == .camera ? "camera" : "warm-up check")")
                                .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Text(Mobility.valueText(e, short: false)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - Sheets

struct AddAreaSheet: View {
    let existing: Set<MobilityAreaKind>
    let nextOrder: Int
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(MobilityAreaKind.allCases.filter { !existing.contains($0) }) { k in
                    Button {
                        let a = MobilityArea(kind: k, order: nextOrder)
                        context.insert(a)
                        for (i, d) in k.defaultDrills.enumerated() {
                            let drill = MobilityDrill(name: d.0, detail: d.1, minutes: d.2, order: i)
                            context.insert(drill); drill.area = a
                        }
                        try? context.save()
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.title).foregroundStyle(.white)
                            Text("Warm-up: \(k.warmup.title.lowercased()) on \(k.isLower ? "leg" : "upper-body") days · camera: \(k.primary == k.warmup ? MobilityMetric.ankleBend.title.lowercased() : k.primary.title.lowercased())")
                                .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle("Add a problem area").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.tint(Palette.green) } }
        }
        .preferredColorScheme(.dark)
    }
}

struct EditAreaSheet: View {
    @Bindable var area: MobilityArea
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var router: Router
    var body: some View {
        let m = area.kind.primary
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $area.goal, in: -30...200, step: m.unit == "°" ? 5 : 1) {
                        HStack { Text("Goal"); Spacer(); Text("\(Mobility.num(area.goal)) \(m.unit)").foregroundStyle(Palette.secondary) }
                    }
                } footer: { Text("\(m.title): \(m.how.lowercased()). Tightness 0/10 means you're at this goal.") }
                Section {
                    Button("Remove \(area.kind.title.lowercased())", role: .destructive) {
                        context.delete(area); try? context.save(); dismiss(); router.pop()
                    }
                } footer: { Text("Your past readings stay saved.") }
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle(area.kind.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { try? context.save(); dismiss() }.tint(Palette.green) } }
        }
        .preferredColorScheme(.dark)
    }
}

struct AddDrillSheet: View {
    let area: MobilityArea
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var detail = ""
    @State private var minutes = 3.0
    var body: some View {
        NavigationStack {
            Form {
                TextField("Drill name", text: $name)
                TextField("Sets and reps, e.g. 2 × 10 each side", text: $detail)
                Stepper("About \(Int(minutes)) min", value: $minutes, in: 1...30)
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle("Add a drill").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.tint(Palette.green) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let d = MobilityDrill(name: name.trimmingCharacters(in: .whitespaces), detail: detail, minutes: minutes,
                                              order: (area.drills.map(\.order).max() ?? -1) + 1)
                        context.insert(d); d.area = area
                        try? context.save(); dismiss()
                    }
                    .tint(Palette.green).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Warm-up check (top of an active workout)

struct WarmupCheckSlot: View {
    let workout: Workout
    @Environment(\.modelContext) private var context
    @ObservedObject private var settings = AppSettings.shared
    @Query(sort: \MobilityArea.order) private var areas: [MobilityArea]
    @Query(sort: \MobilityEntry.date) private var entries: [MobilityEntry]
    @Query(sort: \MobilityCheck.date) private var checks: [MobilityCheck]
    @State private var hidden = false
    @State private var camera = false

    var body: some View {
        Group {
            if hidden || workout.isPastLog {
                EmptyView()
            } else if Mobility.cameraMovedToLegDay, Mobility.cameraDue(checks), Mobility.isLegDay(workout), !areas.isEmpty {
                cameraCard
            } else if let a = Mobility.warmupArea(for: workout, areas: areas, entries: entries) {
                WarmupCheckCard(area: a, last: Mobility.latest(a.kind.warmup, entries)) { l, r in
                    context.insert(MobilityEntry(date: Date(), metric: a.kind.warmup, left: l, right: r))
                    try? context.save()
                    withAnimation { hidden = true }
                } onSkip: {
                    a.lastSkipped = Date(); try? context.save()
                    withAnimation { hidden = true }
                }
                .id(a.persistentModelID)
            }
        }
        .fullScreenCover(isPresented: $camera, onDismiss: { if !Mobility.cameraDue(checks) { hidden = true } }) { CameraCheckView() }
    }

    private var cameraCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CAMERA CHECK · 30 SECONDS").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.green)
            Text("Monthly mobility check").font(.system(size: 17, weight: .bold))
            Text("Skipped twice, so it's here instead of a notification: 3 squats, 2 arm raises and a toe touch before your first set.")
                .font(.system(size: 13)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { withAnimation { hidden = true } } label: { pill("Not today", fill: Palette.fieldHigh, fg: .white) }
                Button { camera = true } label: { pill("Start", fill: Palette.green, fg: .black) }
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.green, lineWidth: 1.5))
    }
}

private func pill(_ t: String, fill: Color, fg: Color) -> some View {
    Text(t).font(.system(size: 15, weight: .semibold)).foregroundStyle(fg)
        .frame(maxWidth: .infinity).frame(height: 42).background(fill, in: RoundedRectangle(cornerRadius: 10))
}

struct WarmupCheckCard: View {
    let area: MobilityArea
    let last: MobilityEntry?
    let onLog: (Double, Double) -> Void
    let onSkip: () -> Void
    @State private var left: Double
    @State private var right: Double

    init(area: MobilityArea, last: MobilityEntry?, onLog: @escaping (Double, Double) -> Void, onSkip: @escaping () -> Void) {
        self.area = area; self.last = last; self.onLog = onLog; self.onSkip = onSkip
        let g = area.kind.warmup.goal
        _left = State(initialValue: last?.left ?? (area.kind.warmup.higherIsBetter ? g / 2 : g + 10))
        _right = State(initialValue: last?.right ?? (area.kind.warmup.higherIsBetter ? g / 2 : g + 10))
    }

    var body: some View {
        let m = area.kind.warmup
        VStack(alignment: .leading, spacing: 0) {
            Text("WARM-UP CHECK · 10 SECONDS").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.green)
            Text("\(area.kind.title): \(m.title.lowercased())").font(.system(size: 17, weight: .bold)).padding(.top, 4)
            Text(last.map { "Filled in from \(Fmt.date($0.date, "MMM d")) · change only what moved" } ?? "\(m.how) · measure each side")
                .font(.system(size: 13)).foregroundStyle(Palette.secondary).padding(.top, 2)
            stepper("Left", $left, last?.left).padding(.top, 12)
            stepper("Right", $right, last?.right).padding(.top, 8)
            HStack(spacing: 8) {
                Button(action: onSkip) { pill("Skip today", fill: Palette.fieldHigh, fg: .white) }.frame(width: 110)
                Button { onLog(left, right) } label: { pill("Log it", fill: Palette.green, fg: .black) }
            }
            .buttonStyle(.plain).padding(.top, 12)
        }
        .padding(14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.green, lineWidth: 1.5))
    }

    private func stepper(_ label: String, _ v: Binding<Double>, _ prev: Double?) -> some View {
        let m = area.kind.warmup
        let d = prev.map { v.wrappedValue - $0 } ?? 0
        return HStack {
            Text(label).font(.system(size: 15, weight: .semibold)).frame(width: 50, alignment: .leading)
            round("minus") { v.wrappedValue -= m.step }
            VStack(spacing: 1) {
                Text("\(Mobility.num(v.wrappedValue)) \(m.unit)").font(.system(size: 22, weight: .bold)).monospacedDigit()
                Text(prev == nil ? " " : abs(d) < 0.01 ? "same as last time" : "\(d > 0 ? "+" : "−")\(Mobility.num(abs(d))) from last time")
                    .font(.system(size: 11)).foregroundStyle(Mobility.improvement(m, from: 0, to: d) > 0 ? Palette.green : Palette.secondary)
            }
            .frame(maxWidth: .infinity)
            round("plus") { v.wrappedValue += m.step }
        }
    }

    private func round(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(Palette.fieldHigh, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Flag a set

struct FlagSetSheet: View {
    let set: SetRecord
    let setLabel: String
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \SetFlag.date) private var flags: [SetFlag]
    @State private var place: FlagWhere
    @State private var what: FlagWhat = .tight
    @State private var when: FlagWhen = .atDepth
    @State private var severity = 2
    @State private var sharp = false

    init(set: SetRecord, setLabel: String) {
        self.set = set
        self.setLabel = setLabel
        let upper = set.entry?.exercise?.isUpperBody ?? false
        _place = State(initialValue: upper ? .shoulders : .hips)
    }

    var body: some View {
        let draft = SetFlag(date: Date(), where: place, what: what, when: when, severity: severity, sharp: sharp && what == .pain, set: nil)
        draft.exerciseName = set.entry?.exercise?.name ?? ""
        draft.weight = set.weight
        let advice = Mobility.physioAdvice(flags + [draft], where: place)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("How did that set feel?").font(.system(size: 20, weight: .bold))
                Spacer()
                Button("Cancel") { dismiss() }.foregroundStyle(Palette.green)
            }
            Text("\(set.entry?.exercise?.name ?? "Set") · set \(setLabel) · \(Analytics.setText(set, set.entry?.exercise?.kind ?? .weightReps))")
                .font(.system(size: 13)).foregroundStyle(Palette.secondary).padding(.top, 2)
            caption("Where").padding(.top, 16)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { ForEach([FlagWhere.hips, .knees, .ankles, .lowerBack]) { w in MobilityChip(title: w.title, selected: place == w) { place = w } } }
                HStack(spacing: 8) { ForEach([FlagWhere.shoulders, .other]) { w in MobilityChip(title: w.title, selected: place == w) { place = w } } }
            }
            .padding(.top, 8)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    caption("What")
                    SegmentedPicker(options: FlagWhat.allCases.map { ($0, $0.title) }, selection: $what)
                }
                VStack(alignment: .leading, spacing: 8) {
                    caption("When")
                    SegmentedPicker(options: FlagWhen.allCases.map { ($0, $0.title) }, selection: $when)
                }
            }
            .padding(.top, 16)
            if what == .pain {
                Toggle("Sharp pain", isOn: $sharp).tint(Palette.yellow).font(.system(size: 15)).padding(.top, 10)
            }
            caption("How much it bothered you").padding(.top, 16)
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { n in
                    Button { severity = n } label: {
                        Text("\(n)").font(.system(size: 17, weight: .semibold)).foregroundStyle(severity == n ? .black : .white)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(severity == n ? Palette.green : Palette.fieldHigh, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 8)
            HStack { Text("Barely noticed"); Spacer(); Text("Had to stop") }.font(.system(size: 12)).foregroundStyle(Palette.secondary).padding(.top, 6)
            if let advice { PhysioBanner(text: advice).padding(.top, 14) }
            Spacer(minLength: 16)
            Button {
                let f = SetFlag(date: set.completedAt ?? Date(), where: place, what: what, when: when, severity: severity,
                                sharp: sharp && what == .pain, set: set)
                context.insert(f)
                f.set = set
                try? context.save()
                dismiss()
            } label: { pill("Save to this set", fill: Palette.green, fg: .black).frame(height: 50) }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(Palette.card.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
