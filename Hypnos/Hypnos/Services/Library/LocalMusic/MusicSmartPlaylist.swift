/*
 Hypnos - Local Music: Smart Playlist rules & starter templates.

 Smart playlists are saved as validated JSON rules (`MusicSmartPlaylistSpec`) in SQLite and
 evaluated dynamically against `tracks` + `track_user_state`.
 */

import Foundation

enum MusicSmartRuleField: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case genre
    case artist
    case albumArtist
    case album
    case title
    case year
    case rating
    case playCount
    case isFavorite
    case dateAddedDays
    case lastPlayedDays
    case neverPlayed

    var id: Self { self }

    var title: String {
        switch self {
        case .genre: String(localized: "Genre")
        case .artist: String(localized: "Artist")
        case .albumArtist: String(localized: "Album Artist")
        case .album: String(localized: "Album")
        case .title: String(localized: "Song Title")
        case .year: String(localized: "Year")
        case .rating: String(localized: "Rating (Stars)")
        case .playCount: String(localized: "Plays")
        case .isFavorite: String(localized: "Favorite")
        case .dateAddedDays: String(localized: "Date Added (Days Ago)")
        case .lastPlayedDays: String(localized: "Last Played (Days Ago)")
        case .neverPlayed: String(localized: "Never Played")
        }
    }

    var availableOperators: [MusicSmartRuleOperator] {
        switch self {
        case .genre, .artist, .albumArtist, .album, .title:
            [.contains, .doesNotContain, .equals, .notEquals]
        case .year, .rating, .playCount:
            [.equals, .notEquals, .greaterThan, .lessThan]
        case .isFavorite, .neverPlayed:
            [.isTrue, .isFalse]
        case .dateAddedDays, .lastPlayedDays:
            [.inLastDays, .notInLastDays]
        }
    }

    var defaultOperator: MusicSmartRuleOperator { availableOperators[0] }

    var isNumeric: Bool {
        switch self {
        case .year, .rating, .playCount, .dateAddedDays, .lastPlayedDays: true
        default: false
        }
    }

    var isBoolean: Bool {
        self == .isFavorite || self == .neverPlayed
    }
}

enum MusicSmartRuleOperator: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case contains
    case doesNotContain
    case equals
    case notEquals
    case greaterThan
    case lessThan
    case inLastDays
    case notInLastDays
    case isTrue
    case isFalse

    var id: Self { self }

    var title: String {
        switch self {
        case .contains: String(localized: "contains")
        case .doesNotContain: String(localized: "does not contain")
        case .equals: String(localized: "is")
        case .notEquals: String(localized: "is not")
        case .greaterThan: String(localized: "is greater than")
        case .lessThan: String(localized: "is less than")
        case .inLastDays: String(localized: "in the last (days)")
        case .notInLastDays: String(localized: "not in the last (days)")
        case .isTrue: String(localized: "is true")
        case .isFalse: String(localized: "is false")
        }
    }
}

struct MusicSmartRule: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var field: MusicSmartRuleField
    var op: MusicSmartRuleOperator
    var value: String

    init(id: UUID = UUID(), field: MusicSmartRuleField = .genre, op: MusicSmartRuleOperator? = nil, value: String = "") {
        self.id = id
        self.field = field
        self.op = op ?? field.defaultOperator
        self.value = value
    }
}

struct MusicSmartPlaylistSpec: Codable, Hashable, Sendable {
    var matchAll: Bool
    var rules: [MusicSmartRule]
    var sortBy: MusicSort
    var sortDescending: Bool
    var limit: Int?

    static let `default` = MusicSmartPlaylistSpec(
        matchAll: true,
        rules: [MusicSmartRule(field: .isFavorite, op: .isTrue, value: "")],
        sortBy: .dateAdded,
        sortDescending: true,
        limit: 50
    )

    static let presets: [(name: String, spec: MusicSmartPlaylistSpec)] = [
        (
            "Recently Added Favorites",
            MusicSmartPlaylistSpec(
                matchAll: true,
                rules: [
                    MusicSmartRule(field: .isFavorite, op: .isTrue, value: ""),
                    MusicSmartRule(field: .dateAddedDays, op: .inLastDays, value: "90")
                ],
                sortBy: .dateAdded,
                sortDescending: true,
                limit: 50
            )
        ),
        (
            "Top Rated Unplayed",
            MusicSmartPlaylistSpec(
                matchAll: true,
                rules: [
                    MusicSmartRule(field: .rating, op: .greaterThan, value: "3"),
                    MusicSmartRule(field: .neverPlayed, op: .isTrue, value: "")
                ],
                sortBy: .random,
                sortDescending: false,
                limit: 40
            )
        ),
        (
            "Most Played",
            MusicSmartPlaylistSpec(
                matchAll: true,
                rules: [
                    MusicSmartRule(field: .playCount, op: .greaterThan, value: "0")
                ],
                sortBy: .plays,
                sortDescending: true,
                limit: 50
            )
        ),
        (
            "Forgotten Gems",
            MusicSmartPlaylistSpec(
                matchAll: true,
                rules: [
                    MusicSmartRule(field: .rating, op: .greaterThan, value: "3"),
                    MusicSmartRule(field: .lastPlayedDays, op: .notInLastDays, value: "60")
                ],
                sortBy: .random,
                sortDescending: false,
                limit: 40
            )
        )
    ]
}
