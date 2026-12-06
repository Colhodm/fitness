import AVFoundation
import AVKit
import SwiftData
import SwiftUI
import Vision

// MARK: - Camera with body-pose tracking

/// Front camera feeding Vision's on-device body-pose request; records a temporary clip while running.
final class CheckCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "mobility-camera")
    private let request = VNDetectHumanBodyPoseRequest()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var startedWriting = false
    private var frameIndex = 0
    private(set) var clipURL: URL?
    var onFrame: ((PoseFrame?) -> Void)?
    var onUnavailable: (() -> Void)?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: queue.async { self.configure() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.queue.async { self.configure() } } else { DispatchQueue.main.async { self.onUnavailable?() } }
            }
        default: onUnavailable?()
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.onUnavailable?() }
            return
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        session.commitConfiguration()
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        write(sb, size: size)
        frameIndex += 1
        guard frameIndex % 2 == 0 else { return }
        try? VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up).perform([request])
        let frame = request.results?.first.flatMap { PoseFrame($0, size: size) }
        DispatchQueue.main.async { self.onFrame?(frame) }
    }

    private func write(_ sb: CMSampleBuffer, size: CGSize) {
        if writer == nil {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString).mp4")
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            ])
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { return }
            w.add(i)
            writer = w; input = i; clipURL = url
        }
        guard let writer, let input else { return }
        if !startedWriting {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
            startedWriting = true
        }
        if input.isReadyForMoreMediaData { input.append(sb) }
    }

    func finish(_ done: @escaping (URL?) -> Void) {
        queue.async {
            self.session.stopRunning()
            guard let writer = self.writer, self.startedWriting else { DispatchQueue.main.async { done(nil) }; return }
            self.input?.markAsFinished()
            writer.finishWriting { DispatchQueue.main.async { done(writer.status == .completed ? self.clipURL : nil) } }
        }
    }

    func cancel() {
        queue.async {
            self.session.stopRunning()
            self.writer?.cancelWriting()
            if let u = self.clipURL { try? FileManager.default.removeItem(at: u) }
        }
    }
}

/// Runs a check: camera (or the DEBUG demo figure), the analyzer and voice prompts.
@MainActor
final class CheckRunner: ObservableObject {
    enum Phase { case setup, live, unavailable, results }
    @Published var phase: Phase = .setup
    @Published var frame: PoseFrame?
    @Published var step: CheckStep = .squats
    @Published var rep = 0
    @Published var results: [MobilityMetric: CameraReading] = [:]
    @Published var clipURL: URL?
    let camera = CheckCamera()
    let analyzer: PoseAnalyzer
    private let voice = AVSpeechSynthesizer()
    private var demoTask: Task<Void, Never>?
    var isDemo = false

    init() {
        analyzer = PoseAnalyzer(heightCm: AppSettings.shared.heightCm)
        analyzer.onEvent = { [weak self] e in
            Task { @MainActor in self?.handle(e) }
        }
        camera.onFrame = { [weak self] f in
            guard let self, self.phase == .live else { return }
            self.frame = f
            if let f, f.wholeBody { self.analyzer.process(f) }
        }
        camera.onUnavailable = { [weak self] in
            guard let self else { return }
            #if DEBUG
            self.startDemo()
            #else
            self.phase = .unavailable
            #endif
        }
    }

    func begin() {
        phase = .live
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
        say(CheckStep.squats.voice)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoPose") || !hasCamera { startDemo(); return }
        #endif
        camera.start()
    }

    private var hasCamera: Bool { AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil }

    private func handle(_ e: PoseAnalyzer.Event) {
        switch e {
        case .rep(let n): rep = n; if analyzer.step == step && n < step.reps { say(["One", "Two", "Three"][min(n - 1, 2)]) }
        case .step(let s): step = s; rep = 0; say(s.voice)
        case .done:
            step = .done
            say(CheckStep.done.voice)
            results = analyzer.results
            demoTask?.cancel()
            if isDemo { phase = .results } else { camera.finish { url in self.clipURL = url; self.phase = .results } }
        }
    }

