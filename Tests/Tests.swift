import AVFoundation
import UIKit
import XCTest

@testable import SilentCamera

final class QualityTests: XCTestCase {
  func testCrop() {
    let frame = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    XCTAssertEqual(Ratio.standard.crop(frame), CGRect(x: 480, y: 0, width: 2880, height: 2160))
    XCTAssertEqual(Ratio.full.crop(frame), frame)
    XCTAssertEqual(Ratio.square.crop(frame).width, 2160)
    XCTAssertEqual(Ratio.wide.crop(CGRect(x: 0, y: 0, width: 3024, height: 4032)).height, 4032)
  }
}

extension QualityTests {
  func makeBuffer(_ value: UInt8) throws -> CVPixelBuffer {
    var pixel: CVPixelBuffer?
    let attrs =
      [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
    XCTAssertEqual(
      CVPixelBufferCreate(
        nil, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &pixel),
      kCVReturnSuccess)
    let p = try XCTUnwrap(pixel)
    CVPixelBufferLockBaseAddress(p, [])
    for plane in 0...1 {
      memset(
        CVPixelBufferGetBaseAddressOfPlane(p, plane), plane == 0 ? Int32(value) : 128,
        CVPixelBufferGetBytesPerRowOfPlane(p, plane) * CVPixelBufferGetHeightOfPlane(p, plane))
    }
    CVPixelBufferUnlockBaseAddress(p, [])
    return p
  }
  func testFrameAndEncoding() throws {
    let a = Frame(try makeBuffer(70), time: 0)
    let b = Frame(try makeBuffer(72), time: 0.03)
    let c = Frame(try makeBuffer(175), time: 0.06)
    XCTAssertTrue(a.matches(b))
    XCTAssertFalse(a.matches(c))
    let processor = Processor()
    let data = try XCTUnwrap(processor.photo([a, b], orientation: .right, ratio: .full))
    let image = try XCTUnwrap(UIImage(data: data))
    XCTAssertEqual(image.size, CGSize(width: 480, height: 640))
    XCTAssertNil(processor.photo([], orientation: .up, ratio: .full))
  }
  func testMovie() async throws {
    let recorder = try Recorder(
      size: .init(width: 640, height: 480), fps: 30, angle: 90, microphone: false)
    defer { try? FileManager.default.removeItem(at: recorder.file) }
    for i in 0..<10 {
      let p = try makeBuffer(150)
      let format = try CMVideoFormatDescription(imageBuffer: p)
      let timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 30),
        presentationTimeStamp: CMTime(value: Int64(i), timescale: 30), decodeTimeStamp: .invalid)
      let sample = try CMSampleBuffer(
        imageBuffer: p, formatDescription: format, sampleTiming: timing)
      XCTAssertTrue(recorder.append(sample, isVideo: true))
      try await Task.sleep(for: .milliseconds(35))
    }
    let url = await withCheckedContinuation { continuation in
      recorder.finish { continuation.resume(returning: $0) }
    }
    let asset = AVURLAsset(url: try XCTUnwrap(url))
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let transform = try await XCTUnwrap(tracks.first).load(.preferredTransform)
    XCTAssertEqual(transform.b, 1, accuracy: 0.001)
    let duration = try await asset.load(.duration)
    XCTAssertGreaterThan(duration.seconds, 0.2)
  }
}

extension QualityTests {
  func testLibraryWindow() {
    XCTAssertTrue(Library.pages(around: 0, count: 0).isEmpty)
    XCTAssertEqual(Library.pages(around: 0, count: 1), 0..<1)
    XCTAssertEqual(Library.pages(around: 59999, count: 60000), 59983..<60000)
    for selected in [0, 17, 999, 75000, 199999] {
      let range = Library.pages(around: selected, count: 200000)
      XCTAssertTrue(range.contains(selected))
      XCTAssertLessThanOrEqual(range.count, 33)
    }
  }
}

