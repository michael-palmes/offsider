# Physical iPhones and iPads

## Choosing and preparing the device

- Add it with one command. Run `offsider devices add --plan --json`: it lists each connected device with `testDeviceCommand`, `oneAppCommand` and any `ask`, needs no terminal and reaches no phone. Give the user the command that fits, whole, on its own line. It does the rest with one Touch ID: registers the device with its team, builds the runner and proves it answers. Use `testDeviceCommand` only when they said this device is kept for testing, never for a phone they use. `oneAppCommand` lasts 7 days and names the project's app when `offsider.login.json` does; without one, its menu lists the apps. You never run `devices add`: it exits 1 `person_required`.
- Which device: you may pick an added test device (`devices status --json` says `testDevice`), asking if there are several. Any other added device only when the user names it, in words such as "the iPad"; find its UDID in `offsider devices`, and never ask them to paste one. Pass the UDID to `--device` on every command (`OFFSIDER_DEVICE` never names one). A device no one added exits 7 `device_not_allowed` before anything reaches it. An allowance can lapse, and while it holds each command prints one stderr line saying it drives a physical device.
- Every command on a physical device leaves an audit record: the command, the device (hashed), the app and how it ended, never typed text or anything on screen. `offsider devices status --audit` shows the newest (`--last <n>`, `--device <ID>`, `--json`). Never delete or edit `~/.config/offsider/device-audit.log`: only a person clears it.
- USB only. A device on Wi-Fi, or one usbmuxd stops listing on USB, exits 7 with `device_not_wired`: ask the user to connect its cable. Offsider never pairs a device or taps Trust on it.
- The device needs Trust tapped, Developer Mode on (Settings > Privacy & Security) and, for input, Settings > Developer > UI Automation, then the developer certificate trusted (Settings > General > VPN & Device Management) once the runner installs. `devices add` asks for each by name and watches for it, so pass on the plan's `ask` as it reads; the plan's `firstRun` lists the later asks, and when `add` stops short of ready its `--json` `firstRun` lists those still owed.
- `offsider devices` shows the device with `kind` `physical`, `connection` `usb` or `network`, and a state: Booted (ready), Wireless, Untrusted, Developer Mode off, Preparing, Reconnecting or Unavailable. A hint on stderr says what to do for each problem state.
- Run `offsider doctor --device <UDID> --json` first. Its `ios-device.*` checks cover Xcode, CoreDevice, the listing, the connection, trust, Developer Mode, the developer disk image, the tunnel, the lock state, HID input (`hid` round-trips a barrier on the button socket), UI Automation, the session broker, usbmuxd, runner signing, the cached runner build (`runner-build`) and whether the device trusted the runner's certificate at its last start (`runner-trust`), read from this Mac without building or starting anything. `--fix` only mounts the developer disk image, on an allowed device named with `--device`. A device no one allowed reports one failing `device.policy` check and nothing else.
- iOS does not report UI Automation, so `ios-device.ui-automation` is a skip naming the Settings path: ask the user to check it. `ios-device.session` is a skip when no broker is running; doctor never starts one.
- `ios-device.runner-build` warns when the cached runner's provisioning profile has expired or ends within an hour: run the `runner build` its hint names to renew it. It also warns when no runner is built for the device's team and prefix yet (run the `runner build` its hint names, or hand it to the user when it says Touch ID), and fails when the last build hit another team's App ID or an unregistered device: give the user the command its hint names. `ios-device.runner-trust` fails when the device refused the runner's certificate at its last start: ask "Can you trust the developer certificate on <device name>?" (Settings > General > VPN & Device Management); it is a skip until the runner has started once.
- The device must stay unlocked. A locked device refuses input with exit 7 `device_locked`: run `offsider wake --device <UDID>`, and when a passcode stays up ask the user to unlock it, then retry. Offsider never types an iPhone passcode; `wake --unlock`, `stay-awake` and `unlock-code` are Android only.
- `offsider sleep --device <UDID>` turns the screen off to limit burn-in, and `offsider wake --device <UDID>` turns it back on. Neither needs `--app`, and each sends nothing when the screen is already as asked. Plain `button lock` also sleeps it; a hold of 0.40 s or more opens Siri.
- Ask the user to set Settings > Display & Brightness > Auto-Lock to Never while you drive the device: once the screen dims, the next press may only brighten it.

## Test devices

When `devices status --device <UDID> --json` says `"testDevice": true` with no `testDeviceOff`, the user has said this device holds nothing personal, and you may drive all of it:

- Leave out `--app`: commands read and drive what is in front, so a system alert or sheet shows in `describe-ui` and `tap --label Allow` taps it. Pass `--app` only to read one app that is in front.
- Safari, Settings, the home screen and the rest may be driven. Still ask before anything the safety rules name, such as signing in to an Apple account or erasing the device.
- The screen sleeps when the session goes idle or `session stop` ends it, and your next command wakes it.
- Only the user makes a device a test device, by running its `testDeviceCommand`; never suggest it for a phone they use.

