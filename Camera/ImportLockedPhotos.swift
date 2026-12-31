import Foundation
import LockedCameraCapture
import Photos

// Only the unlocked app can read completed sessions. Use the capture UUID as
// the queue key, including when a session must be staged again after a crash.
actor LockedPhotoImporter {
  static let shared = LockedPhotoImporter()
  private let manager = LockedCameraCaptureManager.shared
  private var running = false
  private var retry = false

  func importPending() async -> Bool {
    if running {
      retry = true
      return true
    }
    running = true
    defer { running = false }
    var succeeded = true
    repeat {
      retry = false
      do {
        try await drain()
      } catch {
        succeeded = false
      }
    } while retry
    return succeeded
  }

  private func drain() async throws {
    let files = FileManager.default
    let queue = URL.applicationSupportDirectory.appending(path: "LockedPhotos", directoryHint: .isDirectory)
    for session in manager.sessionContentURLs {
      try Self.stage(session, in: queue)
      try await manager.invalidateSessionContent(at: session)
    }
    guard files.fileExists(atPath: queue.path) else { return }
    let photos = try files.contentsOfDirectory(at: queue, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    guard !photos.isEmpty else { return }
    let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard permission == .authorized || permission == .limited else {
      throw CocoaError(.fileWriteNoPermission)
    }
    // Transfer ownership in the Photos transaction. A failed import leaves
    // the file in the queue for the next foreground activation.
    for photo in photos {
      try await PHPhotoLibrary.shared().performChanges {
        let options = PHAssetResourceCreationOptions()
        options.shouldMoveFile = true
        PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: photo, options: options)
      }
    }
  }

  static func stage(_ session: URL, in queue: URL) throws {
    let files = FileManager.default
    try files.createDirectory(at: queue, withIntermediateDirectories: true)
    for photo in try files.contentsOfDirectory(at: session, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
      guard ["heic", "jpg"].contains(photo.pathExtension),
            UUID(uuidString: photo.deletingPathExtension().lastPathComponent) != nil
      else { throw CocoaError(.fileReadUnknown) }
      let destination = queue.appendingPathComponent(photo.lastPathComponent)
      if !files.fileExists(atPath: destination.path) {
        try Data(contentsOf: photo, options: .mappedIfSafe).write(to: destination, options: .atomic)
      }
    }
  }
}
