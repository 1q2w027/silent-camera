# Silent Camera

A native iPhone camera for iOS 18 and later. The primary hardware test target is iPhone 15 Pro. Built with Xcode and Apple frameworks. No server, analytics or third-party runtime dependencies.

## Install on your phone

1. Open `SilentCamera.xcodeproj` in Xcode. Select the SilentCamera scheme.
2. Sign in under Xcode → Settings → Accounts. Choose a team under Signing & Capabilities or set `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in a local, ignored `Local.xcconfig`. Forks may need their own unique bundle identifier.
3. Connect and unlock your iPhone, trust the Mac, and enable Developer Mode under Privacy & Security if prompted.
4. Select the phone as the run destination and press ⌘R. Rebuild when the development profile expires.

The checked-in project works without XcodeGen. After changing target settings in `project.yml`, regenerate with `xcodegen generate`. Keep personal configuration in Local.xcconfig.

## Capture

Choose Photo or Video by swiping or tapping the mode. Tap to focus, adjust exposure with the slider, pinch to zoom, or choose a lens. The 2× button zooms the main camera. The lightning bolt controls continuous light. Use the top-right menu for timer, grid and level, crop, and Camera details. The last capture can be reviewed or shared from the thumbnail.

Photo mode checks [Apple’s suppression capability](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/isshuttersoundsuppressionsupported) before requesting a native still with suppression. Otherwise it uses a frame from the live feed. The app never intentionally requests an audible native fallback. **Test the device before relying on silence.** System behavior and resolution depend on device, region, lens and OS.

Full keeps the source aspect ratio. Other ratios crop. The app scores available 8-bit bi-planar formats for retained pixels, allows slower photo feeds and requests full-size buffers. The live path compares up to three recent frames, rejects motion, and blends similar low-light frames after checking alignment. It writes high-quality HEIF with JPEG fallback. This path does not reproduce Apple's still-photo pipeline. Camera details shows the delivered feed size and most recent photo dimensions. Pixel dimensions alone do not measure resolved detail.

Video requests 4K or 1080p at 30 or 60 fps, depending on support. Check Camera details for the selected rate and actual size. HEVC video and optional AAC audio are muxed into MOV. Denying microphone access records without audio. Saving requires only Photos add access. Opening the bottom-left viewer requests read/write access. Choose full or limited access for browsing, or decline to review this session’s temporary copies only. If saving fails, share the temporary copy before leaving the session.

Swipe horizontally to browse, tap the filmstrip to jump, and pinch or double-tap to zoom. Tap the photo to hide the controls. Swipe down to return to the camera. Favorites and confirmed deletions affect the actual Photos library. iCloud items may download through Photos when viewed.

## Verification

Run ⌘U in an English-language simulator with the stock sample photo library to exercise the gallery and for crop, motion rejection, still encoding and movie timing/orientation tests. The simulator displays the controls without a live camera.

On hardware, repeat for front and rear cameras, both portrait and landscape capture, and with the ringer on and off.

- Check photo capture, video start and stop from a second device for audible cues. Check recorded audio separately.
- Compare Full and 4:3 dimensions on each lens. Compare fine print, moving subjects and dim scenes against Camera using the same framing. Check sharpness, noise and ghosting at 100%.
- Check zoom, focus, exposure, volume buttons, countdown cancellation, grid, level, torch, Photos permissions, sharing and switching cameras.
- Record each video preset and check playback orientation, duration, frame rate and lip sync. Test backgrounding and interruptions.
- Profile repeated shots and sustained recording with Instruments for latency, dropped frames, thermal load and memory.

## Contributing

Issues and pull requests are welcome. Please describe the device, iOS version, reproduction steps, and test results when reporting a problem. Do not include private photos, signing credentials, or personal data in reports or commits.

## License

MIT. Use with consent and follow local rules.

### Gallery performance checks

The UI test repeats the simulator sample assets 10,000 times by index. This stresses scrolling and opening the newest item without creating any photos. It checks horizontal browsing, a filmstrip jump, item information, returning to the camera, and three repeat openings. The 300 ms threshold covers time from the open action to photo layout after permission is granted. It excludes the initial authorization dialog and does not measure physical display latency.

For a debug-only phone benchmark, after granting access, launch with the `-timeGallery` argument. It displays the latest media on the phone three times and records elapsed times in the app's temporary `gallery-timing.txt`. The file contains timing events and media type only. Launch normally to use the camera. No synthetic library entries are added to the phone.
