import SwiftUI

// MARK: - Data

struct MuscleVolume {
    let muscle: Muscle
    /// Working sets credited: primary muscle 1, secondary 0.5.
    let sets: Double
    let statSets: [StatSet]

    var flag: MuscleBalance.Flag {
        let t = MuscleBalance.target(muscle)
        return sets < t.lowerBound ? .under : sets > t.upperBound ? .over : .ok
    }
}

enum MuscleBalance {
    enum Flag { case under, ok, over }

    static let regions: [Muscle] = [.chest, .back, .shoulders, .biceps, .triceps, .core, .glutes, .quads, .hamstrings, .calves]
    static let major: Set<Muscle> = [.chest, .back, .shoulders, .quads, .hamstrings, .glutes]

    /// Weekly working-set range: ~10–20 for large groups, 6–16 for arms, calves and core.
    static func target(_ m: Muscle) -> ClosedRange<Double> { major.contains(m) ? 10...20 : 6...16 }

    static func volumes(_ sets: [StatSet]) -> [Muscle: MuscleVolume] {
        var credit: [Muscle: Double] = [:], by: [Muscle: [StatSet]] = [:]
        for s in sets {
            for (m, c) in s.muscleCredit { credit[m, default: 0] += c; by[m, default: []].append(s) }
        }
        return Dictionary(uniqueKeysWithValues: regions.map { ($0, MuscleVolume(muscle: $0, sets: credit[$0] ?? 0, statSets: by[$0] ?? [])) })
    }

    static func flagText(_ v: MuscleVolume) -> String {
        let t = target(v.muscle)
        return switch v.flag {
        case .under: "\(v.muscle.title): \(Fmt.num(v.sets)) sets, aim for \(Int(t.lowerBound))+"
        case .over: "\(v.muscle.title): \(Fmt.num(v.sets)) sets, above \(Int(t.upperBound)); trim a few to recover"
        case .ok: "\(v.muscle.title): \(Fmt.num(v.sets)) sets, on target"
        }
    }

    static func color(_ v: MuscleVolume?) -> Color {
        guard let v, v.sets > 0 else { return Palette.fieldHigh }
        if v.flag == .over { return Palette.yellow }
        return Palette.orange.opacity(0.3 + 0.7 * min(1, v.sets / target(v.muscle).lowerBound))
    }
}

// MARK: - Silhouette

/// Rounded rects / ellipses in a 100 × 200 space, scaled to fit.
struct BodyShape: Shape {
    var parts: [CGRect]
    var corner: CGFloat = 6
    var ellipse = false
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width / 100, rect.height / 200)
        let ox = rect.midX - 50 * s, oy = rect.midY - 100 * s
        var p = Path()
        for r in parts {
            let r2 = CGRect(x: ox + r.minX * s, y: oy + r.minY * s, width: r.width * s, height: r.height * s)
            if ellipse { p.addEllipse(in: r2) } else { p.addRoundedRect(in: r2, cornerSize: CGSize(width: corner * s, height: corner * s)) }
        }
        return p
    }
}

private func mirrored(_ r: CGRect) -> [CGRect] { [r, CGRect(x: 100 - r.maxX, y: r.minY, width: r.width, height: r.height)] }

enum BodySide { case front, back }

struct BodyFigure: View {
    let side: BodySide
    let volumes: [Muscle: MuscleVolume]
    var selected: Muscle? = nil
    var onTap: ((Muscle) -> Void)? = nil

    private var base: [BodyShape] {
        [BodyShape(parts: [CGRect(x: 41, y: 2, width: 18, height: 22)], ellipse: true),
         BodyShape(parts: [CGRect(x: 45, y: 20, width: 10, height: 14)], corner: 3),
         BodyShape(parts: [CGRect(x: 31, y: 32, width: 38, height: 70)], corner: 12),
         BodyShape(parts: mirrored(CGRect(x: 19, y: 38, width: 13, height: 48)), corner: 6),
         BodyShape(parts: mirrored(CGRect(x: 15, y: 82, width: 11, height: 36)), corner: 5),
         BodyShape(parts: mirrored(CGRect(x: 34, y: 98, width: 15.5, height: 94)), corner: 7)]
    }

