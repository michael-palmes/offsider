import ArgumentParser

enum GuideTopic: String, CaseIterable, ExpressibleByArgument {
    case selectors
    case verify
    case errors
    case android
    case iosDevice = "ios-device"
    case reactNative = "react-native"
    case turnstile
    case login
    case `guard`
    case foldables
    case batch
    case screenshots
    case evidence
    case describeUI = "describe-ui"
    case deviceState = "device-state"
    case apps
    case migrate
    case autoMode = "auto-mode"
    case longRuns = "long-runs"
    case explore

    var readItWhen: String {
        switch self {
        case .selectors: "A selector misses, matches twice, or the target is off screen, covered, disabled or moving; you need coordinates, gestures, sliders, text replacement or button names"
        case .verify: "You need proof an input worked, `--verify` exited 5, or you are waiting on a condition"
        case .errors: "A command exited non-zero, the device is busy, or doctor reports a problem"
        case .android: "The device is an Android emulator or a USB phone"
        case .iosDevice: "The device is a physical iPhone or iPad"
        case .reactNative: "The app is React Native or Expo, debug or release"
        case .turnstile: "A Cloudflare Turnstile widget is on screen, or `login` exited with `turnstile_required`"
        case .login: "You sign in, choose or switch test users, or save or describe one"
        case .`guard`: "You drive a production or store build, hit `guarded_control` or edit `offsider.guard.json`"
        case .foldables: "The device folds or has more than one display"
        case .batch: "A flow has three or more steps"
        case .screenshots: "You need pixels: charts, maps, web views, a frame mid-swipe, masked secure fields, video or a home screen widget"
        case .evidence: "You need numbered screenshots and logs for a report, masked or redacted, a pixel diff, or log entries as JSON"
        case .describeUI: "You need more than `--summary`: JSON, filters, the byte budget or `--diff`"
        case .deviceState: "You change appearance, text size, orientation, permissions, the status bar or biometrics, or keep an Android screen awake and unlocked"
        case .apps: "You read, launch, stop, link to, install or message an app"
        case .migrate: "You know idb, Maestro or agent-device and want the Offsider equivalent"
        case .autoMode: "You run under Auto mode or unattended, or a call was blocked"
        case .longRuns: "You test for hours with nobody at the Mac"
        case .explore: "You hunt bugs unattended"
        }
    }
}
