import AVFoundation
import AVKit
import CoreMotion
import SwiftUI

import LockedCameraCapture

#if !LOCKED_CAPTURE
@main struct SilentApp: App {
  var body: some Scene { WindowGroup { Viewfinder().preferredColorScheme(.dark) } }
}

#endif

class CameraView: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
  var shoot: () -> Void = {}
  var focus: (CGPoint, CGPoint) -> Void = { _, _ in }
  var zoom: (CGFloat) -> Void = { _ in }
  var scale: CGFloat = 1
  var hold: (CGPoint, CGPoint) -> Void = { _, _ in }
  override init(frame: CGRect) {
    super.init(frame: frame)
    preview.videoGravity = .resizeAspectFill
    addInteraction(
      AVCaptureEventInteraction { [weak self] event in
        if event.phase == .began { self?.shoot() }
      })
    addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(press)))
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
    addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch)))
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func press(_ g: UILongPressGestureRecognizer) {
    guard g.state == .began else { return }
    let p = g.location(in: self)
    hold(p, preview.captureDevicePointConverted(fromLayerPoint: p))
  }
  @objc func tap(_ g: UITapGestureRecognizer) {
    let p = g.location(in: self)
    focus(p, preview.captureDevicePointConverted(fromLayerPoint: p))
  }
  @objc func pinch(_ g: UIPinchGestureRecognizer) {
    scale = min(30, max(0.1, scale * g.scale))
    zoom(scale)
    g.scale = 1
  }
}

struct Preview: UIViewRepresentable {
  let engine: Engine
  let shoot: () -> Void
  let scale: CGFloat
  let zoom: (CGFloat) -> Void
  let hold: (CGPoint, CGPoint) -> Void
  let focus: (CGPoint, CGPoint) -> Void
  func makeUIView(context: Context) -> CameraView {
    let view = CameraView()
    view.preview.session = engine.session

    return view
  }
  func updateUIView(_ view: CameraView, context: Context) {
    view.shoot = shoot
    view.focus = focus
    if let c = view.preview.connection, c.isVideoRotationAngleSupported(90) {
      c.videoRotationAngle = 90
    }
    view.scale = scale
    view.zoom = zoom
    view.hold = hold
  }
}

struct AlignmentOverlay: View {
  @State private var motion = CMMotionManager()
  @State private var roll: Double?
  var body: some View {
    Canvas { context, size in
      var lines = Path()
      for part in [1.0 / 3, 2.0 / 3] {
        lines.move(to: .init(x: 0, y: size.height * part))
        lines.addLine(to: .init(x: size.width, y: size.height * part))
        lines.move(to: .init(x: size.width * part, y: 0))
        lines.addLine(to: .init(x: size.width * part, y: size.height))
      }
      context.stroke(lines, with: .color(.white.opacity(0.45)), lineWidth: 0.6)
    }
    .overlay {
      if let roll, abs(roll) < 14 {
        ZStack {
          Rectangle().fill(.white).frame(width: 110, height: 1)
          Capsule().fill(abs(roll) < 1 ? Color.yellow : .white).frame(width: 62, height: 3)
            .rotationEffect(.degrees(-roll))
        }
      }
    }
    .onAppear {
      motion.deviceMotionUpdateInterval = 0.1
      motion.startDeviceMotionUpdates(to: .main) { data, _ in
        guard let g = data?.gravity else { return }
        roll = abs(g.z) > 0.95 ? nil : (atan2(g.x, -g.y) * 180 / .pi).remainder(dividingBy: 90)
      }
    }.onDisappear { motion.stopDeviceMotionUpdates() }
  }
}
extension View {
  @ViewBuilder func glass() -> some View {
    if #available(iOS 26, *) {
      self.glassEffect(.regular, in: .capsule)
    } else {
      self.background(.ultraThinMaterial, in: Capsule())
    }
  }
}

final class ControlOrientation: ObservableObject {
  @Published private(set) var degrees = 0.0
  private let motion = CMMotionManager()
  static func next(_ current: Double, _ orientation: UIDeviceOrientation) -> Double {
    let target: Double
    switch orientation {
    case .landscapeLeft: target = 90
    case .landscapeRight: target = -90
    case .portrait: target = 0
    case .portraitUpsideDown: target = 180
    default: return current
    }
    let delta = (target - current).remainder(dividingBy: 360)
    // Keep direct left-to-right landscape transitions clockwise across the wrap.
    return current + (abs(delta) == 180 ? 180 : delta)
  }
  func update(_ orientation: UIDeviceOrientation) {
    let angle = Self.next(degrees, orientation)
    if degrees != angle {
      withAnimation(.timingCurve(0.19, 0.35, 0.28, 1, duration: 0.50)) { degrees = angle }
    }
  }
  func start() {
    update(UIDevice.current.orientation)
    guard !motion.isDeviceMotionActive else { return }
    motion.deviceMotionUpdateInterval = 0.1
    motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
      guard !UIDevice.current.orientation.isValidInterfaceOrientation, let g = data?.gravity,
        abs(g.z) < 0.85
      else { return }
      if abs(g.x) > abs(g.y) + 0.18 {
        self?.update(g.x < 0 ? .landscapeLeft : .landscapeRight)
      } else if abs(g.y) > abs(g.x) + 0.18 {
        self?.update(g.y < 0 ? .portrait : .portraitUpsideDown)
      }
    }
  }
  func stop() { motion.stopDeviceMotionUpdates() }
}

