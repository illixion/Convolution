/*
 Hypnos - SponsorBlock category colours

 Each SponsorBlock category is drawn in its own colour on the skip button
 and its undo: SponsorBlock's own palette by default, changed by the viewer
 in Settings → YouTube (the colour wells are not on tvOS, which keeps the
 defaults). Stored as hex in the shared defaults; only Settings writes it.
 */

#if HYPNOS_YOUTUBE

import SwiftUI

enum SponsorBlockColors {
    /// SponsorBlock's own colours for its categories.
    private static let defaultHex: [SponsorBlockCategory: String] = [
        .sponsor: "00D400",
        .selfpromo: "FFFF00",
        .interaction: "CC00FF",
        .intro: "00FFFF",
        .outro: "0202ED",
        .preview: "008FD6",
        .musicOfftopic: "FF9900",
        .filler: "7300FF",
    ]

    static func storageKey(_ category: SponsorBlockCategory) -> String {
        "youtube.sponsorblock.\(category.rawValue).color"
    }

    /// The colour the category is drawn in now.
    static func color(for category: SponsorBlockCategory) -> Color {
        let saved = HypnosDefaults.store.string(forKey: storageKey(category))
        return color(hex: saved ?? defaultHex[category] ?? "FFFFFF")
    }

    /// Whether the viewer has changed this category from its default.
    static func isCustom(_ category: SponsorBlockCategory) -> Bool {
        HypnosDefaults.store.string(forKey: storageKey(category)) != nil
    }

    static func save(_ color: Color, for category: SponsorBlockCategory) {
        HypnosDefaults.store.set(hex(of: color), forKey: storageKey(category))
    }

    /// Back to SponsorBlock's colour for the category.
    static func reset(_ category: SponsorBlockCategory) {
        HypnosDefaults.store.removeObject(forKey: storageKey(category))
    }

    /// Black or white, whichever reads over `color`.
    static func labelColor(on color: Color) -> Color {
        let c = color.resolve(in: EnvironmentValues())
        let luminance = 0.299 * Double(c.red) + 0.587 * Double(c.green) + 0.114 * Double(c.blue)
        return luminance > 0.6 ? .black : .white
    }

    static func color(hex: String) -> Color {
        let value = UInt32(hex, radix: 16) ?? 0xFFFFFF
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func hex(of color: Color) -> String {
        let c = color.resolve(in: EnvironmentValues())
        func byte(_ component: Float) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(c.red), byte(c.green), byte(c.blue))
    }
}

#endif
