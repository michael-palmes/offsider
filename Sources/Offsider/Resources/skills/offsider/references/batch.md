# Batch

**Prefer `offsider batch`** for multi-step flows. Batch runs input steps (`drag` and `rn devmenu <item>` among them), `sleep`, and the read steps `wait`, `assert`, `screenshot` and `describe-ui`, written like the standalone commands without `--device`, in a single process:

- One tool call and one agent turn instead of many, which cuts latency and cost.
- One HID session serves every step. On Android one UiAutomation helper serves every step, so several reads pay its start once; with a `screenshot` step, a phone pays it before the first step, not between a tap and its screenshot.
- Steps run in order, each before the next is resolved, so earlier taps can trigger navigation and later selector taps find newly appeared elements (with `--wait-timeout`).
- `batch` takes the device lock once for all its steps.

**Fall back to separate commands** when:

- A step's parameters depend on inspecting an earlier result (for example parsing `describe-ui` JSON to choose coordinates).
- You use `slider`: batch steps do not support slider verification.
- You need `--verify`: batch steps reject `--verify`, `--verify-timeout`, `--retries` and `--json`. Run that input on its own with `--verify`, or follow it with a `wait` or `assert` step.

```bash
offsider batch --device <DEVICE_ID> --json \
  --step 'tap --id open-filters' --step 'wait --id apply-filters' \
  --step 'tap --id apply-filters' --step 'assert --id filter-state --has-value Applied' \
  --step 'screenshot --output after.png --scale points' --step 'describe-ui --summary'
```

## Output

`batch --json` prints one JSON line per step to stdout (`step`, `kind`, `line`, `ok`, `ms`; `exitCode` and the `error` object on failure; `met`, `reason`, `match`, `matched` and `nearest` for `wait` and `assert`; the screenshot fields; `tree` or `output` for `describe-ui`; `changed` for a selector `tap`, whether the screen changed within 500 ms, left out for coordinate, `--hold` and `--no-settle` taps), then a summary line with `steps`, `failed` and `dispatched` (`yes`, `no` or `unknown`: whether any step sent input). After a failure, resend the whole batch only when `dispatched` is `no`; otherwise check the screen and resend from the failed step. Parse it instead of the text output. A `type` step's record shows `type <N characters>`, never the text, and `--mask-text`, `--mask-label`, `--mask-label-contains` and `--grep` values show as `<N characters>` too; `--has-value` and `--value` text shows as `<redacted>`, except a `slider`'s percentage. The batch exits with the code of its first step that failed to run, else 5 when a `wait`, `assert` or `screenshot --compare` condition was not met or a selector tap missed (`not_verified`), else 0. Keep output quiet by default; add `--verbose` only when troubleshooting. Screenshot steps mask password fields by default (`--no-mask-secure` turns that off for the batch, and a step's own flag wins); a step can add its own masks, such as `screenshot --mask-emails`, and an evidence run's masks always apply too (`guide evidence`). Screenshot steps take `screenshot --mask-skip-beneath`, and their records add `skippedBeneath`.

When only pass or fail matters, `--compact` prints one line for a batch that passes (`ok 6 steps, changed, saved after.png`; `nothing changed after step 3` names a tap that changed nothing) and only the step that stopped one that fails: reason, message, hint, `Dispatched:`, the last capture you gave no `--output` (`Saved:`, `path`) and a `wait` or `assert` step's `--screenshot-on-fail` capture. `(kept 1 day)`, or `"kept":"1 day"`, means the file is in Offsider's private folder and goes after a day: pass `--output` to keep it. With `--json` it is one object, `{"ok":true,"steps":6,"changed":true,"path":...}` or `{"ok":false,"steps":6,"step":3,"exitCode":2,"dispatched":"yes","error":{...}}`, and exit codes are unchanged. It refuses `--continue-on-error` and any `describe-ui` step with exit 64 before anything is sent.

## Animations and transitions

- `--wait-timeout <seconds>` (on the batch, or on one tap step to override it) makes selector taps poll the tree until the element is on screen, not merely mounted, or the timeout expires. `--poll-interval <seconds>` sets the polling frequency (default 0.25 s).
- Selector tap steps that follow an input step check whether the target moved since the tree read before that input, and if so wait out the rest of 500 ms and tap it where it is now. A target that neither the batch's last read nor the cached tree from before it showed on screen, such as a keypad that just opened, is tapped only once it has held still 500 ms; the keys after it go at once. `--no-settle` on the batch or the step turns both off. An animation longer than 500 ms still needs `wait --settled` first.
- After each selector tap step the batch reads for up to 500 ms until the screen changes, and never sends a tap again. When a tap changed nothing but a later tap on a like control on the same screen did, as on a keypad, the batch stops there with exit 5 (`not_verified`) naming the step that missed: check the screen with `describe-ui`, then send what is missing. Give a tap that changes nothing on purpose `--no-settle`.
- Batch reuses an accessibility snapshot only until a step sends input or sleeps, so a selector step after a tap reads the new screen (the tap's own change read, when it saw one). `--ax-cache perStep` reads fresh for every selector step.
- A `screenshot`, `describe-ui`, `assert` or selector `wait` step that starts within 100 ms of input, from an earlier step or the command just before the batch (unless `OFFSIDER_TREE_CACHE=off`), waits out the rest of those 100 ms, once per input, so it sees what the input drew (`--no-settle` on the batch reads at once); its `ms` includes that wait. `wait --settled`, `--region` and `--seconds` start at once. An effect slower than that, such as a network reply or a long animation, still needs a `wait` step first.
- Before coordinate taps, use a `wait` step (`wait --settled`, or `wait --region <x,y,w,h> --stable` for motion the tree cannot see); use `sleep <seconds>` only as a last resort.
- Selector taps in batch share direct `tap` semantics, including switch and toggle handling and `--tap-style automatic`. Batch-level `--tap-style physical|simulator` sets the default for tap steps; a step's own `tap --tap-style` overrides it.
- If `tap --label` reports multiple matches and none of them has an `id`, narrow with `--element-type` or fall back to `tap -x <X> -y <Y>` for that step.

## Rules

- Use exactly one step source per run: `--step`, `--file` or `--stdin`. `--file` follows the same rules as `type --file`, with `batch --allow-path` for a refused location.
- A `type` or text-spelling `key-sequence` step aimed at a password field exits 64 `secure_field_argument` with nothing sent: sign in with `login` instead. A `key-sequence` step's record shows `<N keys>`, never its keycodes.
- Steps run in order and stop at the first failure; add `--continue-on-error` for best-effort runs.
- Do not pass `--device` inside step lines; keep it on the batch.
- After an exploratory run, keep the working sequence as a `batch --file` and re-run it once to prove it replays.
