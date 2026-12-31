import AVFoundation
import Combine
import Photos
import UIKit

enum CameraMode: String, CaseIterable {
  case timeLapse = "TIME-LAPSE"
  case slow = "SLO-MO"
  case cinematic = "CINEMATIC"
  case video = "VIDEO"
  case photo = "PHOTO"
  case portrait = "PORTRAIT"
  case pano = "PANO"
  var movie: Bool { self != .photo && self != .portrait && self != .pano }
  var audio: Bool { self == .video || self == .cinematic }
  var speed: Double { self == .slow ? 0.25 : self == .timeLapse ? 15 : 1 }
  static var visible: [Self] {
    #if LOCKED_CAPTURE
    return [.photo, .portrait]
    #else
    if #available(iOS 26.0, *) { return allCases }
    return allCases.filter { $0 != .cinematic }
    #endif
  }
  func adjacent(_ step: Int) -> Self {
    let i = Self.visible.firstIndex(of: self)! + step
    return Self.visible.indices.contains(i) ? Self.visible[i] : self
  }
}

enum FlashChoice: String, CaseIterable {
  case on = "On"
  case auto = "Auto"
  case off = "Off"
  var native: AVCaptureDevice.FlashMode {
    switch self {
    case .on: return .on
    case .auto: return .auto
    case .off: return .off
    }
  }
  var symbol: String {
    switch self {
    case .on: return "bolt.fill"
    case .auto: return "bolt.badge.automatic.fill"
    case .off: return "bolt.slash.fill"
    }
  }
  func needsLight(luma: Float, exposure: Double, iso: Float) -> Bool {
    self == .on || (self == .auto && (luma < 64 || (iso >= 400 && exposure >= 1.0 / 40)))
  }
}

struct Settings: Equatable {
  var front = false
  var forceWide = false
  var lens = 1.0
  var mode = CameraMode.photo
  var movie: Bool { mode.movie }
  var rate: Int { mode == .slow ? 120 : mode == .video ? fps : 30 }
  var useHD: Bool { mode == .slow || hd }
  var hd = false
  var fps = 30
  var ratio = Ratio.full
}

// All UI values use the camera's displayed magnification. A triple camera
// generally starts at 0.5× even though its minimum device factor is 1.
struct ZoomDomain: Equatable {
  var multiplier: CGFloat = 1
  var lower: CGFloat = 0.5
  var upper: CGFloat = 15
  var stops: [CGFloat] = [0.5, 1, 2, 3]
  var continuous = true
  func clamp(_ value: CGFloat) -> CGFloat { min(upper, max(lower, value)) }
  func deviceFactor(_ value: CGFloat) -> CGFloat { clamp(value) / multiplier }
  func nearestStop(_ value: CGFloat) -> CGFloat {
    stops.last(where: { $0 <= value + 0.001 }) ?? stops.first ?? 1
  }
  static func focalStep(_ value: CGFloat) -> CGFloat {
    if abs(value - 1) < 0.01 { return 28 / 24 }
    if abs(value - 28 / 24) < 0.01 { return 35 / 24 }
    return 1
  }
  static func rate(from: CGFloat, to: CGFloat) -> Float {
    Float(max(0.1, abs(log2(to / from)) / 0.24))
  }
}

