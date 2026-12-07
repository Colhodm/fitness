import CoreGraphics
import Foundation
import Vision

enum Joint: CaseIterable, Hashable {
    case nose, neck, lShoulder, rShoulder, lElbow, rElbow, lWrist, rWrist, lHip, rHip, lKnee, rKnee, lAnkle, rAnkle

    var vision: VNHumanBodyPoseObservation.JointName {
        switch self {
        case .nose: .nose
        case .neck: .neck
        case .lShoulder: .leftShoulder
        case .rShoulder: .rightShoulder
        case .lElbow: .leftElbow
        case .rElbow: .rightElbow
        case .lWrist: .leftWrist
        case .rWrist: .rightWrist
        case .lHip: .leftHip
        case .rHip: .rightHip
        case .lKnee: .leftKnee
        case .rKnee: .rightKnee
        case .lAnkle: .leftAnkle
        case .rAnkle: .rightAnkle
        }
    }

    static let bones: [(Joint, Joint)] = [
        (.nose, .neck), (.neck, .lShoulder), (.neck, .rShoulder),
        (.lShoulder, .lElbow), (.lElbow, .lWrist), (.rShoulder, .rElbow), (.rElbow, .rWrist),
        (.lShoulder, .lHip), (.rShoulder, .rHip), (.lHip, .rHip),
        (.lHip, .lKnee), (.lKnee, .lAnkle), (.rHip, .rKnee), (.rKnee, .rAnkle),
    ]
}

/// Joints in image pixels, y up (Vision's convention), plus the image size.
struct PoseFrame {
    var points: [Joint: CGPoint]
    var size: CGSize

    subscript(_ j: Joint) -> CGPoint? { points[j] }
    func mid(_ a: Joint, _ b: Joint) -> CGPoint? {
        switch (points[a], points[b]) {
        case let (p?, q?): CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
        case let (p?, nil), let (nil, p?): p
        default: nil
        }
    }

    init(points: [Joint: CGPoint], size: CGSize) {
        self.points = points
        self.size = size
    }

    /// Joints Vision is at least 30 % sure of.
    init?(_ obs: VNHumanBodyPoseObservation, size: CGSize) {
        guard let all = try? obs.recognizedPoints(.all) else { return nil }
        var pts: [Joint: CGPoint] = [:]
        for j in Joint.allCases {
            if let p = all[j.vision], p.confidence > 0.3 { pts[j] = CGPoint(x: p.location.x * size.width, y: p.location.y * size.height) }
        }
        self.init(points: pts, size: size)
    }

    /// Head, hips, knees, ankles and a wrist visible, none at the edge of the picture.
    var wholeBody: Bool {
        guard (points[.nose] ?? points[.neck]) != nil, mid(.lHip, .rHip) != nil, mid(.lKnee, .rKnee) != nil,
              mid(.lAnkle, .rAnkle) != nil, mid(.lWrist, .rWrist) != nil else { return false }
        let mx = size.width * 0.02, my = size.height * 0.02
        return points.values.allSatisfy { $0.x > mx && $0.x < size.width - mx && $0.y > my && $0.y < size.height - my }
    }
}

enum CheckStep: Int, CaseIterable {
    case squats, arms, toeTouch, done
    var reps: Int { [3, 2, 1, 0][rawValue] }
    var short: String { ["Squats", "Arm raises", "Toe touch", ""][rawValue] }
    var hint: String { ["first", "then arms", "side-on", ""][rawValue] }
    var title: String { ["Squat as deep as feels OK", "Raise both arms overhead", "Reach down to your toes", "All done"][rawValue] }
    var detail: String {
        ["Bodyweight, side-on to the phone · 3 slow reps", "Stay side-on, arms straight · 2 reps", "Knees straight, slow · 1 rep", ""][rawValue]
    }
    var voice: String {
        ["Stand side-on to the phone. Squat as deep as feels OK. Three slow reps.",
         "Now raise both arms straight overhead. Two reps.",
         "Last one. Keep your knees straight and reach down to your toes.",
         "All done. Nice work."][rawValue]
    }
}

struct CameraReading { var left: Double?; var right: Double?; var value: Double? }

/// Reads the five camera metrics from body-pose frames: rep counting plus the extremes of each rep.
final class PoseAnalyzer {
    enum Event { case step(CheckStep), rep(Int), done }

    let heightCm: Double
    var onEvent: ((Event) -> Void)?
    private(set) var step: CheckStep = .squats
    private(set) var rep = 0
    private(set) var labels: [(text: String, at: CGPoint)] = []

    private var noseAnklePx = 0.0
    private var standHipY: Double?
    private var legPx = 0.0
    private var down = false
    // Per-rep extremes.
    private var repBottomHip = Double.infinity
    private var repDepth = 0.0, repShift = 0.0
    private var repAnkle: [Double?] = [nil, nil]
    private var repReach: [Double?] = [nil, nil]
    private var repToe: Double?
    // Collected per rep.
    private var depths: [Double] = [], shifts: [Double] = []
    private var ankles: [[Double]] = [[], []], reaches: [[Double]] = [[], []], toes: [Double] = []