## The session broker (Xcode 27)

- On an Xcode 27 host (CoreDevice 636 or later), the first screenshot or input on a device starts a session broker in the background, about 3 s. It holds the device's screen stream, its UniversalHID touchscreen and keyboard, and its hardware button socket, one broker per device.
- With it running: `tap` about 140 ms, `type` about 80 ms plus 30 ms a character and one read of the field, `button home` about 160 ms, a 0.3 s `swipe` about 370 ms and `screenshot` about 230 ms.
- The device shows its screen-sharing indicator while the broker runs. It stops after `--session-idle <seconds>` (or `OFFSIDER_IOS_SESSION_IDLE`) without a command (default 300; over 300, up to 3600, only on a test device), after 12 hours at its next idle moment, within 30 s of the device's allowance expiring or being removed (then `device_not_allowed`), or when the device goes. It serves only the Offsider build it runs from, so after an upgrade or rebuild the next command replaces it.
- `offsider session status --device <UDID> --json` shows the broker and the runner without starting either. After each check, run `offsider session stop --device <UDID>`: it stops both, clears the indicator and deletes `runner.log`. Add `--clean` only when you are done with the device for good, since the next session then rebuilds the runner: it still works after the allowance expired or was removed, and also uninstalls the runner apps from the device and deletes this device's runner builds and logs, and prints what only the Apple developer site removes (the provisioning profile, App IDs and the device's registration). `runner status` and `runner stop` (also `--clean`) cover the runner alone.
- The broker needs a logged-in desktop session on the Mac, not plain `ssh`, with its display awake (`caffeinate -d` for a long run). Without one, screenshots use `devicectl` (about 2.3 s, with a notice) and input falls back to the runner. `screenshot --json` says which took a shot (`capture`); a `devicectl` shot has a staged status bar (9:41), so never judge the status bar from one.
- Exit 1 `hid_broker_failed` means the broker failed and nothing was sent: retry once, then run `offsider session stop --device <UDID>` and retry. `input_outcome_unknown` means the broker stopped after the input was sent: check the screen before resending.

## What works where

| | Xcode 27, broker | Xcode 27, no broker | Xcode 26 |
| --- | --- | --- | --- |
| `devices`, `doctor`, `appearance`, `content-size`, `orientation` | yes | yes | yes |
| `screenshot` | stream | `devicectl` | `devicectl` |
| `describe-ui`, `wait`, `assert` (runner) | yes | yes | yes |
| Element and coordinate `tap`, `swipe`, `button home` | broker | runner | runner |
| `sleep`, `wake` | runner | runner | runner |
| Plain ASCII `type` | broker | runner | `xcode_too_old` |
| Plain ASCII `type --replace` | broker | runner | runner |
| Non-ASCII `type`, with or without `--replace` | runner | runner | runner |
| `key`, `key-sequence`, `key-combo`, `touch`, `gesture`, `drag`, `lock`, `side-button`, `siri` | broker | refused | `xcode_too_old` |

- `xcode_too_old` exits 9; its hint selects an installed Xcode 27 and runs its first launch, or says to install Xcode 27. The device can run iOS or iPadOS 26 or 27.
- A password field takes only US keyboard text through the broker, as XCTest logs what it types: where the table says runner, and for `--replace`, `type` into one exits 1 `secure_paste_refused` with nothing typed. Run `doctor` and ask the user to log in to the Mac's desktop.
- A text field showing only its placeholder reads `value: null`, with the placeholder in `native.hint` (`hint=` in `--summary` when it has no label or id).
- `apple-pay` is refused on a device: press `button side-button` twice instead. `app-switch` is refused too.

## The runner and `--app`