struct Viewfinder: View {
  #if LOCKED_CAPTURE
  let session: LockedCameraCaptureSession
  @StateObject var engine: Engine
  init(session: LockedCameraCaptureSession) {
    self.session = session
    _engine = StateObject(wrappedValue: Engine(directory: session.sessionContentURL))
  }
  #else
  @StateObject var engine = Engine()
  #endif
  @State private var manualSelfieZoom = false
  private var landscape: Bool { abs(rotation.truncatingRemainder(dividingBy: 180)) == 90 }
  private var selfieMode: Bool { settings.front && !settings.movie }
  private var selfieZoom: CGFloat { landscape ? 1 : 1.3 }
  private var selfieButton: some View {
    let wide = zoomTarget <= engine.domain.lower + 0.01
    return Button {
      manualSelfieZoom = true
      setZoom(wide ? 1.3 : engine.domain.lower, animated: true)
    } label: {
      Image(systemName: wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        .font(.system(size: 16, weight: .semibold)).rotationEffect(.degrees(rotation))
        .frame(width: 36, height: 36).background(.black.opacity(0.48), in: Circle())
        .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
        .frame(width: 48, height: 48).contentShape(Circle())
    }.accessibilityLabel("Selfie Zoom").accessibilityValue(wide ? "Zoomed out" : "Zoomed in")
  }
  @Environment(\.scenePhase) var scene
  @State var settings = Settings()
  @AppStorage("showGrid") var grid = true
  @State var timer = 0
  @State var countdown = 0
  @State var delayed: Task<Void, Never>?
  @State var focused: CGPoint?
  @State var exposure: Double = 0
  @State var blink = false
  @State var diagnostics = false
  @State var reviewing = false
  @State var flash = FlashChoice.off
  @State var videoLight = FlashChoice.off
  enum Editor { case flash, styles }
  @State var editor: Editor?
  @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.24))) var styleDrag: CGFloat = 0
  @GestureState var stripDrag: CGFloat = 0
  var lightChoice: FlashChoice { settings.movie ? videoLight : flash }
  func openEditor(_ next: Editor) {
    closePanel()
    focalLabel = nil
    dial = false
    editor = editor == next ? nil : next
  }
  func selectFlash(_ choice: FlashChoice) {
    if settings.movie {
      videoLight = choice
      engine.setVideoLight(choice)
    } else {
      flash = choice
    }
    editor = nil
  }
  @State var started = false
  @State var press = CapturePress.idle
  @State var holdTask: Task<Void, Never>?
  @GestureState var shutterDown = false
  var locked: Bool {
    press.isHolding || engine.recording != nil || engine.sweep != nil || countdown > 0
  }
  @State var panel = false
  @State var dial = false
  @State var zoom: CGFloat = 1
  @State var dialStart: CGFloat?
  @State var selection: String?
  @State var flip = 0.0
  @StateObject var orientation = ControlOrientation()
  var rotation: Double { orientation.degrees }
  @State var effects = PhotoEffects()
  @State var focalLabel: Int?
  @State var focalTask: Task<Void, Never>?
  @State var dialTask: Task<Void, Never>?
  @State var selectedStop: CGFloat = 1
  @State var zoomTarget: CGFloat = 1
  var highlightControls: Bool {
    exposure != 0 || (!settings.front && lightChoice != .off) || engine.macroDisabled
      || (!settings.movie
        && (timer > 0 || effects.colorAdjusted || settings.ratio != .full || engine.macroActive
          || settings.mode == .portrait))
  }
  @State var exposureStart: Double?
  @State var focusLock = false
  @State var focusID = UUID()
  @State var requestedZoom: CGFloat?
  @State var modeOffset: CGFloat = 0
  @State var swipe: CGFloat = 0
  @Namespace var galleryZoom
  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      let layout = CameraLayout(width: w, height: h)
      let height = min(w * engine.aspect, h - 8)
      ZStack {
        Color.black
        finder.frame(width: w, height: height)
          .clipShape(StylePages(enabled: editor == .styles, offset: styleDrag * 0.6))
          .blur(radius: engine.ready || !engine.message.isEmpty ? 0 : 14)
          .animation(.easeOut(duration: 0.22), value: engine.ready)
          .animation(.smooth(duration: 0.32), value: height)
          .position(x: w / 2, y: layout.center(for: height))
        if !panel {
          header.position(x: w / 2, y: layout.header)
          if editor == .styles {
            styleChooser.frame(width: w, height: height).position(
              x: w / 2, y: layout.center(for: height))
          }
          if selfieMode && countdown == 0 && editor == nil {
            selfieButton.position(x: w / 2, y: layout.lenses)
          }
          if !settings.front && countdown == 0 && engine.sweep == nil && editor != .styles {
            lenses.frame(width: w, height: 125, alignment: .bottom)
              .position(
                x: w / 2, y: layout.lenses - (editor == .flash ? 102 : 0) - (dial ? 26.5 : 43.5))
          }
          controls.frame(width: w - 2 * layout.inset, height: 80)
            .position(
              x: w / 2, y: layout.shutter - (editor == .flash ? 102 : editor == .styles ? 6 : 0))
          if !locked {
            if editor == .flash {
              flashEditor.frame(width: w - 16).position(x: w / 2, y: h - 104)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if editor == .styles {
              styleEditor.frame(width: w - 56, height: 68).position(x: w / 2, y: layout.bottom - 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
              bottom.frame(width: w - 2 * layout.inset, height: 48)
                .position(x: w / 2, y: layout.bottom)
                .transition(.opacity.combined(with: .offset(y: 12)))
            }
          }
        } else {
          Color.black.opacity(0.18).onTapGesture { closePanel() }
          VStack {
            Spacer()
            controlPanel
          }.padding(8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      .animation(.smooth(duration: 0.29), value: editor)
      .animation(.spring(duration: 0.38, bounce: 0.09), value: panel)
      .animation(.smooth(duration: 0.24), value: locked)
      .simultaneousGesture(
        DragGesture(minimumDistance: 14).onChanged { g in
          guard editor == nil, abs(g.startLocation.y - layout.bottom) > 26,
            abs(g.startLocation.y - layout.shutter) > 42 || abs(g.startLocation.x - w / 2) > 42,
            !locked, !panel, !dial, dialStart == nil,
            abs(g.translation.width) > abs(g.translation.height) * 1.5
          else { return }
          swipe = max(-75, min(75, g.translation.width * 0.52))
        }.onEnded { g in
          defer { withAnimation(.snappy(duration: 0.23)) { swipe = 0 } }
          guard editor == nil, abs(g.startLocation.y - layout.bottom) > 26,
            abs(g.startLocation.y - layout.shutter) > 42 || abs(g.startLocation.x - w / 2) > 42,
            !locked, !dial, dialStart == nil
          else { return }
          let t = g.translation
          if abs(t.width) > max(32, abs(t.height) * 1.5) && !panel {
            choose(settings.mode.adjacent(t.width < 0 ? 1 : -1))
          } else if abs(t.height) > max(50, abs(t.width) * 1.5) && exposureStart == nil {
            if t.height > 0 { closePanel() } else if focused == nil && !panel { panel = true }
          }
        })
    }.ignoresSafeArea()
      .onReceive(
        NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)
      ) { _ in
        orientation.update(UIDevice.current.orientation)
      }
      .onChange(of: landscape) {
        if selfieMode && !manualSelfieZoom { setZoom(selfieZoom, animated: true) }
      }
      .onChange(of: engine.magnification) { _, actual in
        zoom = actual
        if engine.domain.continuous && !dial && abs(actual - zoomTarget) < 0.02 {
          selectedStop = engine.domain.nearestStop(actual)
        }
      }
      .onChange(of: panel) { _, v in if v { editor = nil } }
      .onChange(of: effects) { _, v in engine.updateEffects(v) }
      .onChange(of: exposure) { _, value in engine.adjust(exposure: Float(value)) }
      .sensoryFeedback(.selection, trigger: settings.mode)
      .sensoryFeedback(.selection, trigger: selectedStop)
      .foregroundStyle(.white).buttonStyle(.plain).statusBarHidden()
      .onChange(of: engine.ready) { _, ready in
        if ready {
          if settings.movie && !settings.front { engine.setVideoLight(videoLight) }
          setZoom(zoomTarget)
          if press == .quick && settings.mode == .video && scene == .active { engine.shutter() }
        }
      }
      .onChange(of: settings) { old, new in
        var sameSession = old
        sameSession.ratio = new.ratio
        if engine.ready && sameSession == new { engine.crop(new.ratio) } else { restart() }
      }
      .onChange(of: scene, initial: true) { _, phase in
        if phase == .active {
          orientation.start()
        } else {
          orientation.stop()
          if press != .idle { endPress(cancelled: true) }
        }
        if phase == .active && !started && !reviewing {
          started = true
          restart()
        }
        if phase == .background {
          #if !LOCKED_CAPTURE
          DisplayImages.clear()
          #endif
          started = false
          cancel()
          engine.pause()
        }
      }
      .alert("Camera details", isPresented: $diagnostics) {
        Button("OK") {}
      } message: {
        Text(
          [engine.report, "Active lens · " + engine.activeLens, engine.lastDimensions].filter {
            !$0.isEmpty
          }.joined(separator: "\n"))
      }
      #if !LOCKED_CAPTURE
      .onReceive(NotificationCenter.default.publisher(for: OpenSilentCamera.requested)) { _ in
        reviewing = false
        diagnostics = false
        editor = nil
        closePanel()
      }
      .task(id: scene) {
        guard scene == .active else { return }
        for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
          if Task.isCancelled { break }
          if case .removed = update { continue }
          if await LockedPhotoImporter.shared.importPending() {
            engine.refreshThumbnail()
          } else {
            engine.notice("Locked photos pending. Check Photos access and available storage.")
          }
        }
      }
      .fullScreenCover(
        isPresented: $reviewing,
        onDismiss: {
          if scene == .active {
            started = true
            restart()
          }
        }
      ) {
        Gallery(engine: engine)
          .presentationBackground(.black)
          .navigationTransition(.zoom(sourceID: "thumbnail", in: galleryZoom))
      }
      .task {
        engine.refreshThumbnail()
        #if DEBUG
          if GalleryTiming.enabled {
            GalleryTiming.record("start")
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            for run in 1...3 {
              try? await Task.sleep(for: .seconds(2))
              guard !Task.isCancelled, UIApplication.shared.applicationState == .active else {
                GalleryTiming.record("inactive")
                return
              }
              GalleryTiming.record("run " + String(run))
              openGallery()
              for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(100))
                if GalleryTiming.drawn || Task.isCancelled { break }
              }
              try? await Task.sleep(for: .milliseconds(450))
              reviewing = false
            }
            GalleryTiming.record("done")
          }
        #endif
      }
      #endif
  }
  func openGallery() {
    #if LOCKED_CAPTURE
    Task {
      do {
        try await session.openApplication(for: NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture))
      } catch { engine.notice("Unlock to open Silent Camera") }
    }
    #else
    #if DEBUG
      GalleryTiming.tap = CACurrentMediaTime()
      GalleryTiming.drawn = false
    #endif
    engine.pause()
    started = false
    reviewing = true
    #endif
  }
  func restart() {
    focused = nil
    focusLock = false
    focalTask?.cancel()
    focalLabel = nil
    dialTask?.cancel()
    dial = false
    manualSelfieZoom = false
    zoom = requestedZoom ?? (selfieMode ? selfieZoom : settings.lens)
    zoomTarget = zoom
    selectedStop = zoom == 2 ? 2 : settings.lens
    requestedZoom = nil
    editor = nil
    exposure = 0
    engine.configure(settings)
  }
  func cancel() {
    delayed?.cancel()
    countdown = 0
  }
  func beginPress(_ dx: CGFloat) {
    if press == .idle {
      press = .tap
      guard settings.mode == .photo, !locked, timer == 0, engine.ready else { return }
      #if !LOCKED_CAPTURE
      holdTask = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(420))
        guard !Task.isCancelled, press == .tap, settings.mode == .photo, engine.ready,
          scene == .active
        else { return }
        press = .quick
        requestedZoom = zoom
        settings.mode = .video
      }
      #endif
    }
    if press == .tap && settings.mode == .photo && timer == 0 && engine.ready && dx < -48 {
      holdTask?.cancel()
      press = .burst
      holdTask = Task { @MainActor in
        while !Task.isCancelled && press == .burst && scene == .active {
          engine.shutter(burst: true)
          try? await Task.sleep(for: .milliseconds(300))
        }
      }
    }
  }
  func endPress(cancelled: Bool) {
    holdTask?.cancel()
    let action = press
    press = .idle
    switch action {
    case .tap: if !cancelled { shoot() }
    case .quick:
      engine.endVideo()
      requestedZoom = zoom
      settings.mode = .photo
    case .burst: break
    case .idle: break
    }
  }
  func shoot() {
    guard !press.isHolding else { return }
    guard !reviewing && !diagnostics && !panel else { return }
    if countdown > 0 {
      cancel()
      return
    }
    guard engine.ready || engine.recording != nil else { return }
    if timer == 0 || settings.mode == .pano || settings.movie {
      fire()
      return
    }
    countdown = timer
    delayed = Task { @MainActor in
      while countdown > 0 {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        countdown -= 1
      }
      fire()
    }
  }
  func fire() {
    engine.shutter(flash: flash)
    if !settings.movie && settings.mode != .pano {
      blink = true
      withAnimation(.easeOut(duration: 0.22)) { blink = false }
    }
  }
  var finder: some View {
    ZStack {
      LinearGradient(
        colors: [Color(white: 0.13), Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
      Preview(
        engine: engine, shoot: shoot, scale: zoom,
        zoom: {
          if selfieMode { manualSelfieZoom = true }
          setZoom($0)
        },
        hold: { focus($0, $1, true) }
      ) { focus($0, $1, false) }
      if let image = engine.processedPreview {
        GeometryReader { geo in
          Image(uiImage: image).resizable().scaledToFill().frame(
            width: geo.size.width, height: geo.size.height
          ).clipped()
        }.allowsHitTesting(false)
      }
      if grid { AlignmentOverlay().allowsHitTesting(false) }
      if let p = focused {
        GeometryReader { geo in
          Rectangle().stroke(.yellow, lineWidth: 1).frame(width: 74, height: 74)
            .overlay {
              Image(systemName: "sun.max.fill").foregroundStyle(.yellow)
                .offset(x: p.x > geo.size.width - 70 ? -56 : 56, y: -exposure * 30)
            }.position(p)
            .transition(.scale(scale: 1.45, anchor: .center).combined(with: .opacity))
          if focusLock {
            Text("AE/AF LOCK").font(.caption.bold()).foregroundStyle(.black).padding(5)
              .background(.yellow, in: RoundedRectangle(cornerRadius: 4))
              .rotationEffect(.degrees(rotation)).position(
                x: geo.size.width / 2,
                y: rotation.truncatingRemainder(dividingBy: 180) == 0 ? 24 : 59)
          }
        }.allowsHitTesting(false).id(focusID)
      }
      if settings.mode == .pano {
        ZStack {
          Rectangle().fill(.black.opacity(0.45)).frame(height: 70)
          Rectangle().fill(.yellow).frame(height: 1)
          ProgressView(value: Double(engine.sweep ?? 0), total: 8000).tint(.yellow).padding(
            .horizontal
          ).offset(y: 28)
          Image(systemName: "arrow.right").font(.largeTitle.bold())
        }.allowsHitTesting(false)
      }
      if countdown > 0 {
        Text("\(countdown)").font(.system(size: 84, weight: .light)).rotationEffect(
          .degrees(rotation))
      }
      if !engine.message.isEmpty {
        VStack(spacing: 12) {
          Text(engine.message).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
          #if !LOCKED_CAPTURE
          if engine.message.contains("Settings") {
            Button("Open Settings") {
              UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            }.foregroundStyle(.yellow)
          }
          #endif
        }.padding()
      }
      Color.black.opacity(blink ? 1 : 0).allowsHitTesting(false)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 10).onChanged { g in
        guard focused != nil, abs(g.translation.height) > abs(g.translation.width) else { return }
        if exposureStart == nil { exposureStart = exposure }
        exposure = max(-2, min(2, (exposureStart ?? 0) - g.translation.height / 85))
      }.onEnded { _ in exposureStart = nil })
  }
  func focus(_ p: CGPoint, _ point: CGPoint, _ hold: Bool) {
    if editor == .flash {
      editor = nil
      return
    }
    if dial {
      withAnimation { dial = false }
      return
    }
    let id = UUID()
    withAnimation(.easeOut(duration: 0.2)) {
      focusID = id
      focused = p
      focusLock = hold
    }
    engine.adjust(point: point, lock: hold)
    if !hold {
      DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
        if focusID == id { withAnimation { focused = nil } }
      }
    }
  }
  func choose(_ mode: CameraMode) {
    guard !locked, mode != settings.mode else { return }
    let direction: CGFloat = mode.center < settings.mode.center ? -1 : 1
    withAnimation(.easeOut(duration: 0.15)) { modeOffset = direction * 13 }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      if settings.mode == mode { withAnimation(.smooth(duration: 0.42)) { modeOffset = 0 } }
    }
    withAnimation(.spring(duration: 0.48, bounce: 0.29)) {
      dial = false
      settings.forceWide = false
      if settings.mode == .photo && settings.lens == 3 { settings.lens = 1 }
      settings.mode = mode
      if mode == .pano {
        settings.front = false
        settings.lens = 1
        settings.ratio = .full
      }
      if mode == .portrait || mode == .cinematic { settings.lens = 1 }
    }
  }
  func setZoom(_ value: CGFloat, animated: Bool = false) {
    if !animated { focalLabel = nil }
    if settings.mode == .photo && settings.lens == 3 && value < 2.98 {
      requestedZoom = max(0.5, value)
      settings.lens = 1
      return
    }
    let target = engine.domain.clamp(value)
    zoomTarget = target
    selectedStop = engine.domain.nearestStop(target)
    if !animated || !engine.ready { zoom = target }
    engine.zoom(to: target, animated: animated)
  }
  func selectLens(_ n: CGFloat) {
    guard !dial else { return }
    focalTask?.cancel()
    focalLabel = nil
    if !engine.domain.continuous {
      let physical: CGFloat = n == 2 ? 1 : n
      if settings.lens != physical {
        guard engine.recording == nil else { return }
        requestedZoom = n
        settings.forceWide = false
        settings.lens = physical
        return
      }
    }
    var target = n
    if n == 1 && settings.mode == .photo {
      target = selectedStop == 1 ? ZoomDomain.focalStep(zoomTarget) : 1
      focalLabel = Int((target * 24).rounded())
      hideFocalChoices()
    }
    setZoom(target, animated: true)
  }
  func hideFocalChoices() {
    focalTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(2500))
      if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { focalLabel = nil } }
    }
  }
  func dismissDialSoon() {
    dialTask?.cancel()
    dialTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1300))
      if !Task.isCancelled && dialStart == nil {
        withAnimation(.snappy(duration: 0.24)) { dial = false }
      }
    }
  }
  func closePanel() {
    panel = false
    selection = nil
  }
  var header: some View {
    HStack(spacing: 3) {
      if press == .burst {
        Text("Burst").bold().rotationEffect(.degrees(rotation))
      } else if settings.mode == .pano {
        Text("Hold upright and pan slowly").font(.subheadline.weight(.medium))
      } else if let start = engine.recording {
        TimelineView(.periodic(from: start, by: 1)) { context in
          let s = Int(context.date.timeIntervalSince(start))
          Text(String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
            .monospacedDigit().bold().padding(6).background(.red, in: Capsule()).rotationEffect(
              .degrees(rotation))
        }
      } else {
        Button {
          openEditor(.flash)
        } label: {
          Image(systemName: settings.front ? FlashChoice.off.symbol : lightChoice.symbol)
            .foregroundStyle(!settings.front && lightChoice == .on ? Color.yellow : .white)
            .frame(width: 41, height: 41).rotationEffect(.degrees(rotation))
        }.disabled(settings.front).accessibilityLabel("Flash").accessibilityValue(
          lightChoice.rawValue)
        if settings.movie {
          Button {
            selection = "Format"
            panel = true
          } label: {
            VStack(spacing: 0) {
              Text(settings.useHD ? "HD" : "4K").font(.system(size: 13, weight: .semibold))
              Text("\(settings.rate)").font(.system(size: 10, weight: .medium))
            }.frame(width: 41, height: 41).rotationEffect(.degrees(rotation))
          }.accessibilityLabel("Video format").disabled(settings.mode != .video)
          if settings.mode.audio && !engine.microphone {
            Image(systemName: "mic.slash.fill").rotationEffect(.degrees(rotation))
          }
        } else {
          Button {
            selection = "Timer"
            panel = true
          } label: {
            Image(systemName: "timer").frame(width: 41, height: 41).rotationEffect(
              .degrees(rotation)
            )
            .foregroundStyle(timer > 0 ? Color.yellow : .white)
          }.accessibilityLabel("Timer")
          Button {
            openEditor(.styles)
          } label: {
            StyleGlyph().frame(width: 19, height: 21).frame(width: 41, height: 41)
              .foregroundStyle(
                !effects.styleAdjusted && editor != .styles ? Color.white : .yellow
              ).rotationEffect(
                .degrees(rotation))
          }.accessibilityLabel("Styles")
          if effects.filter != .original {
            Button {
              selection = "Filter"
              panel = true
            } label: {
              Image(systemName: "camera.filters").foregroundStyle(.yellow).frame(
                width: 41, height: 41
              ).rotationEffect(.degrees(rotation))
            }.accessibilityLabel("Filter")
          }
        }
      }
    }.font(.system(size: 18, weight: .medium)).shadow(radius: 2, y: 1)
  }
  var showTelephoto: Bool {
    settings.mode == .photo && !dial && editor == nil && engine.ready
      && zoomTarget == 3 && abs(zoom - 3) < 0.02 && engine.domain.stops.contains(3)
      && ["Wide", "Ultra Wide"].contains(engine.activeLens) && engine.domain.continuous
  }
  var lenses: some View {
    let stops = engine.domain.stops
    let anchor = stops.firstIndex(of: selectedStop) ?? 0
    return ZStack(alignment: .bottom) {
      if showTelephoto {
        Button("Use Telephoto") { settings.lens = 3 }
          .font(.system(size: 13, weight: .medium)).padding(.horizontal, 15).frame(height: 38)
          .background(.black.opacity(0.6), in: Capsule()).offset(y: -48)
      }
      if focalLabel != nil && !dial && settings.mode == .photo {
        HStack(spacing: 4) {
          ForEach([24, 28, 35], id: \.self) { mm in
            Button("\(mm) mm") {
              focalTask?.cancel()
              focalLabel = mm
              setZoom(CGFloat(mm) / 24, animated: true)
              hideFocalChoices()
            }.foregroundStyle(focalLabel == mm ? Color.yellow : .white)
              .font(.system(size: 13, weight: .medium)).frame(width: 65, height: 38)
          }
        }.background(.black.opacity(0.6), in: Capsule()).offset(y: -48)
      }
      if dial {
        ZoomWheel(value: zoom, rotation: rotation, domain: engine.domain)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      } else {
        ZStack {
          Circle().fill(.black.opacity(0.47)).frame(width: 38, height: 38)
          ForEach(Array(stops.enumerated()), id: \.element) { index, n in
            let selected = n == selectedStop
            Button {
              selectLens(n)
            } label: {
              Group {
                if selected, n == 1, let mm = focalLabel {
                  VStack(spacing: -2) {
                    Text(String(mm)).font(.system(size: 13, weight: .semibold))
                    Text("MM").font(.system(size: 9, weight: .semibold))
                  }
                } else {
                  Text(selected ? zoomLabel(zoomTarget) + "×" : zoomLabel(n)).font(
                    .system(size: 14, weight: .medium))
                }
              }.foregroundStyle(selected ? Color.yellow : .white)
                .shadow(radius: 1).rotationEffect(.degrees(rotation))
                .frame(width: 38, height: 38).contentShape(Circle())
            }.accessibilityLabel("Zoom " + zoomLabel(n))
              .accessibilityValue(selected ? zoomLabel(zoom) + "×" : "")
              .accessibilityAddTraits(selected ? .isSelected : [])
              .offset(x: CGFloat(index - anchor) * 39)
          }
        }.animation(.smooth(duration: 0.21), value: anchor)
      }
    }.frame(maxWidth: .infinity).frame(
      height: dial ? 125 : focalLabel == nil && !showTelephoto ? 44 : 90, alignment: .bottom
    ).clipped()
      .contentShape(Rectangle())
      .simultaneousGesture(
        LongPressGesture(minimumDuration: 0.3).onEnded { _ in
          focalLabel = nil
          withAnimation(.snappy(duration: 0.24)) { dial = true }
          dismissDialSoon()
        }
      )
      .simultaneousGesture(
        DragGesture(minimumDistance: 6).onChanged { g in
          guard dial else { return }
          if dialStart == nil {
            dialStart = zoom
            dialTask?.cancel()
          }
          setZoom((dialStart ?? zoom) * exp(-g.translation.width / 108))
        }.onEnded { _ in
          dialStart = nil
          if dial { dismissDialSoon() }
        })
  }
  func ring(_ active: Bool) -> some View {
    Circle().strokeBorder(Color.yellow.opacity(active ? 1 : 0), lineWidth: 1.6)
      .padding(2.2).animation(.easeInOut(duration: 0.18), value: active)
  }
  var controls: some View {
    ZStack {
      if !locked {
        HStack {
          if (engine.macroActive || engine.macroDisabled) && !settings.front {
            Button {
              if engine.supportsWideLock {
                engine.setMacroDisabled(!engine.macroDisabled)
              } else {
                requestedZoom = zoom
                settings.lens = 1
                settings.forceWide.toggle()
              }
            } label: {
              MacroGlyph(disabled: engine.macroDisabled)
                .foregroundStyle(engine.macroDisabled ? Color.white : .yellow)
                .frame(width: 21, height: 21).rotationEffect(.degrees(rotation))
                .frame(width: 48, height: 48).background(.white.opacity(0.13), in: Circle())
                .overlay { ring(!engine.macroDisabled) }
            }.accessibilityLabel("Auto Macro").accessibilityValue(
              engine.macroDisabled ? "Off" : "Automatic")
          } else if !settings.movie && settings.mode != .pano {
            Button {
              choose(settings.mode == .portrait ? .photo : .portrait)
            } label: {
              Image(systemName: "f.cursive").rotationEffect(.degrees(rotation)).frame(
                width: 48, height: 48
              )
              .foregroundStyle(settings.mode == .portrait ? Color.yellow : .white)
              .background(.white.opacity(0.13), in: Circle())
            }.accessibilityLabel("Depth")
          }
          Spacer()
          Button {
            dial = false
            panel = true
          } label: {
            VStack(spacing: 3) {
              ForEach(0..<2, id: \.self) { _ in
                HStack(spacing: 2) {
                  ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 4.4, height: 4.4) }
                }
              }
            }.rotationEffect(.degrees(rotation)).frame(width: 48, height: 48).background(
              .gray.opacity(0.26), in: Circle()
            )
            .background(.black.opacity(0.3), in: Circle())
            .overlay { ring(highlightControls) }
          }.accessibilityLabel("Camera Controls")
        }
      }
      Group {
        let stop = engine.recording != nil || engine.sweep != nil
        ZStack {
          Circle().fill(.gray.opacity(0.25)).overlay(
            Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.7)
          ).frame(width: 80, height: 80)
          RoundedRectangle(cornerRadius: stop ? 7 : 34).fill(settings.movie ? Color.red : .white)
            .frame(width: stop ? 32 : 68, height: stop ? 32 : 68)
        }.animation(.easeInOut(duration: 0.2), value: stop)
      }
      .scaleEffect(shutterDown ? 0.91 : 1)
      .animation(.easeOut(duration: 0.11), value: shutterDown)
      .contentShape(Circle())
      .gesture(
        DragGesture(minimumDistance: 0).updating($shutterDown) { _, down, _ in down = true }
          .onChanged { g in beginPress(g.translation.width) }
          .onEnded { g in
            endPress(
              cancelled: press == .tap && hypot(g.translation.width, g.translation.height) > 48)
          }
      )
      .onChange(of: shutterDown) { _, down in
        if !down && press != .idle { endPress(cancelled: true) }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { shoot() }
      .accessibilityLabel(
        countdown > 0
          ? "Cancel timer"
          : settings.mode == .pano
            ? (engine.sweep == nil ? "Start panorama" : "Stop panorama")
            : engine.recording != nil ? "Stop recording" : settings.movie ? "Record" : "Take photo")
    }
  }
  var bottom: some View {
    HStack(spacing: 8) {
      Button(action: openGallery) {
        ZStack {
          Circle().fill(.white.opacity(0.14))
          #if LOCKED_CAPTURE
          Image(systemName: "lock.fill")
          #else
          if let thumb = engine.thumbnail {
            Image(uiImage: thumb).resizable().scaledToFill()
          } else {
            Image(systemName: "photo")
          }
          #endif
        }.frame(width: 48, height: 48).clipShape(Circle()).rotationEffect(.degrees(rotation))
      }.matchedTransitionSource(id: "thumbnail", in: galleryZoom).accessibilityLabel("Open photos")
      modes
      Button {
        withAnimation(.easeInOut(duration: 0.36)) { flip += 180 }
        settings.forceWide = false
        settings.front.toggle()
        settings.lens = 1
        dial = false
      } label: {
        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 21, weight: .medium))
          .rotationEffect(.degrees(flip + rotation)).frame(width: 48, height: 48)
          .background(.white.opacity(0.13), in: Circle())
      }.disabled(settings.mode == .pano).accessibilityLabel("Switch camera")
    }
  }
  var modes: some View {
    let swipe = self.swipe + stripDrag
    return GeometryReader { geo in
      ZStack {
        Capsule().fill(.white.opacity(0.08))
        Capsule().fill(
          LinearGradient(
            colors: [.white.opacity(0.12), .white.opacity(0.045), .white.opacity(0.1)],
            startPoint: .top, endPoint: .bottom)
        ).overlay(
          Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.7)
        )
        .frame(width: settings.mode.width + 10, height: 40).offset(x: modeOffset + swipe * 0.4)
        ForEach(CameraMode.visible, id: \.self) { mode in
          Button {
            choose(mode)
          } label: {
            Text(mode.rawValue).font(.system(size: 14, weight: .medium)).tracking(0.25)
              .foregroundStyle(mode == settings.mode ? Color.yellow : .white)
              .frame(width: mode.width, height: 48).contentShape(Rectangle())
          }.accessibilityAddTraits(mode == settings.mode ? .isSelected : []).offset(x: mode.center - settings.mode.center + swipe)
            .accessibilityHidden(abs(mode.center - settings.mode.center) > geo.size.width / 2 + 15)
        }
      }.frame(width: geo.size.width, height: 48)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .white.opacity(0.1), location: 0), .init(color: .white, location: 0.13),
              .init(color: .white, location: 0.87), .init(color: .white.opacity(0.1), location: 1),
            ], startPoint: .leading, endPoint: .trailing))
    }.frame(height: 48).clipShape(Capsule()).contentShape(Capsule())
      .highPriorityGesture(
        DragGesture(minimumDistance: 7, coordinateSpace: .global)
          .updating($stripDrag) { g, drag, _ in
            if abs(g.translation.width) > abs(g.translation.height) { drag = g.translation.width }
          }
          .onEnded { g in
            guard abs(g.translation.width) > abs(g.translation.height) else { return }
            choose(
              settings.mode.dragDestination(
                distance: g.translation.width, predicted: g.predictedEndTranslation.width))
          })
  }
  var controlPanel: some View {
    VStack(spacing: 16) {
      Button(action: closePanel) {
        Capsule().fill(.white.opacity(0.45)).frame(width: 38, height: 4).frame(
          width: 100, height: 44
        ).contentShape(Rectangle())
      }
      .accessibilityLabel("Dismiss Camera Controls")
      if let selection {
        Text(selection.uppercased()).tracking(1).font(.subheadline)
        HStack(spacing: 18) {
          switch selection {
          case "Filter":
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 20) {
                ForEach(PhotoEffects.Filter.allCases, id: \.self) { v in
                  Button(v.rawValue) { effects.filter = v }.foregroundStyle(
                    effects.filter == v ? Color.yellow : .white)
                }
              }
            }
          case "Depth":
            Button(settings.mode == .portrait ? "On" : "Off") {
              choose(settings.mode == .portrait ? .photo : .portrait)
            }.foregroundStyle(settings.mode == .portrait ? Color.yellow : .white)
            Slider(value: $effects.blurStrength, in: 0.2...2).tint(.yellow).disabled(
              settings.mode != .portrait)
          case "Timer":
            ForEach([0, 3, 5, 10], id: \.self) { t in
              Button(t == 0 ? "Off" : "\(t)s") {
                timer = t
                closePanel()
              }.foregroundStyle(t == timer ? Color.yellow : .white)
            }
          case "Aspect":
            ForEach(Ratio.allCases, id: \.self) { r in
              Button(r.rawValue) {
                settings.ratio = r
                closePanel()
              }.foregroundStyle(settings.ratio == r ? Color.yellow : .white)
            }
          case "Format":
            Button(settings.hd ? "HD" : "4K") { settings.hd.toggle() }
            Button("\(settings.fps) FPS") { settings.fps = settings.fps == 30 ? 60 : 30 }
          default:
            Text(String(format: "%+.1f", exposure)).monospacedDigit()
            Slider(value: $exposure, in: -2...2).tint(.yellow)
            Button("Reset") { exposure = 0 }
          }
        }.padding(20)
        Button("Done") { closePanel() }.padding()
      } else {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 22) {
          tile("Flash", lightChoice.symbol, lightChoice != .off) { openEditor(.flash) }.disabled(
            settings.front)
          tile("Grid", "grid", grid) { grid.toggle() }
          if !settings.movie && settings.mode != .pano {
            tile("Aspect", "aspectratio", settings.ratio != .full) { selection = "Aspect" }
            tile("Timer", "timer", timer > 0) { selection = "Timer" }
          } else if settings.mode == .video {
            tile("Format", "video") { selection = "Format" }
          }
          tile("Exposure", "plusminus", exposure != 0) { selection = "Exposure" }
          if !settings.movie && settings.mode != .pano {
            tile("Styles", "square.3.layers.3d", effects.styleAdjusted) {
              openEditor(.styles)
            }
            tile("Filter", "camera.filters", effects.filter != .original) { selection = "Filter" }
            tile("Depth", "f.cursive", settings.mode == .portrait) { selection = "Depth" }
          }
          tile("Details", "info.circle") { diagnostics = true }
        }.padding(.horizontal, 20).padding(.bottom, 32)
      }
    }.frame(maxWidth: .infinity).background(
      .ultraThinMaterial, in: RoundedRectangle(cornerRadius: 48)
    )
    .overlay(RoundedRectangle(cornerRadius: 48).strokeBorder(.white.opacity(0.18), lineWidth: 1))
    .animation(.smooth(duration: 0.24), value: selection)
  }
  func tile(_ name: String, _ icon: String, _ active: Bool = false, _ action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      VStack(spacing: 9) {
        Group {
          if name == "Styles" {
            StyleGlyph().frame(width: 27, height: 30)
          } else if name == "Aspect" {
            Text(settings.ratio == .full ? "4:3" : settings.ratio.rawValue).font(
              .system(size: 15, weight: .medium)
            ).padding(6).overlay(RoundedRectangle(cornerRadius: 6).stroke(lineWidth: 1.5))
          } else {
            Image(systemName: icon).font(.system(size: 25, weight: .light))
          }
        }.frame(width: 68, height: 68)
          .background(.black.opacity(0.46), in: Circle())
        Text(name.uppercased()).font(.system(size: 13, weight: .medium)).tracking(0.7)
      }.rotationEffect(.degrees(rotation)).frame(width: 100, height: 102).foregroundStyle(
        active ? Color.yellow : .white)
    }.accessibilityLabel(name)
  }
}

