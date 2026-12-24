# Auto mode and unattended runs

Never run raw `adb`, `simctl` or `devicectl` anywhere in a line. `offsider init` makes Claude Code ask before raw `adb` and `devicectl`, by name or by path (naming a path, as in `ls <sdk>/platform-tools/adb`, asks nothing), Claude Code checks ask rules against every part of a line (after `;`, `&&` or `|`, inside `( )` or a loop, past a `NAME=value`), and an ask rule prompts even in Auto mode: one raw read at the end of a long line stalls an unattended run until a person answers. Raw `simctl` skips Offsider's checks the same way. Use the Offsider command from the last table instead; when no row fits, note the read you needed in your report for the user rather than reaching for the raw tool. When `doctor` says Claude Code still has Offsider's older ask rules, which prompt on any line naming an `adb` or `devicectl` path, give the user `offsider init --rules-only --retire-old-asks` to run in their own terminal; never run it yourself.

Auto mode also runs a plain `offsider` call without asking but may block a line that only looks like one, and after 3 blocks in a row or 20 in all it goes back to asking. The hook `offsider init` adds for Claude Code lets a line of plain `offsider` calls through, but never a wrapper, a substitution or a variable it cannot fill in, and nothing where the hook is missing (`doctor`'s `install.hook`). So say each step as one plain call.

This line stalled a run on a prompt, from the raw `adb` at its end:

```text
O=.build/debug/offsider; $O lease set --device Offsider_E2E --label review | head -1; timeout 400 $O boot Offsider_E2E | tail -2; adb devices | grep emulator
```

Send it as three Bash calls instead, one at a time:

```bash
offsider lease set --device Offsider_E2E --label review
```

```bash
offsider boot Offsider_E2E --deadline 400
```

```bash
offsider devices --booted --json
```

End a check the same way, with one call rather than `session stop`, `shutdown`, `lease release` and a device listing in a row:

```bash
offsider session stop --device Offsider_E2E --shutdown --release-lease --json
```

It stops the device's sessions, shuts it down only if this session booted it with `offsider boot` (one found running, or booted by another session, stays running, with a line saying so; a phone is never shut down), releases only this session's own lease, waits until the device has gone, and lists what is still booted, as `devices --booted --json` would.

- One `offsider` call per Bash call, with `offsider` as the first word: no `cd` first, no `export` or `NAME=value` before it, no shell variables for the binary or its arguments, no `;`, `&&`, `||` or loops, no pipe into `jq`, `head`, `grep` or `python3`, and no `timeout`, `perl` or script around it.
- Run device commands one at a time, never as parallel tool calls: a call sent beside a blocked one can share its denial, and input commands lock the device anyway.
- Never pass a flag that weakens a guard (`--no-mask-secure`, `--no-redact`, `--raw-source`, `--unmasked`) or set `OFFSIDER_OUTPUT` or `OFFSIDER_RUN=off`: each needs a person at a terminal, and Auto blocks it too.
- When a call is blocked anyway, never say it again another way (other quoting, a script, a variable, a wrapper): note the command and the block in your report for the user, then go on with what does not need it, or stop.

## Instead of a variable or a wrapper

| Instead of | Use |
| --- | --- |
| `OFFSIDER_DEVICE` | `--device <DEVICE_ID>` on each device command |
| `OFFSIDER_LEASE` | `--lease <label>`, which every command takes and which beats the variable; `lease set --lease <label>` sets it |
| `OFFSIDER_WAIT_LOCK` | `--wait-lock <seconds>` on input commands, setters and `batch` |
| `timeout` or a `perl` alarm | `--deadline <seconds>`, which every command takes: exit 124 (`deadline_exceeded`) after the same clean-up as Ctrl+C |
| `OFFSIDER_TIMINGS=1` | `--timings`, which every command takes |
| `OFFSIDER_SIMULATOR_SESSION_IDLE`, `OFFSIDER_ANDROID_SESSION_IDLE` or `OFFSIDER_IOS_SESSION_IDLE` | `--session-idle <seconds>` (1 to 3600), which every command takes and which beats them; a phone in personal use takes at most its default (60 Android, 300 iOS), from either |
| `DEVELOPER_DIR` | `offsider xcode use <Xcode.app>` once (Apple-signed, 26 or later); every later command uses it; `offsider xcode` shows which Xcode is in use and why |
| a variable that holds the booted ID | `offsider boot <name>` prints the ID: pass it as `--device` |
| a pipe that picks fields | `--json`, read in the tool result |
| a pipe that cuts `describe-ui` | `describe-ui --summary`, `--diff` or `--point x,y`; `wait`, `assert` or `tap --id` to find one element |

`OFFSIDER_RUN=<dir>` has no flag yet: start a run with `offsider run start <dir>` instead (`guide evidence`).

## Instead of raw adb, simctl or devicectl

| To | Run |
| --- | --- |
| list booted devices and AVD names | `offsider devices --booted --json` (`avd` names each emulator) |
| list phones and their models | `offsider devices --json` (`name` is an Android phone's model, `deviceType` an iPhone's) |
| boot or stop a simulator or emulator | `offsider boot <name>`; at the end of a check `offsider session stop --device <ID> --shutdown --release-lease` |
| install, launch or link to an app | `offsider app install <path>`, `offsider app launch --app <id>`, `offsider app open <link> --app <id>` |
| clear an app's data for a first launch (Android) | `offsider app clear --app <id>` |
| launch a debug build with arguments or extras | `offsider app launch --app <id> --arg <value>` (iOS) or `--extra <key>=<value>` (Android) |
| stop or relaunch an app | `offsider app stop --app <id>`, `offsider app launch --app <id> --restart` |
| read an installed app's version and install time | `offsider app info --app <id> --json` (install and update times on Android) |
| read a running app's memory | `offsider app info --memory --app <id> --json` |
| tap, type, swipe or press | `offsider tap`, `offsider type`, `offsider swipe`, `offsider key`, `offsider button` |
| capture the screen or read logs | `offsider screenshot`, `offsider logs --app <id>` |
| crop a screenshot to a named file | `offsider screenshot --output <path> --region x,y,w,h` (points, as `describe-ui` prints them) |
| read animation scales, text size, auto-rotate or `user_rotation` | `offsider device-settings --device <ID> --json` |
| set permissions, appearance or the status bar | `offsider permission`, `offsider appearance`, `offsider status-bar` |
| check the setup | `offsider doctor --device <DEVICE_ID> --json` |