    init(heightCm: Double) { self.heightCm = heightCm }

    /// cm per pixel from standing height: nose-to-ankle is about 89 % of height.
    private var cmPerPx: Double { noseAnklePx > 0 ? heightCm * 0.89 / noseAnklePx : 0 }

    private static func deg(_ r: Double) -> Double { r * 180 / .pi }
    /// Shin angle from vertical: a proxy for ankle bend (dorsiflexion).
    private static func shinAngle(_ knee: CGPoint?, _ ankle: CGPoint?) -> Double? {
        guard let k = knee, let a = ankle, k.y > a.y else { return nil }
        return deg(atan2(abs(Double(k.x - a.x)), Double(k.y - a.y)))
    }
    /// Angle between the torso (shoulder→hip) and the arm (shoulder→wrist); 180° = straight overhead.
    private static func armAngle(_ s: CGPoint?, _ h: CGPoint?, _ w: CGPoint?) -> Double? {
        guard let s, let h, let w else { return nil }
        let a = atan2(Double(h.y - s.y), Double(h.x - s.x)), b = atan2(Double(w.y - s.y), Double(w.x - s.x))
        var d = abs(deg(a - b)); if d > 180 { d = 360 - d }
        return d
    }

    func process(_ f: PoseFrame) {
        guard step != .done, let hip = f.mid(.lHip, .rHip), let knee = f.mid(.lKnee, .rKnee), let ankle = f.mid(.lAnkle, .rAnkle) else {
            labels = []; return
        }
        let hipY = Double(hip.y), ankleY = Double(ankle.y)
        // Calibrate while standing tall.
        if let nose = f[.nose], !down, step != .toeTouch {
            let h = Double(nose.y) - ankleY
            if h > noseAnklePx * 0.97 { noseAnklePx = max(noseAnklePx, h) }
        }
        if !down && step == .squats {
            let leg = hipY - ankleY
            if leg >= legPx * 0.97 { legPx = max(legPx, leg); standHipY = max(standHipY ?? hipY, hipY) }
        }
        let cm = cmPerPx
        switch step {
        case .squats:
            guard let stand = standHipY, legPx > 0 else { return }
            let depthCm = (Double(knee.y) - hipY) * cm
            let bends = [Self.shinAngle(f[.lKnee], f[.lAnkle]), Self.shinAngle(f[.rKnee], f[.rAnkle])]
            labels = [(depthCm >= 0 ? "Hip \(Mobility.num(depthCm)) cm below knee" : "Hip \(Mobility.num(-depthCm)) cm above knee", knee)]
            if let b = bends.compactMap({ $0 }).max() { labels.append(("Ankle bend \(Mobility.num(b))°", ankle)) }
            if !down, hipY < stand - legPx * 0.15 { down = true; repBottomHip = .infinity; repAnkle = [nil, nil] }
            if down {
                if hipY < repBottomHip {
                    repBottomHip = hipY
                    repDepth = depthCm
                    if let l = f[.lHip], let r = f[.rHip] { repShift = Double(l.y - r.y) * cm } else { repShift = 0 }
                }
                for i in 0..<2 { if let b = bends[i] { repAnkle[i] = max(repAnkle[i] ?? 0, b) } }
                if hipY > stand - legPx * 0.06 {
                    down = false
                    depths.append(repDepth); shifts.append(repShift)
                    for i in 0..<2 { if let a = repAnkle[i] { ankles[i].append(a) } }
                    completeRep()
                }
            }
        case .arms:
            let shoulder = f.mid(.lShoulder, .rShoulder)
            let wrist = f.mid(.lWrist, .rWrist)
            let angles = [Self.armAngle(f[.lShoulder], f[.lHip], f[.lWrist]), Self.armAngle(f[.rShoulder], f[.rHip], f[.rWrist])]
            if let s = shoulder, let a = angles.compactMap({ $0 }).max() { labels = [("Reach \(Mobility.num(a))°", s)] }
            guard let w = wrist, let s = shoulder, let nose = f[.nose] ?? f[.neck] else { return }
            if !down, w.y > nose.y { down = true; repReach = [nil, nil] }
            if down {
                for i in 0..<2 { if let a = angles[i] { repReach[i] = max(repReach[i] ?? 0, a) } }
                if w.y < s.y {
                    down = false
                    for i in 0..<2 { if let a = repReach[i] { reaches[i].append(a) } }
                    completeRep()
                }
            }
        case .toeTouch:
            guard let w = f.mid(.lWrist, .rWrist) else { return }
            let forward: Double = w.x >= hip.x ? 1 : -1
            let past = (Double(w.x - ankle.x) * forward) * cm - heightCm * 0.11
            if Double(w.y) < Double(knee.y) {
                labels = [(past >= 0 ? "\(Mobility.num(past)) cm past toes" : "\(Mobility.num(-past)) cm to toes", w)]
                if !down { down = true; repToe = nil }
            } else { labels = [] }
            if down {
                if Double(w.y) < Double(knee.y) { repToe = max(repToe ?? -.infinity, past) }
                if Double(w.y) > Double(knee.y) + 0.5 * (hipY - Double(knee.y)) {
                    down = false
                    if let t = repToe { toes.append(t) }
                    completeRep()
                }
            }
        case .done: break
        }
    }