final class Engine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate
{
  @Published var ready = false
  @Published var sweep: Int?
  private var panorama: Panorama?
  @Published var recording: Date?
  @Published var message = ""
  @Published var report = ""
  @Published var lastDimensions = ""
  @Published var domain = ZoomDomain()
  @Published var magnification: CGFloat = 1
  @Published var activeLens = "Unknown"
  private var lastLens = ""
  private var lightRequest: UUID?
  private var lightDeadline = 0.0
  private var lightAngle: CGFloat = 90
  private var videoLight = FlashChoice.off
  @Published var macroActive = false
  @Published var macroDisabled = false
  @Published var supportsWideLock = false
  @Published var processedPreview: UIImage?
  private var effects = PhotoEffects()
  private let effectQueue = DispatchQueue(label: "camera.preview.effects", qos: .userInitiated)
  private let previewContext = CIContext(options: [.cacheIntermediates: false])
  private var previewBusy = false
  private var lastEffectTime = 0.0
  private var effectGeneration = 0
  func updateEffects(_ value: PhotoEffects) {
    // Keep the previous processed frame visible during continuous adjustments.
    if !value.colorAdjusted {
      effectGeneration += 1
      processedPreview = nil
    }
    let version = effectGeneration
    queue.async {
      self.effects = value
      self.effectVersion = version
    }
  }
  private var effectVersion = 0
  // Keep at most one frame in flight. Slow segmentation must never block capture.
  private func previewEffects(_ buffer: CVPixelBuffer) {
    let portrait = config.mode == .portrait
    guard !previewBusy, portrait || effects.colorAdjusted else { return }
    let now = CACurrentMediaTime()
    guard now - lastEffectTime >= (portrait ? 0.06 : 0.03) else { return }
    lastEffectTime = now
    previewBusy = true
    let effect = effects
    let token = sessionToken
    let version = effectVersion
    let front = config.front
    effectQueue.async {
      defer { self.queue.async { self.previewBusy = false } }
      let input = CIImage(cvPixelBuffer: buffer).oriented(front ? .leftMirrored : .right)
      let factor = min(1, (portrait ? 720 : 1080) / input.extent.height)
      let frame = input.transformed(by: .init(scaleX: factor, y: factor))
      let rendered = effect.render(frame, portrait: portrait, preview: true)
      let cg =
        rendered === frame ? nil : self.previewContext.createCGImage(rendered, from: frame.extent)
      DispatchQueue.main.async {
        if token == self.generation && version == self.effectGeneration {
          if let cg {
            self.processedPreview = UIImage(cgImage: cg)
          } else if self.processedPreview != nil {
            self.processedPreview = nil
          }
        }
      }
    }
  }
  private var range = ZoomDomain()
  private var lastZoom: CGFloat = -1
  private var lastMacro = false
  private var lastZoomUpdate = 0.0
  private var sourceAspect: CGFloat = 4 / 3
  func crop(_ ratio: Ratio) {
    aspect = ratio.aspect(sourceAspect)
    queue.async { self.config.ratio = ratio }
  }
  @Published var aspect: CGFloat = 4 / 3
  var thumbnailID: String?
  @Published var thumbnail: UIImage?
  @Published var microphone = false
  #if LOCKED_CAPTURE
  let captureDirectory: URL
  #else
  var recent: [Capture] = []
  #endif
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "camera.capture", qos: .userInitiated)
  private let processing = DispatchQueue(label: "camera.encode", qos: .userInitiated)
  private lazy var processor = Processor()
  private var config = Settings()
  private var device: AVCaptureDevice?
  private var output = AVCaptureVideoDataOutput()
  private var photos = AVCapturePhotoOutput()
  private var frames = [Frame]()
  private var recorder: Recorder?
  private var mic = false
  private var generation = 0
  private var pending = [Int64: (Ratio, [Frame], CGImagePropertyOrientation, PhotoEffects, Bool)]()
  private var encoding = 0
  private var rotation: AVCaptureDevice.RotationCoordinator?
  private var active = false

  private var awaitingFrame = false
  @available(iOS 26.0, *)
  static func cinematicCamera(front: Bool) -> AVCaptureDevice? {
    let types: [AVCaptureDevice.DeviceType] =
      front
      ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
      : [.builtInDualWideCamera, .builtInTripleCamera, .builtInDualCamera, .builtInWideAngleCamera]
    for type in types {
      if let camera = AVCaptureDevice.default(type, for: .video, position: front ? .front : .back),
        camera.formats.contains(where: { $0.isCinematicVideoCaptureSupported })
      {
        return camera
      }
    }
    return nil
  }
  private var sessionToken = 0
  private var info = ""
  private var fps = 30

  #if LOCKED_CAPTURE
  init(directory: URL) {
    captureDirectory = directory
    super.init()
    observeSession()
  }
  #else
  override init() {
    super.init()
    observeSession()
  }
  #endif
  private func observeSession() {
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupt), name: AVCaptureSession.wasInterruptedNotification,
      object: session)
    NotificationCenter.default.addObserver(
      self, selector: #selector(recover), name: AVCaptureSession.interruptionEndedNotification,
      object: session)
    NotificationCenter.default.addObserver(
      self, selector: #selector(recover), name: AVCaptureSession.runtimeErrorNotification,
      object: session)
  }
  @objc private func interrupt() {
    queue.async {
      self.clearLight()
      self.stopMovie()
      self.frames.removeAll()
      self.cancelSweep()
      self.notice("Camera interrupted")
    }
  }
  @objc private func recover() {
    queue.async {
      guard self.active else { return }
      self.stopMovie()
      self.frames.removeAll()
      self.awaitingFrame = true
      if !self.session.isRunning { self.session.startRunning() }
    }
  }
  func notice(_ text: String) { DispatchQueue.main.async { self.message = text } }
  func pause() {
    processedPreview = nil
    generation += 1
    ready = false
    queue.async {
      self.clearLight()
      self.active = false
      self.cancelSweep()
      self.stopMovie()
      self.session.stopRunning()
      self.frames.removeAll()
    }
  }
  @MainActor func configure(_ settings: Settings) {
    processedPreview = nil
    generation += 1
    let token = generation
    ready = false
    message = ""
    #if targetEnvironment(simulator)
      aspect = settings.movie ? 16 / 9 : settings.ratio.aspect(4 / 3)
      report = "Simulator preview • Connect an iPhone to measure camera formats."
      message = "Camera unavailable in Simulator"
      #if DEBUG
        ready = ProcessInfo.processInfo.arguments.contains("-simulateShutter")
      #endif
      return
    #else
      Task {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
          message = "Allow Camera access in Settings"
          return
        }
        let audio =
          settings.mode.audio ? await AVCaptureDevice.requestAccess(for: .audio) : false
        guard token == generation else { return }
        microphone = audio
        scheduleSetup(settings, audio: audio, token: token)
      }
    #endif
  }

  private func scheduleSetup(_ settings: Settings, audio: Bool, token: Int) {
    queue.async { self.setup(settings, audio: audio, token: token) }
  }

  private func setup(_ settings: Settings, audio: Bool, token: Int) {
    clearLight()
    lastLens = ""
    cancelSweep()
    sessionToken = token
    stopMovie()
    active = true
    config = settings
    frames.removeAll()
    awaitingFrame = true
    device = nil
    lastZoom = -1
    lastMacro = false
    session.beginConfiguration()
    session.inputs.forEach(session.removeInput)
    session.outputs.forEach(session.removeOutput)
    var committed = false
    defer { if !committed { session.commitConfiguration() } }
    let type: AVCaptureDevice.DeviceType =
      settings.front
      ? .builtInWideAngleCamera
      : settings.lens == 0.5
        ? .builtInUltraWideCamera
        : settings.lens == 3 ? .builtInTelephotoCamera : .builtInWideAngleCamera
    let selected: AVCaptureDevice?
    if #available(iOS 26.0, *), settings.mode == .cinematic {
      selected = Self.cinematicCamera(front: settings.front)
    } else if !settings.front && !settings.forceWide && settings.mode != .slow
      && !(settings.mode == .photo && settings.lens == 3)
      && settings.mode != .pano,
      let composite = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
        ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back),
      composite.formats.contains(where: { f in
        let pix = f.formatDescription.mediaSubType.rawValue
        return
          (pix == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
          || pix == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
          && f.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(settings.rate) && $0.maxFrameRate >= Double(settings.rate)
          }
          && (!settings.movie
            || f.formatDescription.dimensions.width == (settings.useHD ? 1920 : 3840))
      })
    {
      selected = composite
    } else {
      selected = AVCaptureDevice.default(
        type, for: .video, position: settings.front ? .front : .back)
    }
    guard let camera = selected,
      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
    else {
      notice("Lens unavailable. Choose another camera.")
      return
    }
    session.addInput(input)
    output = AVCaptureVideoDataOutput()
    guard session.canAddOutput(output) else {
      notice("Camera feed unavailable")
      return
    }
    session.addOutput(output)
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: queue)
    photos = AVCapturePhotoOutput()
    if settings.mode == .photo && session.canAddOutput(photos) {
      session.addOutput(photos)
      if !photos.isShutterSoundSuppressionSupported { session.removeOutput(photos) }
    }
    mic = false
    if audio, let m = AVCaptureDevice.default(for: .audio),
      let a = try? AVCaptureDeviceInput(device: m), session.canAddInput(a)
    {
      session.addInput(a)
      let sound = AVCaptureAudioDataOutput()
      if session.canAddOutput(sound) {
        session.addOutput(sound)
        sound.setSampleBufferDelegate(self, queue: queue)
        mic = true
      }
    }
    session.sessionPreset = .inputPriority
    let native = photos.connection(with: .video) != nil
    func supports(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
      f.videoSupportedFrameRateRanges.contains {
        $0.minFrameRate <= Double(rate) && $0.maxFrameRate >= Double(rate)
      }
    }
    let formats = camera.formats.filter { f in
      if #available(iOS 26.0, *), settings.mode == .cinematic {
        return f.isCinematicVideoCaptureSupported && supports(f, 30)
      }
      let subtype = f.formatDescription.mediaSubType.rawValue
      return
        (subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        || subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        && (supports(f, 30) || (!settings.movie && (supports(f, 24) || supports(f, 15))))
    }
    func score(_ format: AVCaptureDevice.Format) -> Double {
      let d = format.formatDescription.dimensions
      let w = Double(d.width)
      let h = Double(d.height)
      if settings.mode == .pano { return -abs(w - 1920) - abs(h - 1440) }
      if settings.movie {
        let target = settings.useHD ? 1920.0 : 3840.0
        let supported = supports(format, settings.rate)
        return -abs(w - target) - abs(h - target * 9 / 16) + (supported ? 100000 : 0)
      }
      let p = format.supportedMaxPhotoDimensions.last ?? d
      let r = settings.ratio.crop(CGRect(x: 0, y: 0, width: w, height: h))
      return (native ? Double(p.width) * Double(p.height) * 100 : 0) + r.width * r.height + w * h
        / 1000 + (supports(format, 30) ? 1 : 0)
    }
    guard let format = formats.max(by: { score($0) < score($1) }) else {
      notice("No usable camera format")
      return
    }
    do {
      try camera.lockForConfiguration()
      defer { camera.unlockForConfiguration() }
      if settings.mode == .slow && !supports(format, 120) {
        notice("120 fps unavailable. Choose another lens.")
        return
      }
      camera.activeFormat = format
      fps =
        settings.movie && supports(format, settings.rate)
        ? settings.rate : supports(format, 30) ? 30 : supports(format, 24) ? 24 : 15
      camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(fps))
      camera.activeVideoMaxFrameDuration = camera.activeVideoMinFrameDuration
      let composite = camera.isVirtualDevice && !settings.front
      let m: CGFloat = composite ? camera.displayVideoZoomFactorMultiplier : settings.lens
      let lo = camera.minAvailableVideoZoomFactor * m
      let hi = max(lo, min(settings.movie ? 9 : 15, camera.maxAvailableVideoZoomFactor * m))
      let switches = camera.virtualDeviceSwitchOverVideoZoomFactors.map {
        CGFloat(truncating: $0) * m
      }
      var stops: [CGFloat] = [lo, 1, 2] + switches
      if !composite && !settings.front && settings.mode != .pano {
        if AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil {
          stops.append(0.5)
        }
        if AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back) != nil {
          stops.append(3)
        }
      }
      stops = Array(Set(stops.map { ($0 * 10).rounded() / 10 })).sorted().filter {
        !composite || ($0 >= lo && $0 <= hi)
      }
      range = ZoomDomain(
        multiplier: m, lower: lo, upper: hi, stops: stops,
        continuous: composite || settings.front || settings.mode == .pano)
      if composite && camera.primaryConstituentDeviceSwitchingBehavior != .unsupported {
        camera.setPrimaryConstituentDeviceSwitchingBehavior(
          .auto, restrictedSwitchingBehaviorConditions: [])
      }
      camera.videoZoomFactor = range.deviceFactor(settings.lens)
      if camera.isLowLightBoostSupported {
        camera.automaticallyEnablesLowLightBoostWhenAvailable = true
      }
    } catch {
      notice(error.localizedDescription)
      return
    }
    if #available(iOS 26.0, *), settings.mode == .cinematic {
      guard input.isCinematicVideoCaptureSupported else {
        notice("Cinematic unavailable for this configuration")
        return
      }
      input.isCinematicVideoCaptureEnabled = true
    }
    if native, let maxSize = format.supportedMaxPhotoDimensions.last {
      photos.maxPhotoDimensions = maxSize
      photos.maxPhotoQualityPrioritization = .quality
    }
    output.automaticallyConfiguresOutputBufferDimensions = false
    output.deliversPreviewSizedOutputBuffers = false
    output.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: format.formatDescription.mediaSubType.rawValue
    ]
    if let connection = output.connection(with: .video) {
      connection.videoRotationAngle = 0
      if connection.isVideoMirroringSupported {
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
      }
      if settings.movie && settings.mode != .cinematic
        && format.isVideoStabilizationModeSupported(.standard)
        && connection.isVideoStabilizationSupported
      {
        connection.preferredVideoStabilizationMode = .standard
      }
    }
    device = camera
    rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
    let sizes = Set(
      formats.map { f in
        let d = f.formatDescription.dimensions
        return "\(d.width)×\(d.height)"
      })
    info =
      camera.localizedName + "\n"
      + (native
        ? "Native suppression supported" : settings.movie ? "Video writer" : "Live frame capture")
      + "\nAvailable feed sizes\n" + sizes.sorted().joined(separator: ", ")
    session.commitConfiguration()
    committed = true
    if !session.isRunning { session.startRunning() }
  }

  func zoom(to value: CGFloat, animated: Bool) {
    let token = generation
    queue.async {
      guard self.active, token == self.sessionToken, let d = self.device,
        (try? d.lockForConfiguration()) != nil
      else { return }
      defer { d.unlockForConfiguration() }
      if d.primaryConstituentDeviceSwitchingBehavior == .locked && (value < 1 || value >= 3) {
        d.setPrimaryConstituentDeviceSwitchingBehavior(
          .auto, restrictedSwitchingBehaviorConditions: [])
        DispatchQueue.main.async { if token == self.generation { self.macroDisabled = false } }
      }
      let target = min(
        d.maxAvailableVideoZoomFactor,
        max(d.minAvailableVideoZoomFactor, self.range.deviceFactor(value)))
      if d.isRampingVideoZoom { d.cancelVideoZoomRamp() }
      if animated {
        d.ramp(
          toVideoZoomFactor: target, withRate: ZoomDomain.rate(from: d.videoZoomFactor, to: target))
      } else {
        d.videoZoomFactor = target
      }
    }
  }
  func setMacroDisabled(_ disabled: Bool) {
    let token = generation
    queue.async {
      guard let d = self.device, self.sessionToken == token, d.isVirtualDevice,
        d.primaryConstituentDeviceSwitchingBehavior != .unsupported,
        (try? d.lockForConfiguration()) != nil
      else { return }
      defer { d.unlockForConfiguration() }
      if disabled {
        guard #available(iOS 27.0, *),
          d.isPrimaryConstituentDeviceSwitchingBehaviorLockedWithDeviceSupported,
          let lens = d.constituentDevices.first(where: { $0.deviceType == .builtInWideAngleCamera })
        else { return }
        d.setPrimaryConstituentDeviceSwitchingBehaviorLockedWith(lens)
      } else {
        d.setPrimaryConstituentDeviceSwitchingBehavior(
          .auto, restrictedSwitchingBehaviorConditions: [])
      }
      DispatchQueue.main.async { if self.generation == token { self.macroDisabled = disabled } }
    }
  }
  func adjust(
    point: CGPoint? = nil, exposure: Float? = nil, lock: Bool = false
  ) {
    queue.async {
      guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
      defer { d.unlockForConfiguration() }
      if let p = point {
        if #available(iOS 26.0, *), self.config.mode == .cinematic {
          d.setCinematicVideoTrackingFocus(at: p, focusMode: lock ? .strong : .weak)
          return
        }
        if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
          d.focusPointOfInterest = p
          d.focusMode = .autoFocus
        }
        if d.isExposurePointOfInterestSupported
          && d.isExposureModeSupported(.continuousAutoExposure)
        {
          d.exposurePointOfInterest = p
          d.exposureMode =
            lock && d.isExposureModeSupported(.autoExpose) ? .autoExpose : .continuousAutoExposure
        }
      }
      if let exposure {
        d.setExposureTargetBias(
          min(d.maxExposureTargetBias, max(d.minExposureTargetBias, exposure)))
      }
      self.frames.removeAll()
    }
  }

  func captureOutput(
    _ sender: AVCaptureOutput, didOutput sample: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard active, device != nil else { return }
    let video = sender === output
    if let recorder, !recorder.append(sample, isVideo: video) {
      stopMovie()
      notice("Recording interrupted")
    }
    guard video, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
    if let d = device {
      let actual = d.isVirtualDevice ? d.activePrimaryConstituent : d
      let lens: String
      switch actual?.deviceType {
      case .builtInWideAngleCamera: lens = "Wide"
      case .builtInUltraWideCamera: lens = "Ultra Wide"
      case .builtInTelephotoCamera: lens = "Telephoto"
      default: lens = actual?.localizedName ?? "Switching"
      }
      if lens != lastLens {
        frames.removeAll()
        lastLens = lens
        let token = sessionToken
        DispatchQueue.main.async { if token == self.generation { self.activeLens = lens } }
      }
      let zoom = d.videoZoomFactor * range.multiplier
      let macro =
        zoom >= 0.99 && d.isVirtualDevice
        && d.activePrimaryConstituent?.deviceType == .builtInUltraWideCamera
        && d.primaryConstituentDeviceSwitchingBehavior != .unsupported
      let now = CACurrentMediaTime()
      if macro != lastMacro || (zoom != lastZoom && now - lastZoomUpdate > 0.015) {
        lastMacro = macro
        lastZoom = zoom
        lastZoomUpdate = now
        let token = sessionToken
        DispatchQueue.main.async {
          guard token == self.generation else { return }
          self.magnification = zoom
          self.macroActive = macro
        }
      }
    }
    if awaitingFrame {
      awaitingFrame = false
      let w = CVPixelBufferGetWidth(buffer)
      let h = CVPixelBufferGetHeight(buffer)
      let detail = "Feed \(w)×\(h) · \(fps) fps\n" + info
      let a = (config.movie ? Ratio.full : config.ratio).aspect(CGFloat(w) / CGFloat(h))
      let canLock: Bool
      if #available(iOS 27.0, *), let d = device {
        canLock = d.isPrimaryConstituentDeviceSwitchingBehaviorLockedWithDeviceSupported
      } else {
        canLock = false
      }
      let forced = config.forceWide
      let domain = range
      let sound = mic
      let token = sessionToken
      DispatchQueue.main.async {
        guard self.generation == token else { return }
        self.report = detail
        self.domain = domain
        self.macroDisabled = forced
        self.supportsWideLock = canLock
        self.sourceAspect = CGFloat(w) / CGFloat(h)
        self.aspect = a
        self.ready = true
        self.microphone = sound
        self.message = ""
      }
    }
    if config.mode == .pano {
      if let panorama {
        let old = panorama.width
        panorama.append(
          CIImage(cvPixelBuffer: buffer).oriented(.right),
          at: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        let width = panorama.width
        if width >= 7800 {
          finishSweep()
        } else if old != width {
          DispatchQueue.main.async { self.sweep = width }
        }
      }
      return
    }
    if !config.movie {
      previewEffects(buffer)
      if device?.isRampingVideoZoom == true { frames.removeAll() }
      if frames.count >= 3 { frames.removeFirst() }
      frames.append(Frame(buffer, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds))
      if lightRequest != nil && CACurrentMediaTime() >= lightDeadline {
        let angle = lightAngle
        clearLight()
        captureStill(angle: angle, flash: .off, useNative: false)
      }
    }
  }
  private func cancelSweep() {
    guard panorama != nil else { return }
    panorama = nil
    DispatchQueue.main.async { self.sweep = nil }
  }
  private func finishSweep() {
    guard let panorama else { return }
    cancelSweep()
    processing.async {
      guard let stitched = panorama.result(),
        let bytes = self.processor.encode(stitched, ratio: .full)
      else {
        self.notice("Move steadily across a wider scene and try again.")
        return
      }
      self.savePhoto(bytes)
    }
  }
  func endVideo() { queue.async { self.stopMovie() } }
  func shutter(burst: Bool = false, flash: FlashChoice = .off) {
    queue.async {
      guard self.active, self.lightRequest == nil, let d = self.device else { return }
      guard !burst || self.config.mode == .photo else { return }
      if self.config.mode == .pano {
        if self.panorama != nil {
          self.finishSweep()
        } else {
          self.panorama = Panorama()
          DispatchQueue.main.async {
            self.sweep = 0
            self.message = ""
          }
        }
        return
      }
      if self.recorder != nil {
        self.stopMovie()
        return
      }
      let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
      if self.config.movie {
        do {
          self.recorder = try Recorder(
            size: d.activeFormat.formatDescription.dimensions, fps: self.fps, angle: angle,
            microphone: self.mic, speed: self.config.mode.speed)
          DispatchQueue.main.async { self.recording = Date() }
        } catch { self.notice(error.localizedDescription) }
        return
      }
      guard self.encoding < 2 else {
        self.notice("Finishing previous photos")
        return
      }
      let native =
        !burst && self.config.mode == .photo && self.photos.connection(with: .video) != nil
        && self.photos.isShutterSoundSuppressionSupported
      let choice: FlashChoice = burst || self.config.front ? .off : flash
      if choice != .off && !(native && self.photos.supportedFlashModes.contains(choice.native)),
        let frame = self.frames.last, !frame.samples.isEmpty,
        choice.needsLight(
          luma: frame.samples.reduce(0, +) / Float(frame.samples.count),
          exposure: d.exposureDuration.seconds, iso: d.iso)
      {
        guard self.setTorch(.on) else {
          self.notice("Flash unavailable")
          return
        }
        // Exclude frames already queued before the LED lit. Bound the wait if delivery stalls.
        self.frames.removeAll()
        self.lightAngle = angle
        self.lightDeadline = CACurrentMediaTime() + 0.22
        let request = UUID()
        self.lightRequest = request
        self.queue.asyncAfter(deadline: .now() + 0.85) {
          if self.lightRequest == request {
            self.clearLight()
            self.notice("Flash timed out")
          }
        }
        return
      }
      self.captureStill(angle: angle, flash: choice, useNative: native)
    }
  }
  private func captureStill(angle: CGFloat, flash: FlashChoice, useNative: Bool) {
    let orientation: CGImagePropertyOrientation
    switch Int(angle.rounded()) {
    case 90: orientation = .right
    case 180: orientation = .down
    case 270: orientation = .left
    default: orientation = .up
    }
    let fallback = self.frames
    let ratio = self.config.ratio
    guard !fallback.isEmpty else {
      self.notice("Waiting for camera frame")
      return
    }
    self.encoding += 1
    if useNative,
      let connection = self.photos.connection(with: .video),
      self.photos.isShutterSoundSuppressionSupported
    {
      if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
      if connection.isVideoMirroringSupported {
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
      }
      let opts =
        self.photos.availablePhotoCodecTypes.contains(.hevc)
        ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        : AVCapturePhotoSettings()
      opts.maxPhotoDimensions = self.photos.maxPhotoDimensions
      opts.photoQualityPrioritization = .quality
      opts.isShutterSoundSuppressionEnabled = true
      if self.photos.supportedFlashModes.contains(flash.native) { opts.flashMode = flash.native }
      self.pending[opts.uniqueID] = (ratio, fallback, orientation, self.effects, self.config.front)
      self.photos.capturePhoto(with: opts, delegate: self)
    } else {
      self.encode(
        nil, ratio, fallback, orientation, portrait: self.config.mode == .portrait,
        effects: self.effects, mirror: self.config.front)
    }
  }
  func photoOutput(
    _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?
  ) {
    let data = error == nil ? photo.fileDataRepresentation() : nil
    resolve(photo.resolvedSettings.uniqueID, data)
  }
  func photoOutput(
    _ output: AVCapturePhotoOutput,
    didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?
  ) {
    if error != nil { resolve(resolvedSettings.uniqueID, nil) }
  }
  private func resolve(_ id: Int64, _ data: Data?) {
    queue.async {
      if let (ratio, frames, o, effects, mirror) = self.pending.removeValue(forKey: id) {
        self.encode(data, ratio, frames, o, effects: effects, mirror: mirror)
      }
    }
  }
  private func encode(
    _ data: Data?, _ ratio: Ratio, _ frames: [Frame], _ orientation: CGImagePropertyOrientation,
    portrait: Bool = false, effects: PhotoEffects, mirror: Bool
  ) {
    processing.async {
      defer { self.queue.async { self.encoding -= 1 } }
      var result = mirror ? nil : data
      if let data, mirror || ratio != .full || effects.colorAdjusted,
        let image = CIImage(data: data, options: [.applyOrientationProperty: true])
      {
        result = self.processor.encode(effects.render(image.selfieMirrored(mirror), portrait: false), ratio: ratio)
      }
      guard
        let bytes = result
          ?? self.processor.photo(
            frames, orientation: orientation, ratio: ratio, portrait: portrait, effects: effects, mirror: mirror)
      else {
        self.notice("Photo processing failed")
        return
      }
      self.savePhoto(bytes)
    }
  }
  private func savePhoto(_ bytes: Data) {
    #if LOCKED_CAPTURE
    let directory = captureDirectory
    #else
    let directory = FileManager.default.temporaryDirectory
    #endif
    let url = directory.appendingPathComponent(
      UUID().uuidString + (bytes.starts(with: [255, 216]) ? ".jpg" : ".heic"))
    do {
      try bytes.write(to: url, options: .atomic)
      #if !LOCKED_CAPTURE
      self.save(url, movie: false)
      #endif
    } catch { self.notice(error.localizedDescription) }
  }

  private func stopMovie() {
    guard let recorder else { return }
    self.recorder = nil
    DispatchQueue.main.async { self.recording = nil }
    recorder.finish { url in
      if let url { self.save(url, movie: true) } else { self.notice("Couldn’t finish recording") }
    }
  }
  private func save(_ url: URL, movie: Bool) {
    #if !LOCKED_CAPTURE
    Task {
      let image: UIImage?
      if movie {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        image = (try? await generator.image(at: .zero)).map { UIImage(cgImage: $0.image) }
      } else {
        image = UIImage(contentsOfFile: url.path)?.preparingThumbnail(
          of: CGSize(width: 240, height: 240))
      }
      let capture = Capture(url: url)
      var failure = ""
      do {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
          throw CocoaError(.fileWriteNoPermission)
        }
        try await PHPhotoLibrary.shared().performChanges {
          let request = PHAssetCreationRequest.forAsset()
          capture.identifier = request.placeholderForCreatedAsset?.localIdentifier
          request.addResource(
            with: movie ? .video : .photo, fileURL: url, options: nil)
        }
      } catch {
        capture.identifier = nil
        failure = "Not saved to Photos. Open thumbnail to share."
      }
      let status = failure
      var dimensions = ""
      if !movie, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = props[kCGImagePropertyPixelWidth] as? Int,
        let height = props[kCGImagePropertyPixelHeight] as? Int
      {
        dimensions = "Last photo " + String(width) + " × " + String(height)
      }
      let label = dimensions
      await MainActor.run {
        if self.message.isEmpty || !status.isEmpty || self.message.contains("previous") {
          self.message = status
        }
        self.lastDimensions = label
        self.thumbnailID = capture.identifier
        self.thumbnail = image
        self.recent.append(capture)
      }
    }
    #endif
  }
}

extension Engine {
  @discardableResult
  private func setTorch(_ mode: AVCaptureDevice.TorchMode) -> Bool {
    guard let d = device, d.hasTorch, d.isTorchModeSupported(mode),
      mode == .off || d.isTorchAvailable, (try? d.lockForConfiguration()) != nil
    else { return false }
    defer { d.unlockForConfiguration() }
    d.torchMode = mode
    return true
  }
  private func clearLight() {
    if lightRequest != nil || videoLight != .off { setTorch(.off) }
    videoLight = .off
    lightRequest = nil
  }
  func setVideoLight(_ choice: FlashChoice) {
    queue.async {
      guard self.active, self.config.movie, !self.config.front else { return }
      let mode: AVCaptureDevice.TorchMode = choice == .off ? .off : choice == .on ? .on : .auto
      if self.setTorch(mode) {
        self.videoLight = choice
      } else if choice != .off {
        self.notice("Video light unavailable")
      }
    }
  }
}
