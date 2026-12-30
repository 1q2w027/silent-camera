# Camera comparison on iPhone 15 Pro

Compared Apple Camera and Silent Camera on the same wired phone running iOS 27.0.1. Screenshots below are crops from the device. These comparisons cover the interface. They do not establish image quality or acoustic silence.

## Home Screen

Apple Camera is on the left. Silent Camera is on the right. The new lens artwork is slightly darker and the surrounding material is brighter. The different background colors at the corners come from the wallpaper. Only the current Home Screen appearance was tested.


## Controls

Apple Camera is above Silent Camera. In this close-focus scene, both show the active macro flower and yellow border around Camera Controls. The flower shape, button fill and ring thickness differ slightly.


## Device checks

| Check | Evidence |
| --- | --- |
| Macro | The first attempt changed the symbol but left the ultra-wide camera active. After the correction, diagnostic reads showed a switch to wide and back to ultra-wide. |
| Zoom | Camera feedback on the physical phone showed 2×, 3×, 1×, 0.5×, and 1×. Tapping 1× again cycled through 1.2×, 1.5× and 1×. The main camera uses 24, 28 and 35 mm equivalent framing. |
| Zoom dial | Opening the dial initially triggered a focal-length change on release. The repeated test stayed at 1×. |
| Rotation | Compared the angle of the six-dot button using screen recordings sampled at 60 Hz. Apple's portrait-to-landscape motion progressed through roughly 13°, 27°, 40° and 52° at successive 33 ms intervals. The adjusted build showed 13°, 27°, 41° and 52° after aligning the start of visible motion. Sampling cannot establish input latency or precise display frame timing. |
| Effects | Exercised the Styles panel, the Rich setting, switching to Portrait and returning to Photo. The simulator also rendered every style and filter combination. |

## Follow-up on iPhone 15 Pro

- Apple Camera’s Styles view showed five pages and a bottom Tone and Warmth panel. Vibrant showed 50 and 0. Silent Camera uses the same preset values and its own Core Image rendering. The page edges use the current feed. They do not render separate neighboring presets.
- The Flash picker moves the shutter and zoom row up by 102 points on the 393 × 852 point display. The simulator exercised Auto, On and Off. Physical flash timing and exposure remain unverified.
- A drag across the mode labels switched Photo to Portrait and back. The 1× control showed 28 mm and accepted a direct selection of 35 mm.
- At 3× the triple camera reported Wide in the test scene. Use Telephoto selected the physical back telephoto camera at 4032 × 3024 and 30 fps. This checks preview input, not saved image quality. The explicit override is an additional Silent Camera control.

## Remaining differences

The top controls and panel differ from Apple Camera. Live Photos, Apple's computational Night mode, Spatial capture and editable depth metadata are absent. The app uses its own image effects and person mask. Camera Control highlighting is based on local settings and observed macro state. Some formats and older devices require a physical lens change, which can interrupt the preview.

Real shutter sounds, saved image quality, video audio and real burst and hold-to-record files were not tested. The shutter test uses simulated inputs. The gallery test uses the simulator library. No personal photo library changes were required.
