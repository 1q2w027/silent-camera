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
