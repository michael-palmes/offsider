import ArgumentParser
import Foundation
import OffsiderCore

/// The mask flags `screenshot` takes, shared by `swipe` and `drag --screenshot-at`.
struct ScreenshotMaskOptions: ParsableArguments {
    @Flag(name: .customLong("mask-secure"), inversion: .prefixedNo, help: "Paint password fields, keyboard text (Android: beside the keys; iOS: the bar above them) and Android's copy preview black before writing the image, and withhold it when one cannot be located (the default; OFFSIDER_MASK_SECURE=0 turns it off).")
    var maskSecure: Bool?

    @Option(name: .customLong("mask-id"), parsing: .upToNextOption, help: ArgumentHelp("Paint every element with this id black. Repeatable.", valueName: "id"))
    var maskIDs: [String] = []

    @Option(name: .customLong("mask-label"), parsing: .upToNextOption, help: ArgumentHelp("Paint every element with this label black, matched as --label matches. Repeatable.", valueName: "text"))
    var maskLabels: [String] = []

    @Option(name: .customLong("mask-label-contains"), parsing: .upToNextOption, help: ArgumentHelp("Paint every element whose label holds this text black, matched as --label-contains matches. Repeatable.", valueName: "text"))
    var maskLabelsContaining: [String] = []

    @Option(name: .customLong("mask-text"), parsing: .upToNextOption, help: ArgumentHelp("Paint the innermost elements whose label, value, title, text, content description or hint matches this case-insensitive regular expression black. Repeatable.", valueName: "regex"))
    var maskTexts: [String] = []

    @Flag(name: .customLong("mask-emails"), help: "Paint the innermost elements showing an email address black.")
    var maskEmails = false

    @Option(name: .customLong("mask-region"), parsing: .upToNextOption, help: ArgumentHelp("Paint this rectangle, in points, black before any --region crop; reads no tree. Repeatable.", valueName: "x,y,w,h"))
    var maskRegions: [String] = []

    @Flag(name: .customLong("mask-skip-beneath"), help: "Leave matches of the other masks and the run's email and id masks unpainted on a screen beneath a page. Password fields and --mask-region are always painted.")
    var maskSkipBeneath = false

    func validate() throws {
        do {
            _ = try plan(environment: [:], gated: false)
        } catch let error as MaskPatternError {
            throw ValidationError(error.description)
        } catch let error as ScreenRegionError {
            throw ValidationError(error.message)
        }
    }

    /// The flags given, by name, for a command that takes them only with another flag.
    var given: [String] {
        [
            maskSecure.map { $0 ? "--mask-secure" : "--no-mask-secure" },
            maskIDs.isEmpty ? nil : "--mask-id",
            maskLabels.isEmpty ? nil : "--mask-label",
            maskLabelsContaining.isEmpty ? nil : "--mask-label-contains",
            maskTexts.isEmpty ? nil : "--mask-text",
            maskEmails ? "--mask-emails" : nil,
            maskRegions.isEmpty ? nil : "--mask-region",
            maskSkipBeneath ? "--mask-skip-beneath" : nil,
        ].compactMap { $0 }
    }

    /// The masks the flags ask for; `batchDefault` is `batch --mask-secure` or `--no-mask-secure`, which a step's own flag beats.
    /// When `gated`, password masking turned off is refused for an agent until a person confirmed it in this process.
    func plan(batchDefault: Bool? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, gated: Bool = true) throws -> MaskPlan {
        for pattern in maskTexts {
            _ = try MaskPlan.compile(pattern)
        }
        let secure = Screenshot.masksSecure(flag: maskSecure, batchDefault: batchDefault, environment: environment)
        if gated, !secure { try UnmaskedConsent.require() }
        return MaskPlan(
            secure: secure,
            ids: maskIDs,
            labels: maskLabels,
            labelsContaining: maskLabelsContaining,
            texts: maskTexts,
            emails: maskEmails,
            regions: try maskRegions.map { try PointRegion.parse($0, option: "--mask-region") },
            skipsBeneath: maskSkipBeneath
        )
    }
}
