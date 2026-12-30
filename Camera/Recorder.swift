import AVFoundation

// Accessed only on the capture queue. Start the timeline on the first video sample.
final class Recorder {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mov")
  let writer: AVAssetWriter
  let video: AVAssetWriterInput
  var audio: AVAssetWriterInput?
  var start: CMTime?
  let speed: Double
  private var frameIndex: Int64 = 0
  init(size: CMVideoDimensions, fps: Int, angle: CGFloat, microphone: Bool, speed: Double = 1)
    throws
  {
    self.speed = speed
    writer = try AVAssetWriter(outputURL: file, fileType: .mov)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.hevc,
      AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: Int(size.width) * Int(size.height) * fps / 6
      ],
    ]
    guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
      throw CocoaError(.fileWriteUnknown)
    }
    video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    video.transform = CGAffineTransform(rotationAngle: angle * .pi / 180)
    video.expectsMediaDataInRealTime = true
    guard writer.canAdd(video) else { throw CocoaError(.fileWriteUnknown) }
    writer.add(video)
    if microphone {
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
          AVEncoderBitRateKey: 128000,
        ])
      input.expectsMediaDataInRealTime = true
      guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
      writer.add(input)
      audio = input
    }
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
  }
  func append(_ sample: CMSampleBuffer, isVideo: Bool) -> Bool {
    guard writer.status == .writing else { return false }
    let time = CMSampleBufferGetPresentationTimeStamp(sample)
    if start == nil && isVideo {
      writer.startSession(atSourceTime: time)
      start = time
    }
    guard let start, time >= start, let input = isVideo ? video : audio,
      input.isReadyForMoreMediaData
    else { return true }
    if speed != 1 {
      guard isVideo else { return true }
      let offset = CMTime(value: frameIndex, timescale: 30)
      if speed > 1 && (time - start).seconds + 0.001 < offset.seconds * speed { return true }
      var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 30),
        presentationTimeStamp: start + offset, decodeTimeStamp: .invalid)
      var copy: CMSampleBuffer?
      guard
        CMSampleBufferCreateCopyWithNewTiming(
          allocator: nil, sampleBuffer: sample,
          sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
        let copy
      else { return false }
      frameIndex += 1
      return input.append(copy)
    }
    return input.append(sample)
  }
  func finish(_ completion: @escaping (URL?) -> Void) {
    guard start != nil, writer.status == .writing else {
      writer.cancelWriting()
      completion(nil)
      return
    }
    video.markAsFinished()
    audio?.markAsFinished()
    writer.finishWriting { [self] in completion(writer.status == .completed ? file : nil) }
  }
}