struct CameraLayout {
  let width: CGFloat
  let height: CGFloat
  var inset: CGFloat { min(34, max(12, (width - 325) / 2)) }
  var bottom: CGFloat { height - (height > 760 ? 58 : 34) }
  var shutter: CGFloat { bottom - (height > 760 ? 96 : 82) }
  var lenses: CGFloat { shutter - 92 }
  var header: CGFloat { height > 760 ? 82 : 34 }
  func center(for h: CGFloat) -> CGFloat {
    let end = min(bottom - 40, shutter - 56 + max(0, h - width * 4 / 3) * 0.64)
    return max(h / 2, end - h / 2)
  }
}
extension CameraMode {
  func dragDestination(distance: CGFloat, predicted: CGFloat) -> Self {
    guard abs(distance) > 14 else { return self }
    let delta = distance + min(30, max(-30, (predicted - distance) * 0.22))
    let target = center - delta
    let nearest = Self.visible.min { abs($0.center - target) < abs($1.center - target) } ?? self
    if nearest == self && abs(delta) > 31 { return adjacent(distance < 0 ? 1 : -1) }
    return nearest
  }
  var width: CGFloat {
    switch self {
    case .timeLapse: return 115.3
    case .slow: return 87.3
    case .cinematic: return 107.7
    case .video: return 74.3
    case .photo: return 79.7
    case .portrait: return 99.7
    case .pano: return 70.7
    }
  }
  var center: CGFloat {
    Self.visible.prefix(while: { $0 != self }).reduce(width / 2) { $0 + $1.width }
  }
}
enum CapturePress {
  case idle, tap, quick, burst
  var isHolding: Bool { self == .quick || self == .burst }
}
func zoomLabel(_ value: CGFloat) -> String {
  if value == 0.5 { return ".5" }
  return value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
}
struct ZoomWheel: View {
  let value: CGFloat
  let rotation: Double
  let domain: ZoomDomain
  var body: some View {
    Canvas { ctx, size in
      let r: CGFloat = 216
      ctx.translateBy(x: size.width / 2, y: r)
      ctx.fill(
        Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
        with: .color(.black.opacity(0.64)))
      for i in 5...150 {
        let n = CGFloat(i) / 10
        guard n >= domain.lower && n <= domain.upper else { continue }
        let angle = log(n / value) * 0.5
        if n > 4 && !i.isMultiple(of: 2) { continue }
        guard abs(angle) < 1.16 else { continue }
        var tick = ctx
        tick.rotate(by: .radians(angle))
        let major = i % 10 == 0 || i == 5
        tick.fill(
          Path(CGRect(x: 0, y: -r + 5, width: major ? 1.3 : 0.6, height: major ? 16 : 10)),
          with: .color(.white.opacity(major ? 0.9 : 0.45)))
        if major && abs(angle) > 0.17 && (i <= 40 || i % 20 == 0) {
          tick.translateBy(x: 0, y: -r + 38)
          tick.rotate(by: .degrees(rotation))
          tick.draw(Text(zoomLabel(n)).font(.system(size: 14)), at: .zero)
          if let mm = [5: 13, 10: 24, 30: 77][i] {
            tick.draw(
              Text(String(mm) + "MM").foregroundColor(.white.opacity(0.46)).font(.system(size: 10)),
              at: CGPoint(x: 0, y: 15))
          }
        }
      }
      ctx.draw(Text("▾").foregroundColor(.yellow), at: CGPoint(x: 0, y: -r + 8))
      ctx.translateBy(x: 0, y: -r + 38)
      ctx.rotate(by: .degrees(rotation))
      let mm = Int((value * (value >= 3 ? 77 / 3 : value < 1 ? 26 : 24)).rounded())
      ctx.draw(
        Text(String(mm) + "MM").font(.system(size: 10)).foregroundColor(.yellow),
        at: CGPoint(x: 0, y: 15))
      ctx.draw(
        Text(zoomLabel(value) + "×").font(.system(size: 14, weight: .medium)).foregroundColor(
          .yellow), at: .zero)
    }.frame(height: 125)
  }
}