extension QualityTests {
  func testControlGeometry() {
    let layout = CameraLayout(width: 393, height: 852)
    XCTAssertEqual(layout.center(for: 524), 380)
    XCTAssertEqual(layout.shutter, 698)
    XCTAssertEqual(layout.bottom, 794)
    XCTAssertEqual(layout.lenses, 606)
    XCTAssertEqual(layout.inset, 34)
    XCTAssertEqual(CameraMode.photo.center - CameraMode.video.center, 77, accuracy: 0.1)
    XCTAssertEqual(CameraMode.photo.adjacent(1), .portrait)
    XCTAssertEqual(CameraMode.portrait.adjacent(1), .pano)
    XCTAssertEqual(CameraMode.timeLapse.adjacent(-1), .timeLapse)
  }
  func testRetimedMovies() async throws {
    for mode in [CameraMode.slow, .timeLapse] {
      let fps: Int32 = mode == .slow ? 120 : 30
      let recorder = try Recorder(
        size: .init(width: 640, height: 480), fps: Int(fps), angle: 0, microphone: false,
        speed: mode.speed)
      defer { try? FileManager.default.removeItem(at: recorder.file) }
      let buffer = try makeBuffer(120)
      let format = try CMVideoFormatDescription(imageBuffer: buffer)
      for i in 0..<(mode == .slow ? 12 : 180) {
        let timing = CMSampleTimingInfo(
          duration: CMTime(value: 1, timescale: fps),
          presentationTimeStamp: CMTime(value: Int64(i), timescale: fps), decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(
          imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
        XCTAssertTrue(recorder.append(sample, isVideo: true))
        if mode == .slow || i % 15 == 0 { try await Task.sleep(for: .milliseconds(35)) }
      }
      let url = await withCheckedContinuation { c in recorder.finish { c.resume(returning: $0) } }
      let duration = try await AVURLAsset(url: XCTUnwrap(url)).load(.duration)
      XCTAssertEqual(duration.seconds, 0.4, accuracy: 0.05)
    }
  }
}

extension QualityTests {
  func testPanorama() throws {
    let sweep = Panorama()
    let scene = try XCTUnwrap(CIFilter(name: "CIRandomGenerator")?.outputImage)
    let context = CIContext()
    let image = try XCTUnwrap(
      context.createCGImage(scene, from: CGRect(x: 0, y: 0, width: 640, height: 480)))
    for i in 0...8 {
      let part = try XCTUnwrap(image.cropping(to: CGRect(x: i * 20, y: 0, width: 320, height: 480)))
      sweep.append(CIImage(cgImage: part), at: Double(i) / 10)
    }
    XCTAssertEqual(sweep.width, 160, accuracy: 4)
    let result = try XCTUnwrap(sweep.result())
    XCTAssertEqual(result.extent.height, 480)
    XCTAssertEqual(result.extent.width, CGFloat(sweep.width))
  }
}

extension QualityTests {
  func testContinuousZoom() {
    let domain = ZoomDomain(
      multiplier: 0.5, lower: 0.5, upper: 15, stops: [0.5, 1, 2, 3], continuous: true)
    XCTAssertEqual(domain.deviceFactor(0.1), 1)
    XCTAssertEqual(domain.deviceFactor(1), 2)
    XCTAssertEqual(domain.deviceFactor(3), 6)
    XCTAssertEqual(domain.deviceFactor(22), 30)
    XCTAssertEqual(domain.nearestStop(1.8), 1)
    XCTAssertEqual(domain.nearestStop(3.4), 3)
    XCTAssertEqual(
      ZoomDomain.rate(from: 1, to: 3), ZoomDomain.rate(from: 3, to: 1), accuracy: 0.001)
    var z: CGFloat = 1
    for mm in [28, 35, 24] {
      z = ZoomDomain.focalStep(z)
      XCTAssertEqual(Int((z * 24).rounded()), mm)
    }
  }
  func testControlRotation() {
    XCTAssertEqual(ControlOrientation.next(90, .landscapeRight), 270)
    var degrees = 0.0
    for (position, expected) in [
      (UIDeviceOrientation.landscapeLeft, 90.0), (.faceUp, 90), (.unknown, 90),
      (.portraitUpsideDown, 180), (.landscapeRight, 270), (.faceDown, 270), (.portrait, 360),
    ] {
      degrees = ControlOrientation.next(degrees, position)
      XCTAssertEqual(degrees, expected)
    }
  }
}

extension QualityTests {
  func testRenderedEffects() throws {
    let source = CIImage(color: CIColor(red: 0.8, green: 0.3, blue: 0.25)).cropped(
      to: CGRect(x: 0, y: 0, width: 128, height: 96))
    let context = CIContext()
    for style in PhotoEffects.Style.allCases {
      for filter in PhotoEffects.Filter.allCases {
        let effects = PhotoEffects(style: style, filter: filter)
        let frame = effects.render(source, portrait: false)
        XCTAssertEqual(frame.extent, source.extent)
        let image = try XCTUnwrap(context.createCGImage(frame, from: source.extent))
        XCTAssertEqual(image.width, 128)
      }
    }
  }
}

extension QualityTests {
  func testPortraitRequiresForeground() throws {
    var buffer: CVPixelBuffer?
    XCTAssertEqual(
      CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_OneComponent8, nil, &buffer),
      kCVReturnSuccess)
    let mask = try XCTUnwrap(buffer)
    XCTAssertEqual(CVPixelBufferLockBaseAddress(mask, []), kCVReturnSuccess)
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(mask))
    let stride = CVPixelBufferGetBytesPerRow(mask)
    memset(base, 0, stride * 64)
    CVPixelBufferUnlockBaseAddress(mask, [])
    XCTAssertFalse(PhotoEffects.hasPortraitForeground(mask))

    XCTAssertEqual(CVPixelBufferLockBaseAddress(mask, []), kCVReturnSuccess)
    memset(base, 128, stride * 64)
    CVPixelBufferUnlockBaseAddress(mask, [])
    XCTAssertFalse(PhotoEffects.hasPortraitForeground(mask))

    XCTAssertEqual(CVPixelBufferLockBaseAddress(mask, []), kCVReturnSuccess)
    for y in 16..<48 { memset(base.advanced(by: y * stride + 16), 255, 32) }
    CVPixelBufferUnlockBaseAddress(mask, [])
    XCTAssertTrue(PhotoEffects.hasPortraitForeground(mask))
  }
}

