# Reading the screen

`describe-ui` prints one object. Every key is present, with `null` when a value is unknown, and `--point x,y` returns the same envelope with the element at that point as the only root. `screen` and frames are in points on iOS and dp on Android. `--display <id>` checks that the active display is the one you expect, and `--app <bundle-id>` names the app to read on a physical iPhone, iPad or Android phone.

A person and an agent read the same output; a person also sees a spinner while it reads, and its notes as styled lines on stderr.

```json
{
  "version": 2,
  "platform": "ios",
  "device": "<ID>",
  "screen": {
    "width": 402, "height": 874, "scale": 3,
    "orientation": "portrait", "rotation": 0,
    "display": { "id": "main", "platformId": "1" },
    "posture": null
  },
  "context": { "window": null, "keyboard": false, "logbox": null },
  "roots": [
    {
      "role": "button",
      "id": "BackButton",
      "label": "Back",
      "value": null,
      "frame": { "x": 16, "y": 62, "width": 44, "height": 44 },
      "enabled": true,
      "state": { "checked": null, "selected": null, "focused": null },
      "native": { "type": "Button", "role": "AXButton", "subrole": null, "roleDescription": "back button", "title": null, "help": null, "hint": null, "customActions": [], "contentRequired": false, "pid": 4242, "axFrame": "{{16, 62}, {44, 44}}" },
      "children": []
    }
  ]
}
```

| `screen` field | Meaning |
| --- | --- |
| `width`, `height`, `scale` | The active display in its current orientation, in points (dp on Android), and pixels per point |
| `orientation` | The shape: `portrait` or `landscape` |
| `rotation` | The device's anticlockwise turn from portrait in degrees (`0`, `90`, `180` or `270`), the number `orientation --json` prints, or `null` when the device does not say. `orientation landscape-left` gives `90` |
| `display` | The active display: `id` is `main`, `cover`, `inner` or `external`, and `platformId` is the simulator's or emulator's own ID for it |
| `posture` | `closed`, `half-opened`, `open` or `unknown` on a foldable, else `null` |

`context` is always present:

- Every `frame` is in the points input and captures use. With Display Zoom on an iOS simulator, where the app lays out in a smaller space than the screen, Offsider converts them to screen points; `--raw-source` prints the simulator's own numbers.
- `window` is null with the uiautomator fallback, and on iOS unless a prompt another process draws over the app is up, such as AutoFill's Save Password? after a sign-in. The app's tree holds only that prompt's empty host, so while the host is there `describe-ui` reads the middle of the screen once and names it `{"title": "Save Password?", "kind": "system", "package": "SafariViewService", "empty": false}`, without listing its buttons. On Android it names the active window: `title`, `kind` (`app`; `modal` for a dialog or a React Native `Modal`, known by another application window beneath it or by having no title, since Android leaves the activity beneath a dialog out of the list; or `system`), `package` and `empty` (true for an untitled modal spanning the screen with nothing labelled, named or actionable in it, as React Native can leave its LogBox dialog).
- `keyboard` is true while an on-screen keyboard is in the tree and its frame meets the screen; one left below the screen after a fold, or with a hardware keyboard connected, draws nothing and reads false.
- `logbox` is null, or `{logs, inspector}` while React Native LogBox shows in a debug build.
- `presented`: on an iOS simulator `describe-ui` also reads the element at the screen's centre once, alongside the tree read. `presented` is null, or `{label, role, process}` when that element belongs to another process or is missing from the tree, such as a system picker or a view an SDK presents over the app; web content the app draws in its own view smaller than the screen, such as a widget in a sign-in form, is not presented (the label masked and cut to 40 characters, never a value or a secure field's text; the process is its executable's file name). While `window` names a system prompt, `presented` stays null, since the prompt is the element the centre read reaches.
- `staleFrame` is null, or `{id, label, frame}` when a screen-sized view the tree lists off screen holds that element, so its frame is likely out of date.
- `hidden` is null, or on Android the number of branches the helper left out as not visible to the user. `hiddenBranches` is null, or on Android up to five of them, on-screen and larger first, each `{id, label, className, frame}` with the frame in points; a label is never taken from an editable or password field, and is masked and cut to 40 characters.
- `filled` is null, or how many elements `describe-ui` added that the app draws but hides from accessibility, as a hand-rolled tab panel or side panel can until a screen reader is on (`accessibilityElementsHidden`, `importantForAccessibility="no-hide-descendants"`). Android reads the screen once more with every view, about 30 ms on a warm emulator, and adds only what a touch at its centre would reach, so a page drawn over a listed one stays over it. An iOS simulator reads 12 points alongside the tree read, 24 for a selector that missed, and scans further for about 1.5 s only when one answers with something the tree does not list; its hit-test passes over a hidden view when a listed one lies beneath, so it finds hidden content only where nothing listed answers, and nothing at all when the app hides every element. A physical iPhone or iPad and Android's uiautomator fallback are not filled, and neither is `--diff`, which compares what the plain read lists.

