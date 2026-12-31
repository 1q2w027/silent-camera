import AppIntents
import SwiftUI
import WidgetKit

@main
struct SilentCameraControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "SilentCamera.Capture") {
      ControlWidgetButton(action: OpenSilentCamera()) {
        Label("Silent Camera", systemImage: "camera.aperture")
      }
    }
    .displayName("Silent Camera")
    .description("Take a photo from the Lock Screen.")
  }
}
