import ExtensionKit
import LockedCameraCapture
import SwiftUI

@main
struct LockedCamera: LockedCameraCaptureExtension {
  var body: some LockedCameraCaptureExtensionScene {
    LockedCameraCaptureUIScene { session in
      Viewfinder(session: session).preferredColorScheme(.dark)
    }
  }
}