The text formats print the same facts after the device line, only when they apply: `# window: Lab Toggles (modal)` (`(modal, empty)` for an empty dialog, `(system)` for a system prompt), `# keyboard shown`, `# logbox: 2 logs`, `# presented: "Cancel" from PickerService`, `# stale frame: id=sheet-host is listed off screen at (0, 10000) 402x874, but the screen's centre is inside it; check a screenshot`, `# filled: 12 elements the app hides from accessibility`, `# hidden: 3 branches not visible to the user: id=drawer at (0, 0) 280x874; "Filters" at (16, 600) 360x48; ScrollView at (0, 900) 411.4x300`. Keys may be added within a version.

A selector with no match on screen reads the same way before it gives up, so `tap`, `type --into-*`, `slider`, `wait` and `assert` reach filled elements; one that matches pays nothing. A `wait --gone` on an iOS simulator keeps to the plain read, whose polls are quick enough to tell a flicker from gone. Filled elements go through the same masks as any other, a screenshot paints them, and they stay out of the tree cache, which keeps only a password field's place.

Labels and values that look like a one-time code after a keyword, a card number, a wallet address or a recovery phrase read `[redacted]`, `[redacted card]`, `[redacted address]` or `[redacted phrase]`, a JWT `[redacted jwt]`, and a secret URL parameter's value (`?auth=`, `?token=`, `?key=` and the like) `[redacted]`; ids never change. A plain field where the tree cache last saw a password field, as a show-password toggle leaves it, reads as bullets, and an element `offsider.mask.json` names reads `[redacted]` for its label and value, whole (only an exact `labels` entry alone keeps the label); what is nested in it is hidden too, and a parent's label that copies its text reads `[redacted]` whole. When any were hidden, `redacted` and `revealed` follow `context` in JSON and text output ends `# redacted: 2 values, 1 revealed password field`, with keyboard text counted as below. `--diff`, `--verify` change lists, `wait` and `assert` output and the elements an error names are redacted the same way, Selectors never compare hidden text. A label or value a mask hides (`offsider.mask.json`, an evidence run's masks) matches no `--label`, `--label-contains` or `--value` selector, in `wait`, `assert`, `tap`, `type --into-*`, `slider`, `batch` and every other command that selects by text, and a miss says so in one line naming `--id`, which still selects the element. A label a `labels` entry keeps whole stays selectable. `--has-value` on any password field, revealed by a show-password toggle or not, is refused (exit 64, `secure_field_argument`) whatever the text, while an exact `--has-value` on another masked value still confirms it without showing it, and its miss says `does not match '<text>': its value is masked, so it is not shown`. A near-match suggestion after a miss never names a hidden value or label. Screenshot masks (`--mask-label` and the like) still match the real text, so they paint what they name. It works by pattern, so a secret in another shape still shows.

On Android, everything in a keyboard that is not a key reads `[redacted]` for its label, value and text: word suggestions, a clipboard chip and clipboard history, which can hold anything you copied, on an emulator from the Mac too. So does Android's copy preview when it is the window in front. A key keeps its label. Gboard draws word suggestions the way it draws keys, so in its window only its key ids (`key_pos_*`) and Android's own back and switcher buttons are keys; its toolbar buttons read `[redacted]` too. In other keyboards an element that holds a view's text, or sits in anything that scrolls, is not a key. This happens as the tree is read, so selectors never match hidden keyboard text (tap a suggestion by `--id` or a point), messages never name it, and the tree cache never holds it; JSON adds `keyboardElements` and `copyPreviews`, and text output ends `# redacted: 1 keyboard element`. `describe-ui --raw-source`, which needs a person, shows it as the device sent it.

On iOS, everything in the bar above the keys (`SystemInputAssistantView`) reads `[redacted]`: typing suggestions, which can show a contact's name, an email address or a phone number, AutoFill offers and the bar's own buttons. Keys keep their labels, and frames, roles and ids stay, so a suggestion can still be tapped by point. A device's keyboard element also hides whatever it holds above its first row of keys, and all its text when it lists no keys, as another app's keyboard does. As on Android it happens as the tree is read, so selectors, messages and the tree cache never hold it, the counts are the same, and `describe-ui --raw-source` shows it as sent. On a simulator a point read (`describe-ui --point`) answers with one element and no parents, so its text is hidden when it lies in the bar the whole read before it listed.

`version` 2 added `rotation`, `display` and `posture` and made `orientation` the shape; version 1 (0.3.0) had none of the three, and its `orientation` was `portrait`, `portraitUpsideDown`, `landscape` or `landscapeFlipped`.

`role` is one of `application`, `window`, `group`, `other`, `button`, `link`, `menuItem`, `tab`, `tabBar`, `segmentedControl`, `text`, `header`, `image`, `progress`, `textField`, `secureTextField`, `searchField`, `textArea`, `switch`, `checkbox`, `radioButton`, `slider`, `picker`, `cell`, `list`, `scrollView` or `keyboard`.

<details>
<summary>Where each field comes from on iOS and Android</summary>

| Field | iOS source | Android source (UiAutomation helper) |
| --- | --- | --- |
| `roots` | The frontmost app's `application` element | The active window as `application`, labelled with its title (such as `Settings`), then each window the same app draws over it without taking focus, such as a dropdown or a text selection toolbar, as `window`, then the keyboard as `keyboard`, labelled with its title, while it is shown. The status and navigation bars and other apps' windows are left out |
| `id` | `AXUniqueId` (`accessibilityIdentifier`, or `testID` in React Native), else `AXIdentifier` | `resource-id` (`testID` in React Native), else a Jetpack Compose `testTag` |
| `label` | `AXLabel` | `content-desc`, else the text of a non-editable node; a clickable node with neither takes its children's text |
| `value` | `AXValue`, as a string; on a physical iPhone or iPad, `null` for a text field whose value is its placeholder, as XCTest reports an empty field, so a field holding exactly its placeholder text reads as empty too | A text field's text; `1` or `0` for switches, checkboxes and radio buttons, and `2` for a partly checked checkbox; a slider's or progress bar's position in its range as a percentage with up to two decimals, such as `25%` or `39.95%` |
| `frame`, `enabled` | The same keys | `bounds` over density / 160, `enabled` |
| `state.checked` | `switch` and `checkbox` only: `AXValue` `1` or `0` | `checked` for checkable nodes; `null` when partly checked |
| `state.selected`, `state.focused` | `selected` is `true` with the Selected trait and `false` without it, or `null` when the traits could not be read; `focused` is `true` on the field with keyboard focus on an iOS simulator, a physical iPhone or iPad, and on the element with input focus on Android | `selected`, `focused` |
| `native` | `type`, `role`, `subrole`, `roleDescription`, `title`, `help`, `hint` (a field's placeholder, on a physical iPhone or iPad), `customActions`, `contentRequired`, `pid`, `axFrame` | `className`, `resourceId`, `package`, `pixelFrame`, `text`, `contentDescription`, `hint`, `stateDescription` (the spoken state, such as `25%`), `roleDescription`, `testTag` |

</details>

When Offsider falls back to `uiautomator` on Android (see [Screen reads and the helper](android.md#screen-reads-and-the-helper)), the tree has one unlabelled `application` root and no keyboard root, and sliders and progress bars have no `value`.

## Summary and text output

For a screen scan, `describe-ui --summary` prints one line per on-screen node that has a label, id or value, which is usually a small fraction of the full tree:

```text
# ios <ID> 402x874 @3x portrait 0°
application "Playground" (0,0 402x874)
  button "Save" id=save-button (170.7,313.3 61x34.3)
  group id=rows (0,400 402x474)
    button "Inbox, 3 unread" (0,400 402x56)
    [off-screen below] 34 items: id=rows-item-9 to id=rows-end
# folded 2 repeated labels
# off-screen: 34 elements folded into runs; check one with assert --label-contains <text> --allow-offscreen
```

A text field with no label or id shows its placeholder as `hint="Email"` on a physical iPhone or iPad, so it keeps a name once it reads empty.

On a foldable the header line ends with the display and posture, such as `inner open`. When the screen is turned on its panel, SpringBoard's alerts and home screen are given in the screen's points, as an app's are.

`--summary` is short for `--flat --on-screen --labelled --format text --max-bytes 16384`. `--flat` lists nodes without nesting under `nodes`, each with `index`, `parent` and `depth`; `--on-screen` keeps nodes that are on screen as selectors judge it (see [What counts as on screen](#what-counts-as-on-screen)), in every format; `--labelled` keeps nodes with a label, id or value; `--actionable` keeps controls; `--fields` picks keys; `--format json|ndjson|text` picks the format, where `ndjson` prints a screen line and then one node per line; `--compact` prints JSON on one line. Without these flags the output is unchanged.

Text output (`--summary` and `--format text`) saves bytes in four ways; JSON and ndjson keep every node and label:

- A child whose label its parent already shows, whole or as one of its comma-separated parts (React Native merges `Inbox` and `3 unread` into `Inbox, 3 unread`), loses the label, and its line goes when nothing else is left (no id, value, control role or checked or selected state). A text's value equal to its label is left out. One closing `# folded N repeated labels` line counts them.
- With `--on-screen`, nodes wholly past an edge that would otherwise show are summarised where they start, per side and counting rows rather than their texts: `[off-screen below] 34 items: id=rows-item-9 to id=rows-end`, also `above`, `left` and `right`. When the items hold elements that would be listed, the count says so: `[off-screen below] 1 item (+12 inside): id=sheet-host`. Scroll that way to bring them on screen. A run's items are not listed, so a grep for one misses it: a closing `# off-screen: 34 elements folded into runs` line, which the byte budget never cuts, counts them, and `assert --label-contains <text> --allow-offscreen` checks one.
- With `--on-screen`, a screen a full-screen page is drawn over (an earlier page kept mounted under a pushed one, by Android's drawing order; on an iOS simulator by tree order when the two are one size, else by a hit-test, as it lists views by position, reading two of a screen's controls and folding the rest with them; on a physical iPhone by tree order) is left out, and a closing line counts it, which the byte budget never cuts: `# beneath: "Products" (42 elements) under "Kettle"`. Elements a touch would not reach, such as the rows of a side menu kept mounted under the page while closed, are left out the same way and named in one closing line: `# covered: 3 elements under others: id=menu-inbox, id=menu-archive, id=menu-help`. Both stay in JSON and plain `--format text` without `--on-screen`.
- Nested lines stop indenting at 10 levels.

`--max-bytes <n>` cuts text output at whole lines (UTF-8 bytes, newline included) so it fits `n` bytes, always keeping the header and the first node, and ends with `# truncated: 87 more nodes past the 16384-byte budget; pass --max-bytes 0 for all, or narrow with --actionable`. `--summary` defaults to 16384 bytes, `--max-bytes 0` lifts the limit, plain `--format text` has none unless asked, and with JSON or ndjson `--max-bytes` is a usage error (exit 64), as is a value from 1 to 511. When the Android device stops listing nodes at its own limit, text output ends with `# the device stopped listing nodes at its limit; this tree is incomplete`.

## Find one element

To check one element, `describe-ui --find` with `--id`, `--label`, `--label-contains` or `--value` (repeatable, narrowed by `--element-type`, `--enabled` or `--disabled`) prints only the matches, in tree order, as the summary writes them, then `off screen` or what covers the element:

```text
button "Save" id=save (16,700 370x44) disabled
button "Save for later" id=save-later (16,1200 370x44) off screen
```

It lists every match, on screen or not, up to 20, then `# and 3 more; narrow with --element-type or --id`. `--json` prints one line, `{"ok":true,"selector":"--label-contains 'Save'","count":2,"elements":[...]}`, each element with `role`, `id`, `label`, `value`, `enabled`, `onScreen`, `coveredBy` and `frame`. Values are masked and redacted as in the summary, a selector never matches through a mask, and the read checks the front app as every other read does. No match exits 2 `selector_not_found` and names the nearest elements. `--find` does not mix with `--summary`, `--format`, `--compact`, `--diff`, `--point`, `--has-value` or `--allow-offscreen`.

## What counts as on screen

One rule decides what is on screen for `describe-ui --on-screen` (and `--summary`), `wait`, `assert`, `--verify-id` and selector `tap`, `--topmost` included: an element is on screen when its frame meets the screen by at least 1 point on both axes, its scroll view shows at least 8 points of it (less for a smaller element), no full-screen page is drawn over its screen, and a touch at its activation point (its centre, or the middle of the part that shows) reaches it or something inside it. Offsider judges the touch as `tap` judges its target before sending anything:

- On an iOS simulator, a hit-test at the point. It reads only the points where something else holds the point too (another control, a labelled element, a bar of controls such as a tab bar), all at once, so a screen where nothing overlaps costs nothing and one that does costs one round of reads, about half a second. A full-screen view of the app's own in the target's window, with an id or something labelled or pressable in it, such as a splash over the first screen after a cold launch, is a reason to read too, since only a hit-test tells which is on top: `wait --id` then holds until a touch would reach the element. `--verify-id` reads its element's point on every check, since a page drawn over it may hold nothing labelled there. An element covered at its point still counts when a hit-test at the part of it showing beside the cover finds it, the part `tap` then aims at.
- On Android, the drawing order and window layers the tree carries, and the status and navigation bars' windows, with no extra read. An element whose point is under a plain label drawn on it, inside its frame and holding nothing to press, such as a badge over the middle of a card, still counts when the order puts the element itself on top in a part of it 8 dp or more across beside the label, clear of the keyboard and the bars. Under a control, a list, a label that reaches past it, or with a control from elsewhere drawn over any of it, it stays covered: those may belong to a dialog or a page, whose background the tree leaves out. `tap` judges its own point either way, so it still refuses that card ([Covered targets and the keyboard](input.md#covered-targets-and-the-keyboard)). Drawn text under a view that draws nothing (a leaf with no text of its own, as React Native lists a transparent `Pressable`, even one named only for accessibility) counts as shown for `wait` and `assert`; `tap` still meets the view there.
- A target's own content never covers it: on an iOS simulator, which lists a card's text beside the card rather than inside it, labelled text inside the card's frame, as wide as it and, when the card has a label, named in that label; on both platforms, a control in a field's or a card's own frame, such as the button a field is wrapped in. A cover shows only inside the scroll views around it, across as well as down, and Android's hit path stops at a scroll view's edge, so a row scrolled past its list's edge never covers a sheet's header beside it.
- On a physical iPhone or iPad there is no hit-test yet, so only pages drawn over a screen count; tree order alone never hides an element.
- On iOS, a group named or typed `Toolbar` over the whole screen holding only bar items along its edges (in the top quarter and the bottom fifth), as SwiftUI's `Toolbar` group around a navigation bar and a tab bar, draws only those bars. It is never a page and covers only its bars' strips, so the screen between them stays on screen and costs no hit-test there. A hit-test that answers with that group between its bars says nothing, as one answering with the screen's root does. A sheet or full-screen modal with anything between its bars, or a page with only a title and a button not named a toolbar, is still a page. A foldable iPhone stands Back and the tab bar upright along one side and lists such a group for each, so on a screen that near to square a bar may also fill one side, up to a fifth of the width; a group with items on both sides is a page.

Only a sure answer hides an element: a hit-test or the drawing order finding another element there, a page drawn over its screen, or the keyboard over it (so `wait --id` for a button the keyboard hides waits until the keyboard goes). A guess from tree order still counts it as on screen (and makes `tap` warn). `--allow-offscreen` on `wait`, `assert` and `tap` asks only whether the app holds the element, wherever it is drawn.

An unlabelled group is drawn on with what it holds, so it counts by what shows rather than by its own point: it is out of reach when every labelled element and control it holds is, on Android under a scrolling list or page drawn over it that reaches past it, and on an iOS simulator when its point finds another scroll view's content. An element under something else the group holds, such as a card's title under its own total, is still the group showing there, so it does not put the group out of reach. An empty view over it proves nothing, so it stays on screen. A simulator's flat list says nothing of what a group holds, so a group there with no children keeps its own point's answer.

On Android a keyboard panel that takes over the screen, such as Gboard's handwriting tutorial, hides the app's whole window from Android's visible check. Every view of the app then reads not visible, drawn or not, so one the app keeps at zero opacity reads like any other. While that lasts, nothing in that window counts as a page, and a view the drawing order puts over an element is only a guess: `describe-ui` lists the screen, `wait` and `assert` count it, and `tap` warns (`evidence` `hiddenWindow`) where it used to refuse. What the keyboard's own panel covers is still under the keyboard. Close the panel for a sure answer; Back may go to the app instead and leave the screen.

`wait` and `assert` report a match a touch would not reach as `under button "Filter Chip" (16, 180) 160x44, so a tap would not reach it`, or `beneath "Kettle"` for a page drawn over its screen.

## Changes since the last command

`describe-ui --diff` compares this read with the previous command's tree for the device (see [What Offsider keeps on your Mac](privacy.md#what-offsider-keeps-on-your-mac)) and prints only what changed, in the `--summary` view unless `--format text` and filters are given:

```text
# ios <ID> 402x874 @3x portrait 0°
# changes since tap 840 ms ago: 1 added, 1 changed, 0 removed
changed text "State: Unread" id=filter-state value="Unread" (16,120 370x44) (was: text "State: All" id=filter-state value="All" (16,120 370x44))
added button "Apply" id=apply-filters (142,640 118x34)
```

A node is named by its `id` (UUIDs normalised), else by its role, label and position on a 4 pt grid. A screen with no change prints `# unchanged since <command> <n> ms ago (<hash>)`; with no earlier tree, or when 60 or more lines or over half of them changed, the full view follows a comment saying so. After a tap the base is the tree read before the tap, so tap then `--diff` shows what the tap did. `--diff` is text only, and refused with JSON formats, `--compact` and `--point`.
