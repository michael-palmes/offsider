# Auto mode and unattended runs

Claude Code's Auto mode runs a plain `offsider` call without asking, but may block a line that only looks like one, and after 3 blocks in a row or 20 in all it goes back to asking, which stalls an unattended run. So say each step as one plain call.

Never chain commands. This line stalled a run on a prompt:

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
| `DEVELOPER_DIR` | `offsider xcode use <Xcode.app>` once (Apple-signed, 26 or later); every later command uses it; `offsider xcode` shows which Xcode is in use and why |
| a variable that holds the booted ID | `offsider boot <name>` prints the ID: pass it as `--device` |
| a pipe that picks fields | `--json`, read in the tool result |
| a pipe that cuts `describe-ui` | `describe-ui --summary`, `--diff` or `--point x,y`; `wait`, `assert` or `tap --id` to find one element |

`OFFSIDER_RUN=<dir>` has no flag yet: start a run with `offsider run start <dir>` instead (`guide evidence`).

## Instead of raw adb, simctl or devicectl

| To | Run |
| --- | --- |
| list booted devices and AVD names | `offsider devices --booted --json` (`avd` names each emulator) |
| boot or stop a simulator or emulator | `offsider boot <name>`; at the end of a check `offsider session stop --device <ID> --shutdown --release-lease` |
| install, launch, stop or link to an app | `offsider app install <path>`, `offsider app launch --app <id>`, `offsider app stop --app <id>`, `offsider app open <link> --app <id>` |
| tap, type, swipe or press | `offsider tap`, `offsider type`, `offsider swipe`, `offsider key`, `offsider button` |
| capture the screen or read logs | `offsider screenshot`, `offsider logs --app <id>` |
| set permissions, appearance or the status bar | `offsider permission`, `offsider appearance`, `offsider status-bar` |
| check the setup | `offsider doctor --device <DEVICE_ID> --json` |
