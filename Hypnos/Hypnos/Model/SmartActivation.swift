/*
 Hypnos - Smart Activation (Settings → AI Features)

 When Smooth Motion and AI Upscaling turn themselves on, as a list of rules
 the viewer edits. Each feature has a default (Settings → AI Features) that
 applies to every video; with Smart Activation on for the feature, its rules
 are read first:

 - Rules are checked top to bottom and the first enabled one whose
   conditions all hold decides: it turns the feature on or off for that video.
 - A video no rule fits follows the default.
 - A condition left on "Any" is not checked; one that needs a measurement the
   player does not have yet (the frame rate of a stream still opening) does
   not hold.

 "Boost videos to 60 but not to 120" is one rule, On for videos at 24-30 fps
 (or: at most 60 fps once boosted), and no rule for 50-60 fps. A viewer who
 wants Smooth Motion everywhere except 120 Hz-class sources turns the default
 on and adds an Off rule for 50-60 fps.

 A window decides once per video, when its first measurements arrive
 (`VideoWindowModel.latchSmartConditions`): turning a feature on mid-play
 would reload the 3D pipeline, and a thermal blip should not flap it. The
 video's View Mode menu overrides all of it.
 */

import Foundation
#if os(iOS) || os(visionOS)
import UIKit
#elseif os(macOS)
import IOKit.ps
#endif

/// How big a picture is, by the name its long side goes by.
enum SmartResolution: Int, Codable, CaseIterable, Identifiable {
    case sd = 854, hd720 = 1280, hd1080 = 1920, qhd = 2560, uhd = 3840

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .sd: "480p"
        case .hd720: "720p"
        case .hd1080: "1080p"
        case .qhd: "1440p"
        case .uhd: "4K"
        }
    }

    /// Whether a picture this wide (its longer side) is no bigger than this tier.
    func contains(longSide: Int) -> Bool { longSide <= rawValue + 8 }
}

/// One rule: turn a feature on or off for the videos its conditions fit.
struct SmartRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var isEnabled = true
    /// What the rule does when it fits.
    var turnsOn = true
    /// The video's own frame rate, between these (either end open).
    var minFrameRate: Double?
    var maxFrameRate: Double?
    /// Smooth Motion only: the rate the video would play at once boosted
    /// (twice its own), at most this.
    var maxBoostedFrameRate: Double?
    /// The picture's long side, at most this tier.
    var maxResolution: SmartResolution?
    /// Only for pictures that are not HDR.
    var sdrOnly = false
    /// nil: either way. true: only in Low Power Mode or while the device is
    /// hot. false: only while it has power and heat to spare.
    var whenStrained: Bool?
    /// nil: either power source. true: on battery. false: externally powered.
    var whenOnBattery: Bool?
    /// Only when the battery is at or below this percentage.
    var maxBatteryPercentage: Int?

    /// What a video is, as far as the rules ask.
    struct Subject {
        var frameRate: Double?
        var longSide: Int?
        var isSDR: Bool?
        var strained: Bool
        var onBattery: Bool? = nil
        var batteryPercentage: Int? = nil
    }

    func fits(_ video: Subject) -> Bool {
        if minFrameRate != nil || maxFrameRate != nil || maxBoostedFrameRate != nil {
            guard let rate = video.frameRate else { return false }
            // Standard rates are 23.976 and 29.97, so the ends are loose.
            if let minFrameRate, rate < minFrameRate - 0.5 { return false }
            if let maxFrameRate, rate > maxFrameRate + 0.5 { return false }
            if let maxBoostedFrameRate, rate * 2 > maxBoostedFrameRate + 1 { return false }
        }
        if let maxResolution {
            guard let side = video.longSide, maxResolution.contains(longSide: side) else { return false }
        }
        // A picture whose range is not known yet reads as SDR, as the players do.
        if sdrOnly, video.isSDR == false { return false }
        if let whenStrained, whenStrained != video.strained { return false }
        if let whenOnBattery {
            guard let onBattery = video.onBattery, whenOnBattery == onBattery else { return false }
        }
        if let maxBatteryPercentage {
            guard let batteryPercentage = video.batteryPercentage,
                  batteryPercentage <= maxBatteryPercentage else { return false }
        }
        return true
    }

    /// "On · 24–30 fps · SDR only": the row's text.
    func summary(boosts: Bool) -> String {
        var parts: [String] = []
        switch (minFrameRate, maxFrameRate) {
        case let (low?, high?):
            let range = Self.rateRange(low, high)
            parts.append(String(localized: "\(range) fps", comment: "Smart activation rule condition, joined with others by ' · '; the argument is a frame rate or range such as 24–30"))
        case let (low?, nil):
            let rate = Self.rate(low)
            parts.append(String(localized: "\(rate) fps or more", comment: "Smart activation rule condition, joined with others by ' · '"))
        case let (nil, high?):
            let rate = Self.rate(high)
            parts.append(String(localized: "\(rate) fps or less", comment: "Smart activation rule condition, joined with others by ' · '"))
        default: break
        }
        if boosts, let maxBoostedFrameRate {
            let rate = Self.rate(maxBoostedFrameRate)
            parts.append(String(localized: "boosted to \(rate) fps or less", comment: "Smart activation rule condition, joined with others by ' · '"))
        }
        if let maxResolution {
            let resolution = maxResolution.label
            parts.append(String(localized: "up to \(resolution)", comment: "Smart activation rule condition, joined with others by ' · '; the argument is a resolution such as 1080p"))
        }
        if sdrOnly { parts.append(String(localized: "SDR only", comment: "Smart activation rule condition, joined with others by ' · '")) }
        switch whenStrained {
        case true?: parts.append(String(localized: "in Low Power Mode or when hot", comment: "Smart activation rule condition, joined with others by ' · '"))
        case false?: parts.append(String(localized: "with power to spare", comment: "Smart activation rule condition, joined with others by ' · '"))
        case nil: break
        }
        switch whenOnBattery {
        case true?: parts.append(String(localized: "on battery", comment: "Smart activation rule condition, joined with others by ' · '"))
        case false?: parts.append(String(localized: "plugged in", comment: "Smart activation rule condition, joined with others by ' · '"))
        case nil: break
        }
        if let maxBatteryPercentage { parts.append(String(localized: "battery at most \(maxBatteryPercentage)%", comment: "Smart activation rule condition, joined with others by ' · '")) }
        return parts.isEmpty ? String(localized: "every video", comment: "Smart activation rule with no conditions") : parts.joined(separator: " · ")
    }

    private static func rate(_ value: Double) -> String { String(Int(value.rounded())) }
    private static func rateRange(_ low: Double, _ high: Double) -> String {
        low == high ? rate(low) : "\(rate(low))–\(rate(high))"
    }

    /// Frame rates the editor offers.
    static let frameRateChoices: [Double] = [24, 25, 30, 48, 50, 60, 100, 120]
    static let boostedRateChoices: [Double] = [48, 50, 60, 100, 120]
    static let batteryPercentageChoices: [Int] = Array(stride(from: 10, through: 90, by: 10))
}