    private func say(_ t: String) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sampleData") { return }
        #endif
        voice.speak(AVSpeechUtterance(string: t))
    }

    func cancel() {
        demoTask?.cancel()
        voice.stopSpeaking(at: .immediate)
        if !isDemo { camera.cancel() }
    }

    func discardClip() { if let u = clipURL { try? FileManager.default.removeItem(at: u) }; clipURL = nil }

    #if DEBUG
    /// Simulator stand-in for the camera: a stick figure doing the moves.
    func startDemo() {
        isDemo = true
        phase = .live
        let args = ProcessInfo.processInfo.arguments
        let freeze = args.firstIndex(of: "-demoFreeze").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil }
        if args.contains("-cameraResults") {
            var t = 0.0
            while t <= DemoPose.duration && analyzer.step != .done { analyzer.process(DemoPose.frame(t)); t += 1 / 30 }
            return
        }
        demoTask = Task { @MainActor in
            var t = 0.0
            while !Task.isCancelled && analyzer.step != .done {
                let f = DemoPose.frame(t)
                frame = f
                analyzer.process(f)
                if let freeze, t >= freeze { return }
                try? await Task.sleep(for: .milliseconds(33))
                t += 1 / 30
            }
        }
    }
    #endif
}

// MARK: - Screen

struct CameraCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = CheckRunner()

    var body: some View {
        Group {
            switch runner.phase {
            case .setup: setup
            case .live: live
            case .unavailable: unavailable
            case .results: CameraResultsView(runner: runner) { dismiss() }
            }
        }
        .preferredColorScheme(.dark)
        #if DEBUG
        .onAppear {
            let a = ProcessInfo.processInfo.arguments
            if a.contains("-cameraCheck") || a.contains("-cameraResults") { runner.begin() }
        }
        #endif
    }

    private var closeButton: some View {
        Button { runner.cancel(); dismiss() } label: {
            Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(Palette.fieldHigh, in: Circle())
        }
        .accessibilityLabel("Close")
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            closeButton
            Text("Camera check").font(.system(size: 34, weight: .bold))
            VStack(alignment: .leading, spacing: 14) {
                setupRow("iphone", "Phone on the floor, 2–3 m away", "Lean it against something, screen facing you")
                setupRow("figure.stand", "Stand side-on", "Whole body in frame, same spot as last month")
                setupRow("speaker.wave.2", "Voice guides you", "3 squats, 2 arm raises, 1 toe touch · about 30 s")
                setupRow("lock", "Stays on this iPhone", "Apple's on-device body tracking; the clip is deleted unless you keep it")
            }
            Text("Camera numbers are rough, a few degrees either way. The same setup each month makes the trend meaningful.")
                .font(.system(size: 13)).foregroundStyle(Palette.secondary)
            Spacer()
            Button { runner.begin() } label: {
                Text("Start").font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).frame(height: 52).background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(Color.black.ignoresSafeArea())
    }

    private func setupRow(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Palette.green).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(sub).font(.system(size: 13)).foregroundStyle(Palette.secondary)
            }
        }
    }

    private var unavailable: some View {
        VStack(spacing: 14) {
            HStack { closeButton; Spacer() }
            Spacer()
            Image(systemName: "video.slash").font(.system(size: 40)).foregroundStyle(Palette.secondary)
            Text("Camera unavailable").font(.system(size: 20, weight: .bold))
            Text("Allow camera access in Settings → Privacy → Camera to run the check.")
                .font(.system(size: 15)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(20).background(Color.black.ignoresSafeArea())
    }

    private var live: some View {
        let inFrame = runner.frame?.wholeBody ?? false
        return ZStack {
            Color.black.ignoresSafeArea()
            if !runner.isDemo { CameraPreview(session: runner.camera.session).ignoresSafeArea() }
            GeometryReader { geo in
                SkeletonOverlay(frame: runner.frame, labels: runner.analyzer.labels, mirrored: !runner.isDemo, viewSize: geo.size)
            }
            .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    closeButton
                    Spacer()
                    Label(inFrame ? "Whole body in frame" : "Step back so all of you fits", systemImage: inFrame ? "checkmark" : "arrow.down.left.and.arrow.up.right")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(inFrame ? Palette.green : Palette.yellow)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background((inFrame ? Palette.green : Palette.yellow).opacity(0.18), in: Capsule())
                    Spacer()
                    Color.clear.frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(runner.step.title).font(.system(size: 20, weight: .bold))
                    Text(runner.step.detail).font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                bottomPanel
            }
            .padding(.horizontal, 16)
        }
    }

    private var bottomPanel: some View {
        let s = runner.step
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Rep \(min(runner.rep + 1, max(1, s.reps)))").font(.system(size: 28, weight: .bold))
                Text("of \(s.reps)").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.secondary)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<max(1, s.reps), id: \.self) { i in
                        Circle().fill(i <= runner.rep ? Palette.green : Palette.fieldHigh).frame(width: 9, height: 9)
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach([CheckStep.squats, .arms, .toeTouch], id: \.self) { st in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(st.rawValue + 1) · \(st.short)").font(.system(size: 13, weight: .semibold))
                        Text(st == s ? "now" : st.rawValue < s.rawValue ? "done" : st.hint).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(st == s ? Palette.green.opacity(0.15) : Palette.field, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(st == s ? Palette.green : .clear, lineWidth: 1.5))
                    .opacity(st.rawValue < s.rawValue ? 0.5 : 1)
                }
            }
            Text("Voice guides you through · about 30 s in all").font(.system(size: 12)).foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18))
        .padding(.bottom, 8)
    }
}

