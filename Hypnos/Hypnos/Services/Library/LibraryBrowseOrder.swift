/*
 Hypnos - Library browse: sort orders and the A-Z jump index

 Pure logic, no UI and no networking, so the rules for "which letter does this
 title file under" live in one place. Jellyfin's own `SortName` already drops
 a leading "The", "A" or "An" (its default `SortRemoveWords`), and the server
 pages in that order, so the letters here have to be computed the same way or
 a jump would land on the wrong page.
 */

import Foundation

/// How the Library browse grid is ordered.
enum LibraryBrowseSort: String, CaseIterable, Identifiable, Sendable {
    case title, dateAdded, year, rating

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: String(localized: "Title", comment: "Library sort order")
        case .dateAdded: String(localized: "Date Added", comment: "Library sort order")
        case .year: String(localized: "Year", comment: "Library sort order")
        case .rating: String(localized: "Rating", comment: "Library sort order")
        }
    }

    var systemImage: String {
        switch self {
        case .title: "textformat.abc"
        case .dateAdded: "clock"
        case .year: "calendar"
        case .rating: "star"
        }
    }

    /// Jellyfin's `SortBy`, always ending in a name so paging never sees ties
    /// in a different order twice.
    var jellyfinSortBy: String {
        switch self {
        case .title: "SortName"
        case .dateAdded: "DateCreated,SortName"
        case .year: "ProductionYear,SortName"
        case .rating: "CommunityRating,SortName"
        }
    }

    /// Newest, latest and best first read naturally; titles run A to Z.
    var descending: Bool { self != .title }

    /// Only a title order has letters to jump between.
    var supportsLetterJump: Bool { self == .title }
}

/// The letters of the jump index and how a title maps onto them.
enum LibraryTitleIndex {
    /// `#` first (digits, symbols, anything not A-Z), then A to Z.
    static let letters: [String] = ["#"] + (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }

    private static let articles = ["the ", "a ", "an "]

    /// The text a title is ordered by: the server's `SortName` when it has
    /// one, else the title, lower-cased, with one leading article removed.
    static func sortKey(title: String, sortTitle: String?) -> String {
        let source = (sortTitle?.isEmpty == false ? sortTitle! : title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for article in articles where source.hasPrefix(article) && source.count > article.count {
            return String(source.dropFirst(article.count)).trimmingCharacters(in: .whitespaces)
        }
        return source
    }

    /// The jump-index letter a sort key files under: "A" to "Z" with accents
    /// folded ("Émile" files under E), "#" for everything else.
    static func letter(forSortKey key: String) -> String {
        guard let first = key.first else { return "#" }
        let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        guard let scalar = folded.unicodeScalars.first, folded.unicodeScalars.count == 1,
              scalar.value >= 65, scalar.value <= 90 else { return "#" }
        return folded
    }
}

/// Where each letter starts in a library listed in title order.
struct LibraryLetterIndex: Equatable, Sendable {
    /// First position of each letter that has a title.
    private(set) var starts: [String: Int] = [:]
    private(set) var total = 0

    /// `sortKeys` in the server's order (title order).
    init(sortKeys: [String]) {
        total = sortKeys.count
        for (position, key) in sortKeys.enumerated() {
            let letter = LibraryTitleIndex.letter(forSortKey: key)
            if starts[letter] == nil { starts[letter] = position }
        }
    }

    init() {}

    func hasTitles(under letter: String) -> Bool { starts[letter] != nil }

    /// The position to start listing from for `letter`. A letter with no
    /// titles lands on the next one that has some, so a tap never does nothing
    /// visible; past the last letter it is nil.
    func offset(for letter: String) -> Int? {
        if let exact = starts[letter] { return exact }
        guard let index = LibraryTitleIndex.letters.firstIndex(of: letter) else { return nil }
        for next in LibraryTitleIndex.letters[(index + 1)...] {
            if let start = starts[next] { return start }
        }
        return nil
    }

    /// The letter a position belongs to (for showing where a jump landed).
    func letter(at position: Int) -> String? {
        starts.filter { $0.value <= position }.max { $0.value < $1.value }?.key
    }
}