struct MacroGlyph: View {
  let disabled: Bool
  var body: some View {
    Canvas { c, size in
      c.scaleBy(x: size.width / 22, y: size.height / 22)
      var p = Path()
      p.move(to: CGPoint(x: 5, y: 2))
      for (x, y) in [(8, 4), (11, 1), (14, 4), (17, 2), (17, 7)] {
        p.addLine(to: CGPoint(x: x, y: y))
      }
      p.addCurve(
        to: CGPoint(x: 5, y: 7), control1: CGPoint(x: 17, y: 15), control2: CGPoint(x: 5, y: 15))
      p.closeSubpath()
      for sign: CGFloat in [-1, 1] {
        p.move(to: CGPoint(x: 11, y: 21))
        p.addQuadCurve(
          to: CGPoint(x: 11 + sign * 9, y: 13), control: CGPoint(x: 11 + sign * 8, y: 21))
        p.addQuadCurve(to: CGPoint(x: 11, y: 21), control: CGPoint(x: 11, y: 13))
      }
      c.fill(p, with: .foreground)
      if disabled {
        var line = Path()
        line.move(to: CGPoint(x: 1, y: 1))
        line.addLine(to: CGPoint(x: 21, y: 21))
        c.stroke(line, with: .color(.black), lineWidth: 3)
        c.stroke(line, with: .foreground, lineWidth: 1.5)
      }
    }
  }
}