struct SkeletonOverlay: View {
    let frame: PoseFrame?
    let labels: [(text: String, at: CGPoint)]
    let mirrored: Bool
    let viewSize: CGSize

    private func map(_ p: CGPoint, _ f: PoseFrame) -> CGPoint {
        let scale = max(viewSize.width / f.size.width, viewSize.height / f.size.height)
        let ox = (viewSize.width - f.size.width * scale) / 2, oy = (viewSize.height - f.size.height * scale) / 2
        let x = mirrored ? f.size.width - p.x : p.x
        return CGPoint(x: x * scale + ox, y: (f.size.height - p.y) * scale + oy)
    }

    var body: some View {
        if let f = frame {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for (a, b) in Joint.bones {
                        guard let p = f[a], let q = f[b] else { continue }
                        var path = Path(); path.move(to: map(p, f)); path.addLine(to: map(q, f))
                        ctx.stroke(path, with: .color(Palette.green), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    }
                    for (j, p) in f.points where j != .nose {
                        let c = map(p, f)
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(.white))
                    }
                    if let n = f[.nose] {
                        let c = map(n, f), r = 26.0
                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Palette.green), lineWidth: 5)
                    }
                }
                ForEach(Array(labels.enumerated()), id: \.offset) { _, l in
                    let c = map(l.at, f)
                    Text(l.text).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).frame(height: 24)
                        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                        .position(x: min(viewSize.width - 80, max(80, c.x + (c.x > viewSize.width / 2 ? -90 : 90))), y: c.y)
                }
            }
        }
    }
}

// MARK: - Results

struct CameraResultsView: View {
    @ObservedObject var runner: CheckRunner
    let onDone: () -> Void
    @Environment(\.modelContext) private var context
    @ObservedObject private var settings = AppSettings.shared
    @Query(sort: \MobilityEntry.date) private var entries: [MobilityEntry]
    @Query(sort: \MobilityCheck.date) private var checks: [MobilityCheck]
    @State private var tight: Set<TightSpot> = []
    @State private var keepClip = false
    private let date = Date()

    private func reading(_ m: MobilityMetric) -> MobilityEntry? {
        runner.results[m].map { MobilityEntry(date: date, metric: m, left: $0.left, right: $0.right, value: $0.value) }
    }

