import AppIntents
import Foundation

struct OpenSilentCamera: CameraCaptureIntent {
  static let title: LocalizedStringResource = "Open Silent Camera"

  static let requested = Notification.Name("SilentCamera.openViewfinder")

  @MainActor
  func perform() async throws -> some IntentResult {
    NotificationCenter.default.post(name: Self.requested, object: nil)
    return .result()
  }
}