struct StyleGlyph: View {
  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 20, y: size.height / 22)
      for i in 0...2 {
        let x = CGFloat(1 + i * 5)
        let y = CGFloat(6 - i * 2)
        var p = Path()
        p.move(to: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x + 8, y: y + 5))
        p.addLine(to: CGPoint(x: x + 8, y: y + 15))
        if i == 0 {
          p.addLine(to: CGPoint(x: x, y: y + 10))
          p.closeSubpath()
        } else {
          p.addLine(to: CGPoint(x: x + 3, y: y + 12))
        }
        context.stroke(
          p, with: .foreground,
          style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
      }
    }
  }
}

extension Viewfinder {
  var flashEditor: some View {
    VStack(spacing: 10) {
      ZStack {
        Text("FLASH").font(.caption.weight(.semibold)).tracking(1)
        HStack {
          Button {
            editor = nil
          } label: {
            Image(systemName: "chevron.left").frame(width: 42, height: 42).background(
              .black.opacity(0.24), in: Circle())
          }.accessibilityLabel("Dismiss Flash")
          Spacer()
        }
      }
      Text(lightChoice.rawValue).font(.title)
      HStack(spacing: 18) {
        ForEach([FlashChoice.auto, .on, .off], id: \.self) { option in
          Button {
            selectFlash(option)
          } label: {
            Image(systemName: option.symbol).font(.system(size: 25)).rotationEffect(
              .degrees(rotation)
            )
            .frame(width: 58, height: 48).foregroundStyle(
              lightChoice == option ? Color.yellow : .white)
          }.accessibilityLabel("Flash " + option.rawValue)
            .accessibilityAddTraits(lightChoice == option ? .isSelected : [])
        }
      }
    }.padding(.horizontal, 20).frame(height: 192)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 46))
      .overlay(RoundedRectangle(cornerRadius: 46).strokeBorder(.white.opacity(0.18)))
  }
  var styleChooser: some View {
    let styles = PhotoEffects.Style.allCases
    let current = styles.firstIndex(of: effects.style) ?? 0
    return VStack {
      Spacer()
      Text(effects.style.rawValue.uppercased()).font(.system(size: 13, weight: .medium))
        .tracking(0.5).foregroundStyle(.black).padding(.horizontal, 9).padding(.vertical, 5)
        .background(.yellow, in: RoundedRectangle(cornerRadius: 6))
        .rotationEffect(.degrees(rotation))
      HStack(spacing: 1) {
        ForEach(styles, id: \.self) { style in
          Button {
            effects.selectStyle(style)
          } label: {
            Circle().fill(.white.opacity(style == effects.style ? 1 : 0.45)).frame(
              width: 8, height: 8
            )
            .frame(width: 22, height: 36).contentShape(Rectangle())
          }.accessibilityLabel(style.rawValue).accessibilityAddTraits(
            style == effects.style ? .isSelected : [])
        }
      }
    }.frame(maxWidth: .infinity).contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 10).updating($styleDrag) { g, v, _ in
          if abs(g.translation.width) > abs(g.translation.height) {
            v = max(-180, min(180, g.translation.width))
          }
        }.onEnded { g in
          let t = g.translation
          if abs(t.width) > max(20, abs(t.height)) {
            let next = min(styles.count - 1, max(0, current + (t.width < 0 ? 1 : -1)))
            if next != current { effects.selectStyle(styles[next]) }
          } else if t.height > 60 {
            editor = nil
          }
        }
      )
      .animation(.smooth(duration: 0.2), value: effects.style)
      .sensoryFeedback(.selection, trigger: effects.style)
  }
  var styleEditor: some View {
    HStack(spacing: 4) {
      Button {
        editor = nil
      } label: {
        Image(systemName: "xmark").frame(width: 44, height: 48)
      }.accessibilityLabel("Dismiss Styles")
      StyleAdjustment(name: "Tone", value: $effects.tone)
      StyleAdjustment(name: "Warmth", value: $effects.warmth)
      Button {
        effects.selectStyle(.standard)
      } label: {
        Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 48)
      }.accessibilityLabel("Reset Styles")
    }.padding(.horizontal, 4).frame(height: 68)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
      .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.2)))
  }
}

