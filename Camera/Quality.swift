import AVFoundation
import Accelerate
import CoreImage
import Metal
import UIKit
import UniformTypeIdentifiers
import Vision

enum Ratio: String, CaseIterable {
  case full = "Full"
  case standard = "4:3"
  case wide = "16:9"
  case square = "1:1"
  func aspect(_ source: CGFloat) -> CGFloat {
    switch self {
    case .full: return source
    case .standard: return 4 / 3
    case .wide: return 16 / 9
    case .square: return 1
    }
  }
  func crop(_ rect: CGRect) -> CGRect {
    let a = aspect(max(rect.width, rect.height) / min(rect.width, rect.height))
    let target = rect.width > rect.height ? a : 1 / a
    let w = floor(min(rect.width, rect.height * target) / 2) * 2
    let h = floor(min(rect.height, rect.width / target) / 2) * 2
    return CGRect(x: floor(rect.midX - w / 2), y: floor(rect.midY - h / 2), width: w, height: h)
  }
}

struct Frame {
  let buffer: CVPixelBuffer
  let time: Double
  let samples: [Float]
  let sharpness: Float
  init(_ pixel: CVPixelBuffer, time: Double) {
    buffer = pixel
    self.time = time
    CVPixelBufferLockBaseAddress(pixel, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    let base = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
    let w = CVPixelBufferGetWidth(pixel)
    let h = CVPixelBufferGetHeight(pixel)
    var values = [Float]()
    var edges = [Float]()
    for y in stride(from: h / 10, to: h * 9 / 10, by: max(1, h / 48)) {
      for x in stride(from: w / 10, to: w * 9 / 10, by: max(1, w / 64)) {
        let i = y * row + x
        values.append(Float(base[i]))
        edges.append(
          Float(base[i]) * 4 - Float(base[i - 1]) - Float(base[i + 1]) - Float(base[i - row])
            - Float(base[i + row]))
      }
    }
    samples = values
    sharpness = vDSP.rootMeanSquare(edges)
  }
  func matches(_ other: Frame) -> Bool {
    guard samples.count == other.samples.count else { return false }
    let differences = vDSP.absolute(vDSP.subtract(samples, other.samples))
    return vDSP.mean(differences) < 4 && vDSP.maximum(differences) < 32
  }
}

final class Processor {
  let context = MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0) } ?? CIContext()
  // Register small hand movements before blending. Skip unreliable estimates.
  private func aligned(_ frame: Frame, to reference: Frame) -> CIImage? {
    let image = CIImage(cvPixelBuffer: frame.buffer)
    if frame.sharpness < 1 && reference.sharpness < 1 { return image }
    let request = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: reference.buffer)
    let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer)
    guard (try? handler.perform([request])) != nil,
      let registration = request.results?.first as? VNImageTranslationAlignmentObservation
    else { return nil }
    let shift = registration.alignmentTransform
    guard abs(shift.tx) <= 2, abs(shift.ty) <= 2 else { return nil }
    return image.clampedToExtent().transformed(by: shift).cropped(to: image.extent)
  }
  func photo(
    _ frames: [Frame], orientation: CGImagePropertyOrientation, ratio: Ratio,
    portrait: Bool = false, effects: PhotoEffects = PhotoEffects(), mirror: Bool = false
  ) -> Data? {
    guard let latest = frames.last else { return nil }
    let recent = frames.filter { latest.time - $0.time < 0.11 }
    let best = recent.filter { $0.matches(latest) }.max { $0.sharpness < $1.sharpness } ?? latest
    var image = CIImage(cvPixelBuffer: best.buffer)
    let dark = vDSP.mean(best.samples) < 105
    if dark {
      var count: CGFloat = 1
      for f in recent where f.time != best.time && best.matches(f) {
        guard let aligned = aligned(f, to: best) else { continue }
        count += 1
        image = image.applyingFilter(
          "CIDissolveTransition",
          parameters: [
            kCIInputTargetImageKey: aligned, kCIInputTimeKey: 1 / count,
          ])
      }
      image = image.applyingFilter(
        "CINoiseReduction", parameters: ["inputNoiseLevel": 0.018, "inputSharpness": 0.35])
    }
    image = image.applyingFilter(
      "CISharpenLuminance", parameters: [kCIInputSharpnessKey: dark ? 0.16 : 0.32])
    image = image.oriented(orientation).selfieMirrored(mirror)
    return encode(effects.render(image, portrait: portrait), ratio: ratio)
  }
  func encode(_ image: CIImage, ratio: Ratio) -> Data? {
    let rect = ratio.crop(image.extent)
    let result = image.cropped(to: rect).transformed(
      by: .init(translationX: -rect.minX, y: -rect.minY))
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let options = [
      CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String):
        0.98
    ]
    return context.heifRepresentation(
      of: result, format: .RGBA8, colorSpace: space, options: options)
      ?? context.jpegRepresentation(of: result, colorSpace: space, options: options)
  }
}