    private var regions: [(Muscle, BodyShape)] {
        switch side {
        case .front:
            [(.shoulders, BodyShape(parts: mirrored(CGRect(x: 21, y: 35, width: 17, height: 14)), ellipse: true)),
             (.chest, BodyShape(parts: mirrored(CGRect(x: 35, y: 44, width: 14, height: 17)), corner: 5)),
             (.biceps, BodyShape(parts: mirrored(CGRect(x: 20.5, y: 52, width: 10, height: 26)), ellipse: true)),
             (.core, BodyShape(parts: [CGRect(x: 39, y: 64, width: 22, height: 32)], corner: 5)),
             (.quads, BodyShape(parts: mirrored(CGRect(x: 35.5, y: 104, width: 12.5, height: 42)), corner: 6)),
             (.calves, BodyShape(parts: mirrored(CGRect(x: 37, y: 154, width: 10, height: 32)), ellipse: true))]
        case .back:
            [(.back, BodyShape(parts: [CGRect(x: 35, y: 40, width: 30, height: 52)], corner: 10)),
             (.shoulders, BodyShape(parts: mirrored(CGRect(x: 21, y: 35, width: 17, height: 14)), ellipse: true)),
             (.triceps, BodyShape(parts: mirrored(CGRect(x: 20.5, y: 52, width: 10, height: 26)), ellipse: true)),
             (.glutes, BodyShape(parts: mirrored(CGRect(x: 35.5, y: 94, width: 14, height: 18)), ellipse: true)),
             (.hamstrings, BodyShape(parts: mirrored(CGRect(x: 35.5, y: 114, width: 12.5, height: 34)), corner: 6)),
             (.calves, BodyShape(parts: mirrored(CGRect(x: 37, y: 152, width: 10, height: 34)), ellipse: true))]
        }
    }

    var body: some View {
        ZStack {
            ForEach(Array(base.enumerated()), id: \.offset) { _, s in s.fill(Palette.field) }
            ForEach(regions, id: \.0) { m, shape in
                shape.fill(MuscleBalance.color(volumes[m]))
                    .overlay(shape.stroke(selected == m ? Color.white : Color.black.opacity(0.5), lineWidth: selected == m ? 2 : 1))
                    .contentShape(shape)
                    .onTapGesture { onTap?(m) }
                    .accessibilityElement()
                    .accessibilityLabel("\(m.title), \(Fmt.num(volumes[m]?.sets ?? 0)) sets")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .aspectRatio(0.5, contentMode: .fit)
    }
}

struct MuscleLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            item("0", Palette.fieldHigh)
            item("Under", Palette.orange.opacity(0.45))
            item("On target", Palette.orange)
            item("Over", Palette.yellow)
        }
        .font(.system(size: 12)).foregroundStyle(Palette.secondary)
    }
    private func item(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10); Text(t) }
    }
}

// MARK: - Card

struct MuscleMapCard: View {
    let data: StatsData
    var compact = false
    @State private var weekStart = Analytics.weekStart()
    @State private var detail: MuscleVolume?
    var fixedWeek: Date? = nil