- The accessibility tree comes from a small XCUITest runner app. On first use Offsider builds it with `xcodebuild` (about a minute, with a line on stderr) and caches it under `~/Library/Caches/offsider/runner/`.
- It is signed with the team the user chose in `devices add`'s team menu, or, when the allowance names none, the team in `OFFSIDER_IOS_TEAM_ID` (10 letters and digits); a variable naming another team exits 64, so unset it. The team signed in to Xcode is never picked on its own. With neither, the command exits 9 with `team_missing`: give the user the command its hint names. The runner's bundle id prefix (default `com.mpalmes.offsider`) is the one the user saved with `devices add --runner-prefix <prefix>`, else `OFFSIDER_IOS_RUNNER_PREFIX`; a variable naming another prefix than the allowance's exits 64, so unset it. A saved prefix builds with no further Touch ID; the first build under a prefix only the variable names exits 1 `person_required` until the user runs `offsider runner build --device <UDID>` in their own terminal and confirms with Touch ID. `devices add --plan` fills the variable's prefix into its commands.
- A build that fails exits 1 with `runner_build_failed`, and its hint names the build log. When the hint is `offsider runner build --device <UDID> --register-device`, the device is not registered with the team: give the user that command, since only they may add it to their Apple team, with Touch ID. `devices add` normally does this in its one Touch ID. When the message says another Apple team already owns the runner's App ID, the team needs a prefix of its own: give the user the `devices add ... --runner-prefix` command its hint names, which saves the prefix and builds the runner in one Touch ID.
- Before each session starts, the built runner is checked against the digests recorded at build time and must be signed by the chosen team; a mismatch is rebuilt once, then refused.
- The runner keeps running in the background, reached over USB through usbmuxd with a per-session token, and stops after `OFFSIDER_IOS_RUNNER_IDLE` seconds without a request (default 300; over 300, up to 3600, only on a test device); a session older than 12 hours is restarted.
- usbmuxd can stop listing a wired device that `devicectl` still sees. A command that needs the runner then exits 9 with `usbmux_unavailable` at once (about 10 s after the drop while the runner starts), and `doctor` fails `ios-device.usbmuxd`: ask the user to unplug and replug the cable, then retry.
- Xcode starts the runner only on an unlocked device. When `xcodebuild` says it is waiting for the unlock, the command exits 7 with `device_locked` at once: ask the user to unlock the device, then retry. When it says the certificate is not trusted, the command exits 7 with `certificate_not_trusted` at once. An `xcodebuild` that exits early fails at once with `runner_unavailable` and the end of its log; a runner that never answers fails after 150 s. Either way the hint names `runner.log`.
- iOS can ask for the device passcode on behalf of XCTest (`Enter iPad Passcode for "XCTest"`) when the runner starts, for example the first time after the device was locked for a while. Until someone enters it on the device, XCTest cannot enable UI automation and gives up after about a minute; the command then exits 7 with `ui_automation_off` naming the prompt. Ask the user to look at the device and enter the passcode there (Offsider never types one), then retry.
- A device is driven inside one app, and `--app` is required: every command that reads or drives the screen takes `--app <bundle-id>` (`screenshot`, video, `describe-ui`, every input command, `wait`, `assert`, `turnstile`, the `rn` screen commands, and `batch` and its steps). Without it Offsider uses `offsider.login.json`'s `bundleId`, else the one app the allowance pins; with none of them it exits 64. The pin holds for one command only.
- The app must be one the allowance pins (or any app that is not a browser or system app when it pins none), and never Safari, Chrome, Firefox, SpringBoard, Settings, Mail, Gmail, Outlook, Messages, Passwords, a password manager or authenticator, Find My, Photos, Wallet, the App Store or another system app: else exit 1 `app_not_allowed`: ask the user to run `offsider devices add` and pin that app.
- Before each screenshot, each input batch and every few video frames, and again for a capture after any input, the runner checks that the app is in front. When another app, a system alert or sheet, Control Center or an iPad Stage Manager layout reports SpringBoard, the command exits 1 `app_not_allowed` without reading or touching the screen: ask the user to bring the app back, then retry. With Xcode 27.1, which lacks XCTest's lookup, the check is the app's own foreground state, which may miss an alert or Control Center over the app. So a screenshot on a device starts the runner too.
- An iPad app in a Stage Manager window reports frames relative to its window, so element taps (`tap --id`, `tap --label`) exit 1 with `not_supported`: ask the user to make the app full screen. Coordinate taps, screenshots and the tree still work.

```bash
offsider describe-ui --summary --app <BUNDLE_ID> --device <UDID>
offsider tap --id <identifier> --app <BUNDLE_ID> --verify --device <UDID>
offsider type --into-id <identifier> "text" --app <BUNDLE_ID> --device <UDID>
offsider session status --device <UDID> --json
offsider session stop --device <UDID>
```

## Screenshots and settings

- `screenshot` takes the broker's latest stream frame, about 230 ms; without the broker it uses `devicectl device capture screenshot`, about 2.3 s. The first one after the broker starts waits for the stream to settle, about 1.5 s more. `--verify` may take several screenshots, so prefer `wait` or `assert` when the tree shows the effect.
- Screen comparisons (`--verify`, `wait` screen checks, `screenshot --compare`) average 8 by 8 pixel blocks and ignore drifts of a few colour units, the stream's compression noise; a caret, a toggle or new text still counts as a change. `screenshot --compare` counts changed pixels, and `--diff-output` marks them, by those blocks too.
- `app info`, `launch`, `stop`, `open`, `install` and `uninstall` go through `devicectl` alone, with no runner, for an app the allowance permits (`guide apps`). `app install <path/to/App.app>` takes a device build of an app pinned by name; over an App Store or TestFlight copy it needs the user (`person_required`).
- `appearance` and `content-size` go through `devicectl`; set them back when done. `orientation` waits for the screen to turn, which needs the device awake and unlocked and an app that supports the orientation.

