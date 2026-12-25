# Foldables and displays

- `offsider displays --device <DEVICE_ID>` lists a device's displays and marks the active one. Input, `describe-ui` and `screenshot` use the active display. `screenshot --display <id>` captures another one only while it is active: the default password mask reads the tree, which describes the active display alone, so an inactive one is withheld (`mask_unproven`). Fold or unfold first (`posture`). `describe-ui --display <id>` fails with a hint when that display is not active, so a script can check it reads the screen it expects.
- `describe-ui` `screen.display.id` is `main` on a device with one display, and `cover` or `inner` on every foldable (simulator, emulator or phone); `--display main` on a foldable exits 64. `screen.posture` is null unless the device folds.
- `offsider posture --device <DEVICE_ID>` reads a foldable's posture (`closed` uses the cover display, `open` the inner one). `posture open|closed|half-opened` folds an Android emulator or the iPhone Duo simulator (`--angle <0-180>` sets the hinge); it returns once the display has swapped and a Duo folded on its side has finished turning, so read `describe-ui` again afterwards. On an allowed foldable phone, such as a Samsung foldable, setting a posture is a `cmd device_state` override that stays until `offsider posture reset --device <serial>` (or `session stop`, or a reboot): reset it when done. A state that is not the posture's own name is shown beside it, as `posture open (One UI DUAL)`, and `--json` carries it in `state`; One UI's `TENT` (half-folded, hinge up, cover lit) reads as `posture half-opened (One UI TENT)` with the cover as the display, and `DUAL` and `REAR_DUAL` (both panels lit) as `open`.
- Unfolded in portrait, the Duo's inner display is landscape-shaped (951 x 669 pt).
- Input on the Duo's inner display goes through the simulator's input daemon (`dtuhidd`), and Offsider asks it twice. When it still refuses, input exits 1 (`input_failed`) naming it: run `offsider doctor --device <UDID>`, then ask the user before restarting the simulator with `offsider shutdown <UDID>`, then `offsider boot <UDID>`, or fold it to use the cover display.
- Folding a Pixel emulator puts "Swipe up to continue" over the app on the cover; swipe up from the bottom edge before reading the app.

```bash
offsider displays --device <DEVICE_ID>
offsider posture open --device <DEVICE_ID>
offsider screenshot --display cover --output cover.png --device <DEVICE_ID>
```
- `posture` warns when the hinge and the display disagree, as they can while a move lands: read again before relying on either. `--json` then adds `disagreement` with both reads and the angle.