extension QualityTests {
  func testFlashChoices() {
    XCTAssertEqual(FlashChoice.auto.native, .auto)
    XCTAssertFalse(FlashChoice.off.needsLight(luma: 0, exposure: 0.1, iso: 800))
    XCTAssertTrue(FlashChoice.on.needsLight(luma: 220, exposure: 0.001, iso: 40))
    XCTAssertFalse(FlashChoice.auto.needsLight(luma: 180, exposure: 0.001, iso: 40))
    XCTAssertTrue(FlashChoice.auto.needsLight(luma: 32, exposure: 0.01, iso: 200))
    XCTAssertTrue(FlashChoice.auto.needsLight(luma: 100, exposure: 0.05, iso: 600))
  }

  func testModeDrag() {
    XCTAssertEqual(CameraMode.photo.dragDestination(distance: -86, predicted: -140), .portrait)
    XCTAssertEqual(CameraMode.portrait.dragDestination(distance: 86, predicted: 100), .photo)
    XCTAssertEqual(CameraMode.photo.dragDestination(distance: 5, predicted: 110), .photo)
    XCTAssertEqual(CameraMode.photo.dragDestination(distance: 80, predicted: 95), .video)
  }

  func testStylePresets() {
    var effects = PhotoEffects()
    effects.selectStyle(.vibrant)
    XCTAssertEqual(effects.tone, 50)
    effects.warmth = -27
    effects.selectStyle(.standard)
    XCTAssertFalse(effects.colorAdjusted)
    effects.tone = 10
    XCTAssertTrue(effects.colorAdjusted)
  }
}

extension QualityTests {
  func testSelfieFlipsOnlyHorizontalAxisAfterRotation() {
    let image = CIImage(bitmapData: Data([10, 20, 30, 40, 50, 60]), bytesPerRow: 3,
                        size: CGSize(width: 3, height: 2), format: .L8, colorSpace: nil)
    let context = CIContext()
    func pixels(_ source: CIImage) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: 6)
      context.render(source, toBitmap: &bytes, rowBytes: Int(source.extent.width),
                     bounds: source.extent, format: .L8, colorSpace: nil)
      return bytes
    }
    for angle in [CGImagePropertyOrientation.up, .right, .down, .left] {
      let upright = image.oriented(angle)
      let source = pixels(upright)
      XCTAssertNotEqual(source.first, source.last)
      XCTAssertEqual(pixels(upright.selfieMirrored(false)), source)
      let width = Int(upright.extent.width)
      let expected = stride(from: 0, to: 6, by: width).flatMap { source[$0..<($0 + width)].reversed() }
      XCTAssertEqual(pixels(upright.selfieMirrored(true)), expected)
    }
  }

  func testLockedImportRetry() throws {
    let files = FileManager.default
    let session = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let queue = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      try? files.removeItem(at: session)
      try? files.removeItem(at: queue)
    }
    try files.createDirectory(at: session, withIntermediateDirectories: true)
    let name = UUID().uuidString + ".heic"
    let bytes = Data([0, 1, 2])
    try bytes.write(to: session.appendingPathComponent(name))
    try LockedPhotoImporter.stage(session, in: queue)
    try LockedPhotoImporter.stage(session, in: queue)
    XCTAssertEqual(try files.contentsOfDirectory(atPath: queue.path), [name])
    XCTAssertEqual(try Data(contentsOf: queue.appendingPathComponent(name)), bytes)
  }
}