## Refused on a device

`permission`, `status-bar`, `biometric`, `shake`, `posture`, `stream-video --format bgra`, `logs`, `rn prepare`, `wake --unlock`, `stay-awake`, `unlock-code`, `credential` (when it would read the device, so pass `--app`) and a `touch --down` without `--up` exit 1 with `not_supported`, most naming an alternative; `boot`, `button apple-pay` and `button app-switch` exit 64. Use an iOS simulator for permissions, the status bar, biometrics, logs and sign-in. Install a build with `offsider app install`, never `xcrun devicectl`. `record-video` and the other `stream-video` formats build each frame from a screenshot, so their frame rate is low. `credential --app <bundle-id>` saves or describes a test user without reading the device.

## Errors

A refusal only the user's hands can clear carries `error.ask` (an `Ask:` line without `--json`), naming the step and the device: pass it on word for word.

| Reason | Exit | What to do |
| --- | --- | --- |
| `device_not_allowed` | 7 | Ask the user to run `offsider devices add` and choose the device the message names; never allow it yourself |
| `device_not_wired` | 7 | Ask the user to connect the cable |
| `app_not_allowed` | 1 | Ask the user to bring the pinned app to the front, or to allow that app |
| `device_untrusted` | 7 | Ask the user to unlock the device and tap Trust |
| `developer_mode_off` | 7 | Ask the user to turn on Developer Mode and restart |
| `device_preparing` | 7 | Wait for Xcode, then retry |
| `device_locked` | 7 | Run `offsider wake --device <UDID>`; if a passcode stays up, ask the user to unlock the device |
| `system_prompt_in_front` | 7 | A system prompt such as Allow Paste is over the app. Nothing was read or sent. Ask the user to answer it on the device; on a test device run the command the message names: `alert show --app <id>` for the app's permission prompt, else `describe-ui` and `tap --label` with no `--app`. There a tap by coordinates, a swipe or keys are not checked and reach the prompt |
| `ui_automation_off` | 7 | Ask the user to enter the passcode if the device shows `Enter Passcode for "XCTest"`, else to turn on Settings > Developer > UI Automation |
| `certificate_not_trusted` | 7 | Pass on `error.ask`: the user trusts the certificate in Settings > General > VPN & Device Management |
| `xcode_too_old` | 9 | The command needs Xcode 27; use a runner command or ask the user |
| `team_missing` | 9 | Ask the user to run `offsider devices add` and choose a team, or to set `OFFSIDER_IOS_TEAM_ID` |
| `usbmux_unavailable` | 9 | Ask the user to unplug and replug the cable |
| `profile_expired` | 1 | The runner's profile expired and Xcode could not renew it here: the user signs in to Xcode (Settings > Accounts) and runs the hint's `runner build` in their own terminal; after `0xe8008011`, run it yourself first |
| `runner_build_failed` | 1 | Read the build log the hint names; a hint of `runner build --register-device` or `devices add ... --runner-prefix` is for the user to run |
| `runner_unavailable` | 1 | When the message says the input may have landed or the field may hold part of the text, check the screen before resending. Otherwise that request sent nothing, though a `slider`, `wake` or `sleep` may already have worked and is safe to repeat; a `screenshot` shows any system prompt to answer (on a test device, run the read the message names); else retry once, then run `doctor` |
| `hid_broker_failed` | 1 | Nothing was sent; retry once, then `session stop` and retry |
| `input_outcome_unknown` | 1 | Check the screen before resending |

## End-to-end tests

`make e2e-ios-device` runs the device suites on one device, which must be on its cable, unlocked, with UI Automation on, and allowed by the user with the playground app pinned or as a test device. The device and team come from its allowance (`OFFSIDER_IOS_DEVICE=<UDID>` overrides the device, and `OFFSIDER_IOS_TEAM_ID` serves only when the allowance names no team); `test-runner.sh` checks it and says what to choose. Run it only when the user asks, on the device they name, and run `offsider session stop --device <UDID>` afterwards.

## Signing in

`login` works here: on a test device any saved user signs in with no Touch ID, unless it was saved with `--confirm-always`; on any other added device the user must be saved with `--devices any`, and each sign-in asks for Touch ID. It types only as keys through the session broker, so it never reaches `runner.log`: with no broker (Xcode 26, no desktop login) it exits 1 `not_supported`, and so does a password with a character the US keyboard lacks. Saving a user is the user's to do: give them `offsider credential add --app <bundle-id>` (`guide login`).