// Register successive portrait frames at reduced resolution. Only retain the new
// center strip of each frame so memory stays bounded during a horizontal sweep.
final class Panorama {
  private let context = CIContext()
  private var previous: [UInt8]?
  private var strips: [CGImage] = []
  private(set) var width = 0
  private var last = -Double.infinity
  private var direction = 0
  func append(_ image: CIImage, at time: Double) {
    guard time - last >= 0.075, width < 7800 else { return }
    last = time
    let scale = min(1, 1080 / image.extent.height)
    let scaled = image.transformed(by: .init(scaleX: scale, y: scale))
    guard let frame = context.createCGImage(scaled, from: scaled.extent) else { return }
    // Compare horizontal bands to tolerate small vertical hand movements.
    let w = frame.width
    let rows = 16
    guard
      let sample = CGContext(
        data: nil, width: w, height: rows, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let bytes = sample.data
    else { return }
    sample.interpolationQuality = .high
    sample.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: rows))
    let current = Array(
      UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: w * rows))
    guard let previous, previous.count == current.count else {
      self.previous = current
      return
    }
    var dx = 0
    var best = Int.max
    var baseline = 0
    let limit = w / 4
    for shift in -limit...limit {
      var error = 0
      for row in 1..<(rows - 1) {
        let offset = row * w
        for x in stride(from: limit, to: w - limit, by: 9) {
          error += abs(Int(previous[offset + x]) - Int(current[offset + x - shift]))
        }
        if error > best && shift != 0 { break }
      }
      if shift == 0 { baseline = error }
      if error < best {
        best = error
        dx = shift
      }
    }
    let step = abs(dx)
    guard step >= 5, step < limit, best * 10 < baseline * 9 else { return }
    if direction == 0 { direction = dx.signum() }
    guard dx.signum() == direction else { return }
    let x = dx > 0 ? frame.width / 2 - step : frame.width / 2
    guard let strip = frame.cropping(to: CGRect(x: x, y: 0, width: step, height: frame.height))
    else { return }
    // Cropped CGImages retain the full source until copied.
    guard
      let copy = CGContext(
        data: nil, width: step, height: frame.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return }
    copy.draw(strip, in: CGRect(x: 0, y: 0, width: step, height: frame.height))
    guard let compact = copy.makeImage() else { return }
    strips.append(compact)
    width += step
    self.previous = current
  }
  func result() -> CIImage? {
    guard let height = strips.first?.height, width >= 120,
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    var x = 0
    for strip in strips {
      ctx.draw(
        strip,
        in: CGRect(
          x: direction > 0 ? x : width - x - strip.width, y: 0, width: strip.width, height: height))
      x += strip.width
    }
    return ctx.makeImage().map { CIImage(cgImage: $0) }
  }
}