    var body: some View {
        let last = Mobility.lastCheck(checks)
        let prev = last.map { c in entries.filter { $0.checkID == c.uuid } } ?? []
        let rows = MobilityMetric.camera.compactMap { m in reading(m).map { (m, $0, prev.first { $0.metric == m }) } }
        let compared = rows.compactMap { r in r.2.map { Mobility.changeText(r.0, from: $0, to: r.1) } }
        let better = compared.filter { $0.1 == true }.count
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("CAMERA CHECK · \(Fmt.date(date, "MMM d").uppercased())").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.green)
                        .padding(.top, 12)
                    Text(last == nil ? "First check saved as your baseline" : rows.isEmpty ? "Couldn't read the moves"
                         : "\(better) of \(compared.count) better than last month")
                        .font(.system(size: 28, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    Text(last.map { "Compared with \(Fmt.date($0.date, "MMM d")) · measured by the camera, roughly ±3°" }
                         ?? "Measured by the camera, roughly ±3°. Next month's check is compared with this one.")
                        .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                    Card {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                                if i > 0 { RowDivider() }
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.0.title).font(.system(size: 15, weight: .semibold))
                                        Text(r.0.areaLabel).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                                    }
                                    Spacer()
                                    Text(Mobility.valueText(r.1, short: false)).font(.system(size: 14)).monospacedDigit()
                                        .multilineTextAlignment(.trailing)
                                    if let p = r.2 {
                                        let c = Mobility.changeText(r.0, from: p, to: r.1)
                                        Text(c.0).font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.trailing)
                                            .foregroundStyle(c.1 == true ? Palette.green : Palette.secondary).frame(width: 74, alignment: .trailing)
                                    }
                                }
                                .padding(.vertical, 10)
                            }
                        }
                    }
                    Card {
                        HStack { Text("Anything feel tight?").font(.system(size: 17, weight: .semibold)); Spacer()
                            Text("Optional").font(.system(size: 13)).foregroundStyle(Palette.secondary) }
                        TightSpotChips(spots: TightSpot.allCases, selected: $tight).padding(.top, 10)
                    }
                    if runner.clipURL != nil {
                        Card {
                            Toggle(isOn: $keepClip) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Keep the clip").font(.system(size: 17, weight: .semibold))
                                    Text("On this iPhone for 90 days, to compare form side by side").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                                }
                            }
                            .tint(Palette.green)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            Button { save(); onDone() } label: {
                Text("Save").font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).frame(height: 52).background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain).padding(16)
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func save() {
        let check = MobilityCheck(date: date)
        check.tightRaw = tight.filter { $0 != .nothing }.map(\.rawValue)
        if keepClip, let url = runner.clipURL {
            let name = "\(check.uuid.uuidString).mp4"
            if (try? FileManager.default.moveItem(at: url, to: Mobility.clipDirectory.appendingPathComponent(name))) != nil { check.clipFile = name }
        } else {
            runner.discardClip()
        }
        context.insert(check)
        for (m, r) in runner.results {
            context.insert(MobilityEntry(date: date, metric: m, left: r.left, right: r.right, value: r.value, checkID: check.uuid))
        }
        try? context.save()
        settings.mobilityCameraSkips = 0
        Mobility.scheduleCameraReminder(checks + [check])
    }
}

struct TightSpotChips: View {
    let spots: [TightSpot]
    @Binding var selected: Set<TightSpot>
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { ForEach(spots.prefix(3)) { chip($0) } }
            HStack(spacing: 8) { ForEach(spots.dropFirst(3)) { chip($0) } }
        }
    }
    private func chip(_ s: TightSpot) -> some View {
        MobilityChip(title: s.title, selected: selected.contains(s)) {
            if s == .nothing { selected = selected.contains(.nothing) ? [] : [.nothing]; return }
            selected.remove(.nothing)
            if selected.contains(s) { selected.remove(s) } else { selected.insert(s) }
        }
    }
}

// MARK: - Clip comparison

struct ClipCompareView: View {
    let checks: [MobilityCheck]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let shown = Array(checks.sorted { $0.date > $1.date }.prefix(2).reversed())
        NavigationStack {
            HStack(spacing: 8) {
                ForEach(shown, id: \.uuid) { c in
                    VStack(spacing: 6) {
                        if let f = c.clipFile {
                            VideoPlayer(player: AVPlayer(url: Mobility.clipDirectory.appendingPathComponent(f)))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        Text(Fmt.date(c.date, "MMM d")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.secondary)
                    }
                }
            }
            .padding(12)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Form side by side").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Palette.green) } }
        }
        .preferredColorScheme(.dark)
    }
}
