import AVFoundation
import Combine
import Photos
import UIKit

struct Settings: Equatable {
  var front = false
  var lens = 1.0
  var movie = false
  var hd = false
  var fps = 30
  var ratio = Ratio.full
}

final class Engine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate
{
  @Published var ready = false
  @Published var recording: Date?
  @Published var message = ""
  @Published var report = ""
  @Published var lastDimensions = ""
  @Published var aspect: CGFloat = 4 / 3
  var thumbnailID: String?
  @Published var thumbnail: UIImage?
  @Published var microphone = false
  var recent: [Capture] = []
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
  private var pending = [Int64: (Ratio, [Frame], CGImagePropertyOrientation)]()
  private var encoding = 0
  private var rotation: AVCaptureDevice.RotationCoordinator?
  private var active = false
  private var baseZoom: CGFloat = 1
  private var awaitingFrame = false
  private var info = ""
  private var fps = 30

  override init() {
    super.init()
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
      self.stopMovie()
      self.frames.removeAll()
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
    generation += 1
    ready = false
    queue.async {
      self.active = false
      self.stopMovie()
      self.session.stopRunning()
      self.frames.removeAll()
    }
  }
  @MainActor func configure(_ settings: Settings) {
    generation += 1
    let token = generation
    ready = false
    message = ""
    #if targetEnvironment(simulator)
      aspect = settings.movie ? 16 / 9 : settings.ratio.aspect(4 / 3)
      report = "Simulator preview • Connect an iPhone to measure camera formats."
      message = "Camera unavailable in Simulator"
      return
    #else
      Task {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
          message = "Allow Camera access in Settings"
          return
        }
        let audio = settings.movie ? await AVCaptureDevice.requestAccess(for: .audio) : false
        guard token == generation else { return }
        microphone = audio
        scheduleSetup(settings, audio: audio)
      }
    #endif
  }

  private func scheduleSetup(_ settings: Settings, audio: Bool) {
    queue.async { self.setup(settings, audio: audio) }
  }

  private func setup(_ settings: Settings, audio: Bool) {
    stopMovie()
    active = true
    config = settings
    frames.removeAll()
    awaitingFrame = true
    device = nil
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
    guard
      let camera = AVCaptureDevice.default(
        type, for: .video, position: settings.front ? .front : .back),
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
    if !settings.movie && session.canAddOutput(photos) {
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
      if settings.movie {
        let target = settings.hd ? 1920.0 : 3840.0
        let supported = supports(format, settings.fps)
        return -abs(w - target) - abs(h - target * 9 / 16) + (supported ? 1 : 0)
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
      camera.activeFormat = format
      fps =
        settings.movie && supports(format, settings.fps)
        ? settings.fps : supports(format, 30) ? 30 : supports(format, 24) ? 24 : 15
      camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(fps))
      camera.activeVideoMaxFrameDuration = camera.activeVideoMinFrameDuration
      baseZoom = min(format.videoMaxZoomFactor, settings.lens == 2 ? 2 : 1)
      camera.videoZoomFactor = baseZoom
      if camera.isLowLightBoostSupported {
        camera.automaticallyEnablesLowLightBoostWhenAvailable = true
      }
    } catch {
      notice(error.localizedDescription)
      return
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
      if settings.movie && format.isVideoStabilizationModeSupported(.standard)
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

  func adjust(point: CGPoint? = nil, exposure: Float? = nil, zoom: CGFloat? = nil) {
    queue.async {
      guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
      defer { d.unlockForConfiguration() }
      if let p = point {
        if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
          d.focusPointOfInterest = p
          d.focusMode = .autoFocus
        }
        if d.isExposurePointOfInterestSupported
          && d.isExposureModeSupported(.continuousAutoExposure)
        {
          d.exposurePointOfInterest = p
          d.exposureMode = .continuousAutoExposure
        }
      }
      if let exposure {
        d.setExposureTargetBias(
          min(d.maxExposureTargetBias, max(d.minExposureTargetBias, exposure)))
      }
      if let zoom {
        d.videoZoomFactor = min(
          d.activeFormat.videoMaxZoomFactor, min(12, max(1, self.baseZoom * zoom)))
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
    if awaitingFrame {
      awaitingFrame = false
      let w = CVPixelBufferGetWidth(buffer)
      let h = CVPixelBufferGetHeight(buffer)
      let detail = "Feed \(w)×\(h) · \(fps) fps\n" + info
      let a = (config.movie ? Ratio.full : config.ratio).aspect(CGFloat(w) / CGFloat(h))
      let sound = mic
      DispatchQueue.main.async {
        self.report = detail
        self.aspect = a
        self.ready = true
        self.microphone = sound
        self.message = ""
      }
    }
    if !config.movie {
      if frames.count >= 3 { frames.removeFirst() }
      frames.append(Frame(buffer, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds))
    }
  }
  func shutter() {
    queue.async {
      guard self.active, let d = self.device else { return }
      if self.recorder != nil {
        self.stopMovie()
        return
      }
      let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
      if self.config.movie {
        do {
          self.recorder = try Recorder(
            size: d.activeFormat.formatDescription.dimensions, fps: self.fps, angle: angle,
            microphone: self.mic)
          DispatchQueue.main.async { self.recording = Date() }
        } catch { self.notice(error.localizedDescription) }
        return
      }
      guard self.encoding < 2 else {
        self.notice("Finishing previous photos")
        return
      }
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
      if let connection = self.photos.connection(with: .video),
        self.photos.isShutterSoundSuppressionSupported
      {
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        let opts =
          self.photos.availablePhotoCodecTypes.contains(.hevc)
          ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
          : AVCapturePhotoSettings()
        opts.maxPhotoDimensions = self.photos.maxPhotoDimensions
        opts.photoQualityPrioritization = .quality
        opts.isShutterSoundSuppressionEnabled = true
        self.pending[opts.uniqueID] = (ratio, fallback, orientation)
        self.photos.capturePhoto(with: opts, delegate: self)
      } else {
        self.encode(nil, ratio, fallback, orientation)
      }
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
      if let (ratio, frames, o) = self.pending.removeValue(forKey: id) {
        self.encode(data, ratio, frames, o)
      }
    }
  }
  private func encode(
    _ data: Data?, _ ratio: Ratio, _ frames: [Frame], _ orientation: CGImagePropertyOrientation
  ) {
    processing.async {
      defer { self.queue.async { self.encoding -= 1 } }
      var result = data
      if let data, ratio != .full,
        let image = CIImage(data: data, options: [.applyOrientationProperty: true])
      {
        result = self.processor.encode(image, ratio: ratio)
      }
      guard
        let bytes = result ?? self.processor.photo(frames, orientation: orientation, ratio: ratio)
      else {
        self.notice("Photo processing failed")
        return
      }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + (bytes.starts(with: [255, 216]) ? ".jpg" : ".heic"))
      do {
        try bytes.write(to: url)
        self.save(url, movie: false)
      } catch { self.notice(error.localizedDescription) }
    }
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
  }
}

extension Engine {
  func toggleLight(_ change: @escaping (Bool) -> Void) {
    queue.async {
      guard let d = self.device, d.isTorchAvailable, (try? d.lockForConfiguration()) != nil else {
        return
      }
      d.torchMode = d.torchMode == .on ? .off : .on
      let enabled = d.torchMode == .on
      d.unlockForConfiguration()
      DispatchQueue.main.async { change(enabled) }
    }
  }
}