struct PhotoEffects: Equatable {
  enum Style: String, CaseIterable {
    case standard = "Standard"
    case rich = "Rich"
    case vibrant = "Vibrant"
    case warm = "Warm"
    case cool = "Cool"
  }
  enum Filter: String, CaseIterable {
    case original = "Original"
    case mono = "Mono"
    case noir = "Noir"
    case tonal = "Tonal"
    case fade = "Fade"
  }
  var style = Style.standard
  var filter = Filter.original
  var blurStrength: CGFloat = 1
  var tone: Double = 0
  var warmth: Double = 0
  var styleAdjusted: Bool { style != .standard || tone != 0 || warmth != 0 }
  var colorAdjusted: Bool { styleAdjusted || filter != .original }
  mutating func selectStyle(_ next: Style) {
    style = next
    tone = next == .vibrant ? 50 : next == .rich ? -50 : 0
    warmth = next == .warm ? 50 : next == .cool ? -50 : 0
  }

  // Vision can return a valid mask containing only background. Blending with
  // that mask would blur the entire frame.
  static func hasPortraitForeground(_ mask: CVPixelBuffer) -> Bool {
    guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
      CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess
    else { return false }
    defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(mask) else { return false }
    let width = CVPixelBufferGetWidth(mask)
    let height = CVPixelBufferGetHeight(mask)
    let stride = CVPixelBufferGetBytesPerRow(mask)
    let minimum = max(1, width * height / 100)
    var foreground = 0
    for y in 0..<height {
      let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
      for x in 0..<width where row[x] >= 192 {
        foreground += 1
        if foreground >= minimum { return true }
      }
    }
    return false
  }

  func render(_ input: CIImage, portrait: Bool, preview: Bool = false) -> CIImage {
    var image = input
    if portrait {
      let request = VNGeneratePersonSegmentationRequest()
      request.qualityLevel = preview ? .fast : .accurate
      request.outputPixelFormat = kCVPixelFormatType_OneComponent8
      let handler = VNImageRequestHandler(ciImage: image)
      if (try? handler.perform([request])) != nil, let result = request.results?.first,
        Self.hasPortraitForeground(result.pixelBuffer)
      {
        let mask = CIImage(cvPixelBuffer: result.pixelBuffer)
        let scaled = mask.transformed(
          by: .init(
            scaleX: image.extent.width / mask.extent.width,
            y: image.extent.height / mask.extent.height))
        let blur = image.clampedToExtent().applyingGaussianBlur(
          sigma: image.extent.width * blurStrength / 160)
        image = image.applyingFilter(
          "CIBlendWithMask",
          parameters: [
            kCIInputBackgroundImageKey: blur.cropped(to: image.extent),
            kCIInputMaskImageKey: scaled.applyingGaussianBlur(sigma: 3),
          ])
      }
    }

    switch style {
    case .standard: break
    case .rich, .vibrant:
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [
          kCIInputContrastKey: style == .rich ? 1.19 : 1.04,
          kCIInputSaturationKey: style == .rich ? 1.04 : 1.28,
        ])
    case .warm, .cool: break
    }
    if tone != 0 {
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [kCIInputContrastKey: 1 - tone * 0.001, kCIInputBrightnessKey: tone * 0.0006])
    }
    if warmth != 0 {
      image = image.applyingFilter(
        "CITemperatureAndTint",
        parameters: [
          "inputNeutral": CIVector(x: 6500, y: 0),
          "inputTargetNeutral": CIVector(x: 6500 - warmth * 18, y: 0),
        ])
    }
    if filter != .original { image = image.applyingFilter("CIPhotoEffect" + filter.rawValue) }
    if image === input { return input }
    return image.cropped(to: input.extent)
  }
}

extension CIImage {
  // Mirror across the upright image so landscape selfies also flip left to right.
  func selfieMirrored(_ enabled: Bool) -> CIImage {
    enabled ? oriented(.upMirrored) : self
  }
}