    private func completeRep() {
        rep += 1
        onEvent?(.rep(rep))
        if rep >= step.reps {
            step = CheckStep(rawValue: step.rawValue + 1) ?? .done
            rep = 0
            labels = []
            onEvent?(step == .done ? .done : .step(step))
        }
    }

    private static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    var results: [MobilityMetric: CameraReading] {
        var r: [MobilityMetric: CameraReading] = [:]
        if let d = Self.median(depths) { r[.squatDepth] = CameraReading(value: d) }
        if let s = Self.median(shifts) { r[.hipShift] = CameraReading(value: s) }
        if !ankles[0].isEmpty || !ankles[1].isEmpty { r[.ankleBend] = CameraReading(left: Self.median(ankles[0]), right: Self.median(ankles[1])) }
        if !reaches[0].isEmpty || !reaches[1].isEmpty { r[.overheadReach] = CameraReading(left: Self.median(reaches[0]), right: Self.median(reaches[1])) }
        if let t = toes.max() { r[.toeTouch] = CameraReading(value: t) }
        return r
    }
}

#if DEBUG
/// Side-on stick figure that does the check, for the Simulator (no camera there).
enum DemoPose {
    static let size = CGSize(width: 1080, height: 1920)
    static let timeline: [(CheckStep, Double)] = [(.squats, 1.5), (.squats, 3), (.squats, 3), (.squats, 3), (.arms, 1), (.arms, 2.5), (.arms, 2.5), (.toeTouch, 1), (.toeTouch, 3.5)]
    static var duration: Double { timeline.reduce(0) { $0 + $1.1 } }

    /// Pose at time `t` seconds into the demo.
    static func frame(_ t: Double) -> PoseFrame {
        var acc = 0.0, squat = 0.0, arm = 0.0, fold = 0.0, depthBoost = 0.0
        for (i, (step, len)) in timeline.enumerated() {
            if t < acc + len {
                let p = (t - acc) / len, wave = sin(.pi * p)
                let isMove = !(i == 0 || i == 4 || i == 7)
                if isMove {
                    switch step {
                    case .squats: squat = wave; depthBoost = [0, 0, 0.04, 0.02][min(i, 3)]
                    case .arms: arm = wave
                    case .toeTouch: fold = wave
                    case .done: break
                    }
                }
                break
            }
            acc += len
        }
        let H = 1000.0
        let shin = 0.26 * H, thigh = 0.25 * H, torso = 0.30 * H, head = 0.10 * H, upper = 0.17 * H, fore = 0.16 * H
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        var pts: [Joint: CGPoint] = [:]
        let sideOffset = [0.0, 10.0] // right side drawn slightly behind
        let shinDeg = [29.0, 35.0]
        var shoulderPt = CGPoint.zero
        for side in 0..<2 {
            let ax = 470 + sideOffset[side], ay = 560.0
            let s = squat * (0.93 + depthBoost)
            let theta = (shinDeg[side] * s) * .pi / 180
            let hipBack = 0.05 * H * fold
            let kx = ax + shin * sin(theta) - hipBack * 0.4, ky = ay + shin * cos(theta)
            let phi = (90 * s) * .pi / 180
            let hx = kx - thigh * sin(phi) - hipBack * 0.6, hy = ky + thigh * cos(phi) + (side == 1 ? -18 * s : 0)
            let psi = (45 * s + 112 * fold) * .pi / 180
            let sx = hx + torso * sin(psi), sy = hy + torso * cos(psi)
            let alpha = ((side == 0 ? 166.0 : 162.0) * arm + (squat > 0 ? 80 * squat : 0)) * .pi / 180
            let downX = sin(alpha), downY = -cos(alpha)
            var dx = downX, dy = downY
            if fold > 0.05 {
                // Hands reach toward the toes.
                let tx = ax + 150 * fold - sx, ty = ay + 30 - sy, n = max(1, (tx * tx + ty * ty).squareRoot())
                dx = tx / n; dy = ty / n
            }
            let ex = sx + upper * dx, ey = sy + upper * dy
            let wx = ex + fore * dx, wy = ey + fore * dy
            let l = side == 0
            pts[l ? .lAnkle : .rAnkle] = pt(ax, ay)
            pts[l ? .lKnee : .rKnee] = pt(kx, ky)
            pts[l ? .lHip : .rHip] = pt(hx, hy)
            pts[l ? .lShoulder : .rShoulder] = pt(sx, sy)
            pts[l ? .lElbow : .rElbow] = pt(ex, ey)
            pts[l ? .lWrist : .rWrist] = pt(wx, wy)
            if l { shoulderPt = pt(sx, sy) }
            if l {
                let nx = sx + head * sin(psi + 0.15), ny = sy + head * cos(psi + 0.15)
                pts[.nose] = pt(nx + 25, ny)
            }
        }
        pts[.neck] = shoulderPt
        return PoseFrame(points: pts, size: size)
    }
}
#endif