    var body: some View {
        let start = fixedWeek ?? weekStart
        let end = Calendar.mondayFirst.date(byAdding: .day, value: 7, to: start)!
        let volumes = MuscleBalance.volumes(data.sets(from: start, to: end))
        let flagged = MuscleBalance.regions.compactMap { volumes[$0] }.filter { $0.flag != .ok }
            .sorted { ($0.flag == .under ? 0 : 1, MuscleBalance.major.contains($0.muscle) ? 0 : 1, $0.sets) < ($1.flag == .under ? 0 : 1, MuscleBalance.major.contains($1.muscle) ? 0 : 1, $1.sets) }
        Card {
            HStack {
                Text("Muscle balance").font(.system(size: 17, weight: .semibold))
                Spacer()
                if fixedWeek == nil {
                    Button { weekStart = Calendar.mondayFirst.date(byAdding: .day, value: -7, to: weekStart)! } label: { Image(systemName: "chevron.left") }
                    Text(Fmt.weekRange(start)).font(.system(size: 13)).foregroundStyle(Palette.secondary).monospacedDigit()
                    Button { weekStart = Calendar.mondayFirst.date(byAdding: .day, value: 7, to: weekStart)! } label: { Image(systemName: "chevron.right") }
                        .disabled(weekStart >= Analytics.weekStart())
                }
            }
            .tint(Palette.orange)
            if !compact {
                Text("Working sets this week · primary muscle 1, secondary ½").font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
            HStack(spacing: compact ? 12 : 24) {
                figure("Front", .front, volumes)
                figure("Back", .back, volumes)
            }
            .frame(height: compact ? 170 : 290).frame(maxWidth: .infinity).padding(.top, 12)
            MuscleLegend().frame(maxWidth: .infinity).padding(.top, 10)
            let shown = compact ? Array(flagged.prefix(3)) : flagged
            if volumes.values.allSatisfy({ $0.sets == 0 }) {
                Text("No working sets logged this week.").font(.system(size: 15)).foregroundStyle(Palette.secondary).padding(.top, 12)
            } else if shown.isEmpty {
                Text("Every group is in its target range.").font(.system(size: 15)).foregroundStyle(Palette.secondary).padding(.top, 12)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shown, id: \.muscle) { v in
                        Button { detail = v } label: {
                            HStack(spacing: 8) {
                                Image(systemName: v.flag == .under ? "arrow.down.circle.fill" : "exclamationmark.circle.fill")
                                    .foregroundStyle(v.flag == .under ? Palette.cyan : Palette.yellow)
                                Text(MuscleBalance.flagText(v)).font(.system(size: 15)).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 12)
            }
        }
        .sheet(item: Binding(get: { detail.map(MuscleDetailItem.init) }, set: { if $0 == nil { detail = nil } })) { MuscleDetailSheet(volume: $0.volume, week: start) }
    }

    private func figure(_ label: String, _ side: BodySide, _ volumes: [Muscle: MuscleVolume]) -> some View {
        VStack(spacing: 6) {
            BodyFigure(side: side, volumes: volumes, selected: detail?.muscle) { m in detail = volumes[m] }
            Text(label).font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
    }
}

struct MuscleDetailItem: Identifiable {
    let volume: MuscleVolume
    var id: Muscle { volume.muscle }
}

struct MuscleDetailSheet: View {
    let volume: MuscleVolume
    let week: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let byExercise = Dictionary(grouping: volume.statSets) { $0.exercise.persistentModelID }.values
            .map { g -> (name: String, sets: Int, primary: Bool, items: [StatSet]) in
                let primary = g[0].primary == volume.muscle
                return (g[0].exercise.name, g.count, primary, g)
            }
            .sorted { ($0.primary ? 1 : 0.5) * Double($0.sets) > ($1.primary ? 1 : 0.5) * Double($1.sets) }
        let t = MuscleBalance.target(volume.muscle)
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Credited sets")
                        Spacer()
                        Text(Fmt.num(volume.sets)).monospacedDigit().foregroundStyle(MuscleBalance.color(volume))
                    }
                    HStack { Text("Target"); Spacer(); Text("\(Int(t.lowerBound))–\(Int(t.upperBound)) / week").foregroundStyle(Palette.secondary) }
                } footer: {
                    Text(volume.flag == .ok ? "On target for \(Fmt.weekRange(week))." : MuscleBalance.flagText(volume))
                }
                if byExercise.isEmpty {
                    Text("No sets for \(volume.muscle.title.lowercased()) this week").foregroundStyle(Palette.secondary)
                }
                ForEach(byExercise, id: \.name) { e in
                    Section {
                        ForEach(e.items) { s in
                            HStack {
                                Text(Fmt.date(s.date, "EEE")).foregroundStyle(Palette.secondary).frame(width: 40, alignment: .leading)
                                Text(Analytics.setText(s.record, s.exercise.kind)).monospacedDigit()
                                Spacer()
                                Text(e.primary ? "1" : "½").foregroundStyle(Palette.secondary)
                            }
                            .font(.system(size: 15))
                        }
                    } header: {
                        Text("\(e.name) · \(e.sets) set\(e.sets == 1 ? "" : "s") · \(e.primary ? "primary" : "secondary") = \(Fmt.num(Double(e.sets) * (e.primary ? 1 : 0.5)))")
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Color.black)
            .navigationTitle(volume.muscle.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Palette.orange) } }
        }
        .preferredColorScheme(.dark)
    }
}