/// A rule list for each feature.
struct SmartRules: Codable, Equatable {
    var smoothMotion: [SmartRule]
    var upscaling: [SmartRule]

    /// What a viewer starts with, and what "Restore Suggested Rules" brings
    /// back: hold back when the device is strained, then the videos each
    /// feature helps most. Smooth Motion takes 24-30 fps, whose pans judder;
    /// 50-60 fps already moves in small steps, so it is left alone. Upscaling
    /// takes pictures of 720p and below.
    static let suggested = SmartRules(
        smoothMotion: [
            SmartRule(turnsOn: false, whenStrained: true),
            SmartRule(minFrameRate: 24, maxFrameRate: 30),
        ],
        upscaling: [
            SmartRule(turnsOn: false, whenStrained: true),
            SmartRule(maxResolution: .hd720, sdrOnly: true),
        ])
}

enum SmartActivation {
    /// What the device is doing when a video starts.
    struct Conditions: Equatable {
        var lowPowerMode: Bool
        var thermalState: ProcessInfo.ThermalState
        var onBattery: Bool?
        var batteryPercentage: Int?

        /// The device as it is now.
        @MainActor
        static var current: Conditions {
            let battery = batteryStatus
            return Conditions(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                              thermalState: ProcessInfo.processInfo.thermalState,
                              onBattery: battery.onBattery,
                              batteryPercentage: battery.percentage)
        }

        @MainActor
        private static var batteryStatus: (onBattery: Bool?, percentage: Int?) {
            #if os(iOS) || os(visionOS)
            let device = UIDevice.current
            let wasMonitoring = device.isBatteryMonitoringEnabled
            if !wasMonitoring { device.isBatteryMonitoringEnabled = true }
            let state = device.batteryState
            let level = device.batteryLevel
            if !wasMonitoring { device.isBatteryMonitoringEnabled = false }
            let onBattery: Bool? = switch state {
            case .unplugged: true
            case .charging, .full: false
            case .unknown: nil
            @unknown default: nil
            }
            return (onBattery, level >= 0 ? Int((level * 100).rounded()) : nil)
            #elseif os(macOS)
            let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
            let powerSource = IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String
            let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
            let battery = sources.compactMap { source -> [String: Any]? in
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey as String] as? String == (kIOPSInternalType as String) else { return nil }
                return description
            }.first
            let percentage: Int? = {
                guard let current = battery?[kIOPSCurrentCapacityKey as String] as? Int,
                      let maximum = battery?[kIOPSMaxCapacityKey as String] as? Int,
                      maximum > 0 else { return nil }
                return Int((Double(current) / Double(maximum) * 100).rounded())
            }()
            return (powerSource == (kIOPSBatteryPowerValue as String), percentage)
            #else
            return (nil, nil)
            #endif
        }

        /// Low Power Mode, or serious or critical heat.
        var isStrained: Bool {
            lowPowerMode || thermalState == .serious || thermalState == .critical
        }
    }

    /// What the first enabled rule that fits says; nil when none fits.
    static func decision(_ rules: [SmartRule], for video: SmartRule.Subject) -> Bool? {
        rules.first { $0.isEnabled && $0.fits(video) }?.turnsOn
    }
}
