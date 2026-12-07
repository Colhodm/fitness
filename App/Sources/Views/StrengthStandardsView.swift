import SwiftUI

/// Five-segment Beginner → Elite bar with a marker at the current ratio.
struct StrengthScaleBar: View {
    let standing: StrengthStanding
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 2) {
                        ForEach(StrengthLevel.allCases, id: \.self) { l in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(l <= standing.level ? Palette.orange.opacity(0.35 + 0.65 * Double(l.rawValue + 1) / 5) : Palette.fieldHigh)
                        }
                    }
                    .frame(height: 6)
                    Circle().fill(.white).frame(width: 12, height: 12)
                        .offset(x: max(0, min(w - 12, w * standing.scale - 6)))
                }
            }
            .frame(height: 12)
            HStack(spacing: 2) {
                ForEach(StrengthLevel.allCases, id: \.self) { l in
                    Text(l.title).font(.system(size: 10, weight: l == standing.level ? .semibold : .regular))
                        .foregroundStyle(l == standing.level ? .white : Palette.tertiary)
                        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct StrengthStandingRow: View {
    let standing: StrengthStanding
    var showName = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if showName { Text(standing.lift).font(.system(size: 17)) }
                Text(standing.level.title).font(.system(size: showName ? 15 : 22, weight: .bold)).foregroundStyle(Palette.orange)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(String(format: "%.2f× bw", standing.ratio)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    Text(StrengthStandards.nextText(standing)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.secondary)
                }
            }
            StrengthScaleBar(standing: standing)
        }
    }
}

enum StrengthCopy {
    static let source = "Bodyweight ratios from Strength Level's standards for men."
    static let noBodyweight = "Add a weigh-in (Apple Health or Body → Log weight) to see where your lifts sit for your bodyweight."
}
