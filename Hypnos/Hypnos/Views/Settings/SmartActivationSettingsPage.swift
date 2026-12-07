/*
 Hypnos - Settings → AI Features → Smart Activation (visionOS, iOS, macOS)

 The rules that turn Smooth Motion and AI Upscaling on or off per video
 (`SmartActivation`, `SmartRules`): a list for each feature, checked top to
 bottom, edited here. Not on tvOS, whose player has neither feature.
 */

#if !os(tvOS)
#if os(visionOS)
import RAVEMedia
#endif
import SwiftUI

struct SmartActivationSettingsPage: View {
    @Environment(AppModel.self) private var appModel

    /// For the row that opens this page.
    @MainActor static func statusLabel(_ appModel: AppModel) -> String {
        var on: [String] = []
        #if os(visionOS) || os(iOS)
        if appModel.smartSmoothMotion { on.append(String(localized: "Smooth Motion")) }
        #endif
        if appModel.smartUpscaling { on.append(String(localized: "Upscaling", comment: "Short name of AI Upscaling, in a list of the features Smart Activation decides.")) }
        #if os(visionOS)
        if Cinema.shared.headLockedMode == .byLayout { on.append(String(localized: "Head-Locked Sound")) }
        #endif
        return on.isEmpty ? String(localized: "Off", comment: "Smart Activation status: no feature uses rules.") : on.joined(separator: ", ")
    }