// Reveal the adjacent page edges without stretching the camera image.
private struct StylePages: Shape {
  var enabled: Bool
  var offset: CGFloat
  var animatableData: CGFloat {
    get { offset }
    set { offset = newValue }
  }
  func path(in rect: CGRect) -> Path {
    guard enabled else { return Path(rect) }
    let page = rect.insetBy(dx: 17, dy: 0)
    var path = Path()
    for index in -1...1 {
      let x = CGFloat(index) * (page.width + 7) + offset
      path.addRoundedRect(in: page.offsetBy(dx: x, dy: 0), cornerSize: CGSize(width: 16, height: 16))
    }
    return path
  }
}

private struct StyleAdjustment: View {
  let name: String
  @Binding var value: Double
  @State private var start: Double?
  var body: some View {
    VStack(spacing: 2) {
      Text(name.uppercased()).font(.caption2).foregroundStyle(.secondary)
      Text(String(Int(value))).font(.system(size: 14, weight: .medium, design: .monospaced))
      HStack(spacing: 4) {
        ForEach(-5...5, id: \.self) { i in
          Capsule().fill(i == Int((value / 20).rounded()) ? Color.yellow : .white)
            .frame(width: 2, height: i % 5 == 0 ? 10 : 5)
        }
      }
    }.frame(maxWidth: .infinity).frame(height: 60).contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1).onChanged { g in
          if start == nil { start = value }
          value = min(100, max(-100, (start ?? 0) + g.translation.width - g.translation.height))
            .rounded()
        }.onEnded { _ in start = nil }
      )
      .onTapGesture(count: 2) { value = 0 }
      .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(
        String(Int(value))
      )
      .accessibilityAdjustableAction { direction in
        value = min(100, max(-100, value + (direction == .increment ? 5 : -5)))
      }
  }
}
