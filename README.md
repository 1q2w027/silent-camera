# Silent Camera

A native iPhone camera for iOS 18 and later. The primary test target is iPhone 15 Pro running iOS 27.0.1. Built with Xcode 27.3 and Apple frameworks. No server, analytics or third-party runtime dependencies.

## Install on your phone

1. Open `SilentCamera.xcodeproj` in Xcode. Select the SilentCamera scheme.
2. Sign in under Xcode → Settings → Accounts. Choose a team under Signing & Capabilities or set `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in a local, ignored `Local.xcconfig`. Forks may need their own unique bundle identifier.
3. Connect and unlock your iPhone, trust the Mac, and enable Developer Mode under Privacy & Security if prompted.
4. Select the phone as the run destination and press ⌘R. Rebuild when the development profile expires.

The checked-in project works without XcodeGen. After changing target settings in `project.yml`, regenerate with `xcodegen generate`. Keep personal configuration in Local.xcconfig.

## Capture

Drag directly on the bottom mode strip, tap a neighboring mode or swipe across the viewfinder. The six-dot button beside the shutter opens Camera Controls. Swipe up to open the panel or down to dismiss it. Tap to focus, drag vertically to change exposure, or hold to lock focus and exposure on supported lenses. Pinch to zoom, or hold a lens button and drag across the dial. Compatible virtual cameras switch lenses automatically. On iPhone 15 Pro, tapping the selected 1× button in Photo cycles between 24, 28 and 35 mm equivalent framing. You can also tap one of the three focal lengths above the zoom row. These are crops from the main camera when it is active. At 3×, iOS may use a wider camera in close focus or low light. If that happens on the iPhone 15 Pro in Photo, tap Use Telephoto to switch to the physical telephoto camera. It may have trouble focusing nearby. Choose a smaller zoom stop to return to automatic switching. Camera Controls → Details reports the active lens.

Tap the bolt to choose Auto, On or Off. Supported silent native stills use hardware flash. The live-frame path briefly turns on the LED for On or when Auto detects low brightness or a long high-ISO exposure. Burst and front camera captures skip flash. Video has a separate continuous light setting.

Tap Styles above the viewfinder to swipe through presets. Drag Tone or Warmth to adjust the preview and saved image. Double-tap a value to zero it or tap reset to return to Standard.

The flower button switches automatic macro on or off when the camera moves to the ultra-wide lens at close range. Tap the bottom-left thumbnail to review captures.

- Photo supports a timer, grid and level, aspect ratios, styles and filters. Hold the shutter with the timer off to switch to video until you release it. Drag left promptly for a sequence of silent stills. Burst images use the live feed and save individually. Switching to video may require microphone permission or take longer than a short press.
- The yellow ring around Camera Controls indicates active adjustments, including the timer, exposure, crop, color, macro or depth settings.
- Portrait uses fast person segmentation for the live preview and a higher quality pass for the saved photo. Adjust blur under Depth. Scenes without a detected person can produce an ordinary still.
- Pano builds a horizontal image from successive vertical strips. Hold the phone upright, tap the shutter, pan steadily across a textured scene, and tap again. This is experimental. Vertical movement, moving subjects and low contrast can produce seams or gaps.
- Video includes HD and 4K settings. Cinematic uses the system depth effect on compatible iOS 26+ devices and saves a rendered movie without editable focus metadata.
- Slo-Mo requests 120 fps for 30 fps playback. Time-Lapse samples at half-second intervals for 15× playback. Both omit audio.

Photo mode checks [Apple’s suppression capability](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/isshuttersoundsuppressionsupported) before requesting a native still with suppression. Otherwise it uses a frame from the live feed. The app never intentionally requests an audible native fallback. **Test the device before relying on silence.** System behavior and resolution depend on device, region, lens and OS.

Full keeps the source aspect ratio. Other ratios crop. The app scores available 8-bit bi-planar formats for retained pixels, allows slower photo feeds and requests full-size buffers. The live path compares up to three recent frames, rejects motion, and blends similar low-light frames after checking alignment. It writes high-quality HEIF with JPEG fallback. This path does not reproduce Apple's still-photo pipeline. Camera details shows the delivered feed size and most recent photo dimensions. Pixel dimensions alone do not measure resolved detail.

Standard Video requests 4K or 1080p at 30 or 60 fps, depending on support. Check Camera details for the selected rate and actual size. HEVC video and optional AAC audio are muxed into MOV. Denying microphone access records without audio. Saving requires only Photos add access. Opening the bottom-left viewer requests read/write access. Choose full or limited access for browsing, or decline to review this session’s temporary copies only. If saving fails, share the temporary copy before leaving the session.

Swipe horizontally to browse, tap the filmstrip to jump, and pinch or double-tap to zoom. Tap the photo to hide the controls. Swipe down to return to the camera. Favorites and confirmed deletions affect the actual Photos library. iCloud items may download through Photos when viewed.

## Verification

Run ⌘U in an English-language simulator with the stock sample photo library to exercise the gallery and for crop, motion rejection, still encoding and movie timing/orientation tests. The simulator displays the controls without a live camera. Tests include reference control geometry, mode navigation, panorama registration and retimed movie duration.

On hardware, repeat for front and rear cameras, both portrait and landscape capture, and with the ringer on and off.

- Check photo capture, video start and stop from a second device for audible cues. Check recorded audio separately.
- Compare Full and 4:3 dimensions on each lens. Compare fine print, moving subjects and dim scenes against Camera using the same framing. Check sharpness, noise and ghosting at 100%.
- Check zoom, focus, exposure, volume buttons, countdown cancellation, grid, level, torch, Photos permissions, sharing and switching cameras.
- Record each video preset and check playback orientation, duration, frame rate and lip sync. Test backgrounding and interruptions.
- Profile repeated shots and sustained recording with Instruments for latency, dropped frames, thermal load and memory.

## License

MIT. Use with consent and follow local rules.

### Gallery performance checks

The UI test repeats the simulator sample assets 10,000 times by index. This stresses scrolling and opening the newest item without creating any photos. It checks horizontal browsing, a filmstrip jump, item information, returning to the camera, and three repeat openings. The 300 ms threshold covers time from the open action to photo layout after permission is granted. It excludes the initial authorization dialog and does not measure physical display latency.

For a debug-only phone benchmark, after granting access, launch with the `-timeGallery` argument. It displays the latest media on the phone three times and records elapsed times in the app's temporary `gallery-timing.txt`. The file contains timing events and media type only. Launch normally to use the camera. No synthetic library entries are added to the phone.
