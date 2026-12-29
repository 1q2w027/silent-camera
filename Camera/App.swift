import AVFoundation
import AVKit
import CoreMotion
import SwiftUI

@main struct SilentApp: App {
  var body: some Scene { WindowGroup { Viewfinder().preferredColorScheme(.dark) } }
}

class CameraView: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
  var shoot: () -> Void = {}
  var focus: (CGPoint, CGPoint) -> Void = { _, _ in }
  var zoom: (CGFloat) -> Void = { _ in }
  var scale: CGFloat = 1
  override init(frame: CGRect) {
    super.init(frame: frame)
    preview.videoGravity = .resizeAspectFill
    addInteraction(
      AVCaptureEventInteraction { [weak self] event in
        if event.phase == .began { self?.shoot() }
      })
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
    addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch)))
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func tap(_ g: UITapGestureRecognizer) {
    let p = g.location(in: self)
    focus(p, preview.captureDevicePointConverted(fromLayerPoint: p))
  }
  @objc func pinch(_ g: UIPinchGestureRecognizer) {
    scale = min(12, max(1, scale * g.scale))
    zoom(scale)
    g.scale = 1
  }
}

struct Preview: UIViewRepresentable {
  let engine: Engine
  let shoot: () -> Void
  let focus: (CGPoint, CGPoint) -> Void
  func makeUIView(context: Context) -> CameraView {
    let view = CameraView()
    view.preview.session = engine.session
    view.zoom = { [weak engine] value in engine?.adjust(zoom: value) }
    return view
  }
  func updateUIView(_ view: CameraView, context: Context) {
    view.shoot = shoot
    view.focus = focus
    if let c = view.preview.connection, c.isVideoRotationAngleSupported(90) {
      c.videoRotationAngle = 90
    }
    if !engine.ready { view.scale = 1 }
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

struct Viewfinder: View {
  @StateObject var engine = Engine()
  @Environment(\.scenePhase) var scene
  @State var settings = Settings()
  @State var grid = false
  @State var timer = 0
  @State var countdown = 0
  @State var delayed: Task<Void, Never>?
  @State var focused: CGPoint?
  @State var exposure: Double = 0
  @State var blink = false
  @State var diagnostics = false
  @State var reviewing = false
  @State private var thumbnailFrame = CGRect.zero
  @State var torch = false
  @State var started = false
  var locked: Bool { engine.recording != nil || countdown > 0 }
  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      let height = min(w * engine.aspect, h - 8)
      ZStack {
        Color.black.ignoresSafeArea()
        VStack(spacing: 0) {
          Spacer().frame(height: max(0, min(66, (h - height - 148) / 2 + 24)))
          finder.frame(width: w, height: height).clipped()
            .overlay {
              if reviewing { Rectangle().fill(.regularMaterial) }
            }
          Spacer(minLength: 0)
        }
        VStack(spacing: 0) {
          header
          Spacer()
          if !settings.front && !locked { lenses.padding(.bottom, 14) }
          controls
          modes.padding(.top, 12)
        }.padding(.vertical, 6)
      }.simultaneousGesture(
        DragGesture(minimumDistance: 40).onEnded { g in
          if abs(g.translation.width) > abs(g.translation.height) * 2 && !locked {
            settings.movie = g.translation.width > 0
          }
        })
    }
    .foregroundStyle(.white).buttonStyle(.plain).statusBarHidden()
    .onChange(of: settings) { _, _ in restart() }
    .onChange(of: scene, initial: true) { _, phase in
      if phase == .active && !started && !reviewing {
        started = true
        restart()
      }
      if phase == .background {
        DisplayImages.clear()
        started = false
        cancel()
        engine.pause()
      }
    }
    .alert("Camera details", isPresented: $diagnostics) {
      Button("OK") {}
    } message: {
      Text([engine.report, engine.lastDimensions].filter { !$0.isEmpty }.joined(separator: "\n"))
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
      Gallery(engine: engine, source: thumbnailFrame)
        .preferredColorScheme(.light)
        .presentationBackground(.clear)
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
  }
  func openGallery() {
    #if DEBUG
      GalleryTiming.tap = CACurrentMediaTime()
      GalleryTiming.drawn = false
    #endif
    engine.pause()
    started = false
    var transition = Transaction()
    transition.disablesAnimations = true
    withTransaction(transition) { reviewing = true }
  }
  func restart() {
    focused = nil
    torch = false
    exposure = 0
    engine.configure(settings)
  }
  func cancel() {
    delayed?.cancel()
    countdown = 0
  }
  func shoot() {
    guard !reviewing && !diagnostics else { return }
    if countdown > 0 {
      cancel()
      return
    }
    guard engine.ready || engine.recording != nil else { return }
    if timer == 0 || settings.movie {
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
    engine.shutter()
    if !settings.movie {
      blink = true
      withAnimation(.easeOut(duration: 0.22)) { blink = false }
    }
  }
  var finder: some View {
    ZStack {
      LinearGradient(
        colors: [Color(white: 0.13), Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
      Preview(engine: engine, shoot: shoot) { p, point in
        focused = p
        engine.adjust(point: point)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if focused == p { focused = nil } }
      }
      if grid { AlignmentOverlay().allowsHitTesting(false) }
      if let p = focused {
        Rectangle().stroke(.yellow, lineWidth: 1).frame(width: 74, height: 74)
          .overlay(alignment: .trailing) {
            Image(systemName: "sun.max.fill").foregroundStyle(.yellow).offset(
              x: 26, y: -exposure * 14)
          }.position(p).allowsHitTesting(false)
        Slider(value: $exposure, in: -2...2).tint(.yellow).frame(width: 160)
          .onChange(of: exposure) { _, v in engine.adjust(exposure: Float(v)) }.offset(y: 90)
      }
      if countdown > 0 { Text("\(countdown)").font(.system(size: 84, weight: .light)) }
      if !engine.message.isEmpty {
        VStack(spacing: 12) {
          Text(engine.message).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
          if engine.message.contains("Settings") {
            Button("Open Settings") {
              UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            }.foregroundStyle(.yellow)
          }
        }.padding()
      }
      Color.black.opacity(blink ? 1 : 0).allowsHitTesting(false)
    }
  }
  var header: some View {
    HStack {
      Button {
        engine.toggleLight { torch = $0 }
      } label: {
        Image(systemName: torch ? "bolt.fill" : "bolt.slash.fill").foregroundStyle(
          torch ? .yellow : .white
        ).frame(width: 44, height: 44).glass()
      }.accessibilityLabel("Continuous light").disabled(settings.front)
      Spacer()
      if let start = engine.recording {
        TimelineView(.periodic(from: start, by: 1)) { context in
          let s = max(0, Int(context.date.timeIntervalSince(start)))
          Text(String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
            .monospacedDigit().bold().padding(.horizontal, 10).padding(.vertical, 5).background(
              .red, in: Capsule())
        }
      } else if settings.movie {
        HStack(spacing: 14) {
          if !engine.microphone { Image(systemName: "mic.slash.fill").foregroundStyle(.yellow) }
          Button(settings.hd ? "HD" : "4K") { settings.hd.toggle() }
          Button("\(settings.fps)") { settings.fps = settings.fps == 30 ? 60 : 30 }
        }.font(.subheadline.bold()).padding(.horizontal, 16).frame(height: 40).glass()
      } else if timer > 0 {
        Label("\(timer)s", systemImage: "timer").foregroundStyle(.yellow)
      }
      Spacer()
      Menu {
        Toggle("Grid and Level", isOn: $grid)
        if !settings.movie {
          Picker("Aspect ratio", selection: $settings.ratio) {
            ForEach(Ratio.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          Picker("Timer", selection: $timer) {
            ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "Off" : "\($0)s").tag($0) }
          }
        }
        Button("Camera details", systemImage: "info.circle") { diagnostics = true }
      } label: {
        Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44).glass()
      }.disabled(locked)
    }.padding(.horizontal, 18)
  }
  var lenses: some View {
    HStack(spacing: 4) {
      ForEach([0.5, 1, 2, 3], id: \.self) { n in
        let selected = settings.lens == n
        Button {
          settings.lens = n
        } label: {
          Text((n == 0.5 ? ".5" : String(Int(n))) + (selected ? "×" : ""))
            .font(.system(size: selected ? 16 : 13, weight: .semibold))
            .foregroundStyle(selected ? Color.yellow : .white)
            .frame(width: 40, height: 40).background(
              .white.opacity(selected ? 0.16 : 0), in: Circle())
        }
      }
    }.padding(3).background(.black.opacity(0.55), in: Capsule()).glass()
  }
  var controls: some View {
    HStack {
      Button {
        openGallery()
      } label: {
        ZStack {
          RoundedRectangle(cornerRadius: 13).fill(.white.opacity(0.14))
          if let thumb = engine.thumbnail {
            Image(uiImage: thumb).resizable().scaledToFill()
          } else {
            Image(systemName: "photo").foregroundStyle(.secondary)
          }
        }.frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 13))
      }.disabled(locked).accessibilityLabel("Open photos")
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .global)
        } action: {
          thumbnailFrame = $0
        }
      Spacer()
      Button(action: shoot) {
        ZStack {
          Circle().strokeBorder(.white, lineWidth: 4).frame(width: 82, height: 82)
          let stop = engine.recording != nil
          RoundedRectangle(cornerRadius: stop ? 7 : 36).fill(settings.movie ? Color.red : .white)
            .frame(width: stop ? 32 : 68, height: stop ? 32 : 68)
        }.animation(.easeInOut(duration: 0.18), value: engine.recording)
      }.accessibilityLabel(
        engine.recording != nil ? "Stop recording" : settings.movie ? "Record" : "Take photo")
      Spacer()
      Button {
        settings.front.toggle()
        settings.lens = 1
      } label: {
        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 24, weight: .medium))
          .frame(width: 52, height: 52).glass()
      }.disabled(locked).accessibilityLabel("Switch camera")
    }.padding(.horizontal, 30)
  }
  var modes: some View {
    HStack(spacing: 0) {
      ForEach([true, false], id: \.self) { movie in
        Button {
          settings.movie = movie
        } label: {
          Text(movie ? "VIDEO" : "PHOTO").font(.system(size: 14, weight: .semibold))
            .foregroundStyle(movie == settings.movie ? Color.yellow : .white)
            .frame(width: 86, height: 38)
            .background(.white.opacity(movie == settings.movie ? 0.13 : 0), in: Capsule())
        }
      }
    }.padding(4).glass().disabled(locked)
  }
}
