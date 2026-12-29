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
  func photo(_ frames: [Frame], orientation: CGImagePropertyOrientation, ratio: Ratio) -> Data? {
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
    return encode(image.oriented(orientation), ratio: ratio)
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