    #if os(visionOS)
    /// Head-locked sound is not a rule list: what decides is the audio's
    /// layout, and that has only two answers.
    private var headLockedSoundSection: some View {
        let cinema = Cinema.shared
        return Section {
            Picker("Head-Locked Sound", selection: Binding(
                get: { cinema.headLockedMode },
                set: { cinema.applyHeadLockedMode($0) }
            )) {
                ForEach(RAVEHeadLockedSound.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Head-Locked Sound")
        } footer: {
            Text("By Audio Layout turns the sound of mono and stereo videos with your head, which keeps them at full quality, and leaves 5.1 and 7.1 in the room, so they keep their spatial features. Films with object audio count as surround. The Cinema menu on the player's control strip has the same choice for the video you are watching.")
        }
    }
    #endif

    var body: some View {
        @Bindable var appModel = appModel
        SettingsPage("Smart Activation") {
            Section {
                Text("Choose which videos get a feature without turning it on for all of them. Rules are checked from the top, and the first one that fits a video decides for it. A video no rule fits follows the default in AI Features. A video's View Mode menu still has the last word.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Device power and battery conditions are sampled when a video starts. A rule that needs a battery reading won't fit when that reading is unavailable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            #if os(visionOS) || os(iOS)
            featureSection(
                String(localized: "Smooth Motion"), isOn: $appModel.smartSmoothMotion, rules: $appModel.smartRules.smoothMotion,
                boosts: true, defaultOn: appModel.smoothMotion,
                note: "A video is boosted to twice its frame rate, so a rule for 24–30 fps boosts to 48–60 fps, and leaving out 50–60 fps keeps those from reaching 100–120.")
            #endif
            featureSection(
                String(localized: "AI Upscaling"), isOn: $appModel.smartUpscaling, rules: $appModel.smartRules.upscaling,
                boosts: false, defaultOn: appModel.aiUpscaling,
                note: "Upscaling only ever runs on pictures of 720p and below that are not HDR, so a rule for a bigger picture changes nothing.")

            #if os(visionOS)
            headLockedSoundSection
            #endif

            Section {
                Button("Restore Suggested Rules", role: .destructive) {
                    appModel.smartRules = .suggested
                }
                .disabled(appModel.smartRules == .suggested)
            } footer: {
                Text("Suggested: hold back in Low Power Mode and when the device is hot, give Smooth Motion to 24–30 fps videos, and give AI Upscaling to pictures of 720p and below.")
            }
        }
        #if !os(macOS)
        .toolbar { EditButton() }
        #endif
    }

    @ViewBuilder
    private func featureSection(_ name: String, isOn: Binding<Bool>, rules: Binding<[SmartRule]>,
                                boosts: Bool, defaultOn: Bool, note: LocalizedStringKey) -> some View {
        Section {
            Toggle("Use Rules for \(name)", isOn: isOn)
            if isOn.wrappedValue {
                ForEach(rules) { $rule in
                    NavigationLink {
                        SmartRuleEditor(rule: $rule, feature: name, boosts: boosts)
                    } label: {
                        SmartRuleRow(rule: rule, boosts: boosts)
                    }
                }
                .onDelete { rules.wrappedValue.remove(atOffsets: $0) }
                .onMove { rules.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
                Button {
                    rules.wrappedValue.append(SmartRule())
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
            }
        } header: {
            Text(name)
        } footer: {
            if isOn.wrappedValue {
                (defaultOn
                    ? Text("Videos no rule fits: \(name) on (the default).", comment: "The argument is a feature name, such as Smooth Motion.")
                    : Text("Videos no rule fits: \(name) off (the default).", comment: "The argument is a feature name, such as Smooth Motion."))
                + Text(verbatim: " ") + Text(note)
            } else {
                defaultOn
                    ? Text("Off: \(name) follows the default alone (on).", comment: "The argument is a feature name, such as Smooth Motion.")
                    : Text("Off: \(name) follows the default alone (off).", comment: "The argument is a feature name, such as Smooth Motion.")
            }
        }
    }
}

/// A rule in the list: what it does, and to which videos.
private struct SmartRuleRow: View {
    let rule: SmartRule
    let boosts: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(rule.turnsOn ? "Turn On" : "Turn Off",
                  systemImage: rule.turnsOn ? "checkmark.circle" : "xmark.circle")
            Text(rule.isEnabled
                 ? rule.summary(boosts: boosts)
                 : String(localized: "\(rule.summary(boosts: boosts)) · paused", comment: "A Smart Activation rule that is turned off; the argument is its conditions."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .opacity(rule.isEnabled ? 1 : 0.5)
    }
}

/// One rule's action and conditions.
private struct SmartRuleEditor: View {
    @Binding var rule: SmartRule
    let feature: String
    let boosts: Bool

    var body: some View {
        SettingsPage("\(feature) Rule") {
            Section {
                Picker("Action", selection: $rule.turnsOn) {
                    Text("Turn On").tag(true)
                    Text("Turn Off").tag(false)
                }
                .pickerStyle(.segmented)
                Toggle("Rule Is Active", isOn: $rule.isEnabled)
            } footer: {
                rule.turnsOn
                    ? Text("Turns \(feature) on for the videos below.", comment: "The argument is a feature name, such as Smooth Motion.")
                    : Text("Keeps \(feature) off for the videos below.", comment: "The argument is a feature name, such as Smooth Motion.")
            }

            Section {
                choice("Frame Rate At Least", $rule.minFrameRate, SmartRule.frameRateChoices) { "\(Int($0)) fps" }
                choice("Frame Rate At Most", $rule.maxFrameRate, SmartRule.frameRateChoices) { "\(Int($0)) fps" }
                if boosts {
                    choice("Boosted To At Most", $rule.maxBoostedFrameRate, SmartRule.boostedRateChoices) { "\(Int($0)) fps" }
                }
                choice("Picture Up To", $rule.maxResolution, SmartResolution.allCases) { $0.label }
                Toggle("Only Non-HDR Pictures", isOn: $rule.sdrOnly)
                Picker("Power Source", selection: $rule.whenOnBattery) {
                    Text("Any").tag(Bool?.none)
                    Text("On Battery").tag(Bool?.some(true))
                    Text("Plugged In").tag(Bool?.some(false))
                }
                .pickerStyle(.menu)
                choice("Battery Level At Most", $rule.maxBatteryPercentage,
                       SmartRule.batteryPercentageChoices) { "\($0)%" }
                Picker("Device", selection: $rule.whenStrained) {
                    Text("Any").tag(Bool?.none)
                    Text("Low Power Mode or Hot").tag(Bool?.some(true))
                    Text("Power to Spare").tag(Bool?.some(false))
                }
                .pickerStyle(.menu)
            } header: {
                Text("When the Video Has")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Applies to: \(rule.summary(boosts: boosts)). A setting left on Any is not checked.")
                    if let low = rule.minFrameRate, let high = rule.maxFrameRate, low > high {
                        Text("The lowest frame rate is above the highest, so this rule never fits.")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private func choice<T: Hashable>(_ title: LocalizedStringKey, _ selection: Binding<T?>, _ options: [T],
                                     label: @escaping (T) -> String) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(T?.none)
            ForEach(options, id: \.self) { Text(verbatim: label($0)).tag(T?.some($0)) }
        }
        .pickerStyle(.menu)
    }
}
#endif
