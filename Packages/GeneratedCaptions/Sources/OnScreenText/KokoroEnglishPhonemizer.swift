/*
 On-screen text: pure-Swift English text → Kokoro IPA phonemizer & tokenizer.

 Zero Core ML / neural G2P: uses the Misaki English lexicons
 (`us_lexicon_cache.json` and `gb_lexicon_cache.json`, ~100k+ entries each),
 conservative numeric/date/time text normalization, possessive/compound/
 inflection/initialism resolution, and a lightweight rule-based English G2P
 fallback for rare out-of-vocabulary words (e.g. game names or proper nouns).
 */

import Foundation

struct KokoroEnglishPhonemizer: Sendable {
    struct Lexicon: Sendable {
        let lower: [String: [String]]
        let caseSensitive: [String: [String]]

        private struct Payload: Decodable {
            let lower: [String: [String]]
            let caseSensitive: [String: [String]]
        }

        static func load(from url: URL) throws -> Lexicon {
            let data = try Data(contentsOf: url)
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            return Lexicon(lower: payload.lower, caseSensitive: payload.caseSensitive)
        }
    }

    let us: Lexicon
    let gb: Lexicon?

    /// Kokoro-82M v1.0 IPA vocabulary (token ID 0 is BOS/EOS pad `$`).
    static let vocab: [UnicodeScalar: Int64] = {
        let pairs: [(UInt32, Int64)] = [
            (0x003B, 1), (0x003A, 2), (0x002C, 3), (0x002E, 4), (0x0021, 5), (0x003F, 6),
            (0x2014, 9), (0x2026, 10), (0x0022, 11), (0x0028, 12), (0x0029, 13), (0x201C, 14),
            (0x201D, 15), (0x0020, 16), (0x0303, 17), (0x02A3, 18), (0x02A5, 19), (0x02A6, 20),
            (0x02A8, 21), (0x1D5D, 22), (0xAB67, 23), (0x0041, 24), (0x0049, 25), (0x004F, 31),
            (0x0051, 33), (0x0053, 35), (0x0054, 36), (0x0057, 39), (0x0059, 41), (0x1D4A, 42),
            (0x0061, 43), (0x0062, 44), (0x0063, 45), (0x0064, 46), (0x0065, 47), (0x0066, 48),
            (0x0068, 50), (0x0069, 51), (0x006A, 52), (0x006B, 53), (0x006C, 54), (0x006D, 55),
            (0x006E, 56), (0x006F, 57), (0x0070, 58), (0x0071, 59), (0x0072, 60), (0x0073, 61),
            (0x0074, 62), (0x0075, 63), (0x0076, 64), (0x0077, 65), (0x0078, 66), (0x0079, 67),
            (0x007A, 68), (0x0251, 69), (0x0250, 70), (0x0252, 71), (0x00E6, 72), (0x03B2, 75),
            (0x0254, 76), (0x0255, 77), (0x00E7, 78), (0x0256, 80), (0x00F0, 81), (0x02A4, 82),
            (0x0259, 83), (0x025A, 85), (0x025B, 86), (0x025C, 87), (0x025F, 90), (0x0261, 92),
            (0x0265, 99), (0x0268, 101), (0x026A, 102), (0x029D, 103), (0x026F, 110), (0x0270, 111),
            (0x014B, 112), (0x0273, 113), (0x0272, 114), (0x0274, 115), (0x00F8, 116), (0x0278, 118),
            (0x03B8, 119), (0x0153, 120), (0x0279, 123), (0x027E, 125), (0x027B, 126), (0x0281, 128),
            (0x027D, 129), (0x0282, 130), (0x0283, 131), (0x0288, 132), (0x02A7, 133), (0x028A, 135),
            (0x028B, 136), (0x028C, 138), (0x0263, 139), (0x0264, 140), (0x03C7, 142), (0x028E, 143),
            (0x0292, 147), (0x0294, 148), (0x02C8, 156), (0x02CC, 157), (0x02D0, 158), (0x02B0, 162),
            (0x02B2, 164), (0x2193, 169), (0x2192, 171), (0x2197, 172), (0x2198, 173), (0x1D7B, 177),
        ]
        var dict: [UnicodeScalar: Int64] = [:]
        dict.reserveCapacity(pairs.count)
        for (scalar, id) in pairs {
            if let u = UnicodeScalar(scalar) { dict[u] = id }
        }
        return dict
    }()

    private static let allowedPunctuation: Set<Character> = [
        ";", ":", ",", ".", "!", "?", "—", "…", "\"", "(", ")", "“", "”"
    ]

    private static let smartApostrophes: Set<Character> = ["\u{2019}", "\u{2018}", "\u{02BC}"]
    private static let letterNameOverrides: Set<String> = ["AI", "US"]
    private static let knownLeadingApostropheWords: Set<String> = [
        "'cause", "'em", "'til", "'tis", "'twas", "'twere"
    ]

    /// Converts English text into one or more Kokoro token-ID sequences (`[0, ...ids, 0]`),
    /// each paired with its raw phoneme length (for indexing the voice style pack).
    func tokenize(_ text: String, british: Bool, maxPhonemes: Int = 450) -> [(ids: [Int64], phonemeCount: Int)] {
        let normalized = Self.normalizeText(text)
        let phonemes = phonemize(normalized, british: british)
        guard !phonemes.isEmpty else { return [] }

        let chunks = Self.chunkPhonemes(phonemes, maxLength: min(maxPhonemes, 510))
        return chunks.compactMap { chunk in
            let encoded = Self.encode(chunk)
            guard encoded.count > 2 else { return nil }
            return (ids: encoded, phonemeCount: encoded.count - 2)
        }
    }

    /// Encodes an IPA phoneme string into `[0, ...tokenIDs, 0]`.
    static func encode(_ phonemes: String) -> [Int64] {
        var ids: [Int64] = [0]
        ids.reserveCapacity(phonemes.unicodeScalars.count + 2)
        for scalar in phonemes.unicodeScalars {
            if let id = vocab[scalar] {
                ids.append(id)
            }
        }
        ids.append(0)
        return ids
    }

    func phonemize(_ text: String, british: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let primary = british ? (gb ?? us) : us
        let fallbackLex = british ? us : nil

        var parts: [String] = []
        for token in Self.splitWords(trimmed) {
            guard !token.isEmpty else { continue }
            if token.count == 1, let ch = token.first, !ch.isLetter, !ch.isNumber {
                guard Self.allowedPunctuation.contains(ch) else { continue }
                if parts.isEmpty {
                    parts.append(String(ch))
                } else {
                    parts[parts.count - 1].append(ch)
                }
                continue
            }
            if let ipa = resolveWord(token, primary: primary, secondary: fallbackLex, british: british), !ipa.isEmpty {
                parts.append(ipa)
            }
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Word resolution

    private func resolveWord(
        _ word: String,
        primary: Lexicon,
        secondary: Lexicon?,
        british: Bool,
        allowRuleFallback: Bool = true
    ) -> String? {
        let lowered = word.lowercased()

        if Self.letterNameOverrides.contains(word), let spelled = spellAsLetterNames(word, lexicon: primary) {
            return spelled
        }

        if let hit = lookup(word, in: primary) ?? secondary.flatMap({ lookup(word, in: $0) }) {
            return hit
        }

        // Strict ASCII all-caps initialisms (e.g. FBI, GTA, NPC, DLC).
        if Self.isInitialismCandidate(word), let spelled = spellAsLetterNames(word, lexicon: primary) {
            return spelled
        }

        // Hyphenated compound (e.g. twenty-one, bullet-proof).
        if word.contains("-") {
            let subparts = word.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            if subparts.count >= 2 {
                let resolved = subparts.compactMap {
                    resolveWord($0, primary: primary, secondary: secondary, british: british, allowRuleFallback: allowRuleFallback)
                }
                if resolved.count == subparts.count {
                    return resolved.joined(separator: " ")
                }
            }
        }

        // Possessive / 's clitic.
        if lowered.count >= 3, lowered.hasSuffix("'s") {
            let stem = String(word.dropLast(2))
            if !stem.isEmpty, !stem.hasSuffix("'"),
               let stemIPA = resolveWord(stem, primary: primary, secondary: secondary, british: british, allowRuleFallback: false) {
                return stemIPA + Self.cliticS(after: stemIPA, british: british)
            }
        }

        // Simple regular inflections (-s, -es, -ed, -ing) against the lexicon.
        if let stemmed = resolveInflection(lowered, primary: primary, secondary: secondary, british: british) {
            return stemmed
        }

        guard allowRuleFallback else { return nil }
        let clean = Self.normalizeKey(word)
        guard !clean.isEmpty else { return nil }
        return Self.ruleBasedG2P(clean, british: british)
    }

    private func lookup(_ word: String, in lexicon: Lexicon) -> String? {
        let normalized = Self.normalizeKey(word)
        let lowered = word.lowercased()
        if let p = lexicon.caseSensitive[word] ?? lexicon.caseSensitive[normalized]
            ?? lexicon.lower[lowered] ?? lexicon.lower[normalized], !p.isEmpty {
            return p.joined()
        }
        return nil
    }

    private func resolveInflection(
        _ lowered: String,
        primary: Lexicon,
        secondary: Lexicon?,
        british: Bool
    ) -> String? {
        func findStem(_ s: String) -> String? {
            lookup(s, in: primary) ?? secondary.flatMap { lookup(s, in: $0) }
        }
        if lowered.count > 3, lowered.hasSuffix("s"), !lowered.hasSuffix("ss") {
            let stem = String(lowered.dropLast())
            if let ipa = findStem(stem) { return ipa + Self.cliticS(after: ipa, british: british) }
            if lowered.hasSuffix("es"), lowered.count > 4 {
                let stemES = String(lowered.dropLast(2))
                if let ipa = findStem(stemES) { return ipa + Self.cliticS(after: ipa, british: british) }
            }
        }
        if lowered.count > 4, lowered.hasSuffix("ed") {
            let stem = String(lowered.dropLast(2))
            if let ipa = findStem(stem) ?? findStem(stem + "e") {
                return ipa + Self.cliticED(after: ipa, british: british)
            }
        }
        if lowered.count > 5, lowered.hasSuffix("ing") {
            let stem = String(lowered.dropLast(3))
            if let ipa = findStem(stem) ?? findStem(stem + "e") {
                return ipa + "ɪŋ"
            }
        }
        return nil
    }

    private static let voicelessNonSibilants: Set<Character> = ["p", "t", "k", "f", "θ"]
    private static let sibilants: Set<Character> = ["s", "z", "ʃ", "ʒ", "ʧ", "ʤ"]

    private static func cliticS(after stemIPA: String, british: Bool) -> String {
        guard let last = stemIPA.last else { return "z" }
        if voicelessNonSibilants.contains(last) { return "s" }
        if sibilants.contains(last) { return british ? "ɪz" : "ᵻz" }
        return "z"
    }

    private static let voicelessStopsAndFricatives: Set<Character> = ["p", "k", "f", "s", "ʃ", "ʧ", "θ"]

    private static func cliticED(after stemIPA: String, british: Bool) -> String {
        guard let last = stemIPA.last else { return "d" }
        if last == "t" || last == "d" { return british ? "ɪd" : "ᵻd" }
        if voicelessStopsAndFricatives.contains(last) { return "t" }
        return "d"
    }

    private static func isInitialismCandidate(_ word: String) -> Bool {
        guard word.count >= 2, word.count <= 5 else { return false }
        return word.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    private func spellAsLetterNames(_ word: String, lexicon: Lexicon) -> String? {
        var out: [String] = []
        for ch in word {
            let key = String(ch)
            guard let tokens = lexicon.caseSensitive[key] ?? us.caseSensitive[key], !tokens.isEmpty else {
                return nil
            }
            out.append(tokens.joined())
        }
        return out.joined(separator: " ")
    }

    private static func normalizeKey(_ word: String) -> String {
        let lowered = word.lowercased()
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "'"))
        return String(String.UnicodeScalarView(lowered.unicodeScalars.filter { allowed.contains($0) }))
    }

    // MARK: - Rule-based English G2P fallback (zero Core ML)

    /// Lightweight letter-to-sound fallback for rare English OOV words
    /// (proper nouns, game names, slang) not in the Misaki lexicon.
    private static func ruleBasedG2P(_ word: String, british: Bool) -> String {
        let chars = Array(word.filter(\.isLetter))
        guard !chars.isEmpty else { return "" }
        let rSound = british ? "" : "ɹ"
        var out = ""
        var i = 0
        let n = chars.count
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

        while i < n {
            let c = chars[i]
            let next: Character? = i + 1 < n ? chars[i + 1] : nil
            let next2: Character? = i + 2 < n ? chars[i + 2] : nil

            // Common multi-letter suffixes and digraphs
            if i + 4 == n, String(chars[i..<n]) == "tion" { out += "ʃən"; break }
            if i + 4 == n, String(chars[i..<n]) == "sion" { out += "ʒən"; break }
            if i + 3 == n, String(chars[i..<n]) == "ing" { out += "ɪŋ"; break }

            switch (c, next) {
            case ("s", "h"): out += "ʃ"; i += 2; continue
            case ("c", "h"): out += "ʧ"; i += 2; continue
            case ("t", "h"): out += "θ"; i += 2; continue
            case ("p", "h"): out += "f"; i += 2; continue
            case ("n", "g"): out += "ŋ"; i += 2; continue
            case ("w", "h"): out += "w"; i += 2; continue
            case ("c", "k"): out += "k"; i += 2; continue
            case ("q", "u"): out += "kw"; i += 2; continue
            case ("e", "e"), ("e", "a"): out += "i"; i += 2; continue
            case ("o", "o"): out += "u"; i += 2; continue
            case ("o", "u"), ("o", "w"): out += "W"; i += 2; continue
            case ("o", "i"), ("o", "y"): out += "ɔɪ"; i += 2; continue
            case ("a", "i"), ("a", "y"): out += "A"; i += 2; continue
            case ("a", "u"), ("a", "w"): out += "ɔ"; i += 2; continue
            case ("a", "r"): out += "ɑ" + rSound; i += 2; continue
            case ("o", "r"): out += "ɔ" + rSound; i += 2; continue
            case ("e", "r"), ("i", "r"), ("u", "r"): out += british ? "ɜ" : "ɜɹ"; i += 2; continue
            default: break
            }

            // Skip doubled consonants
            if let next, next == c, !vowels.contains(c) { i += 1; continue }

            // Silent final 'e' when preceded by a consonant in multi-letter words
            if c == "e", i == n - 1, n > 2, !vowels.contains(chars[i - 1]) {
                i += 1; continue
            }

            switch c {
            case "a": out += (next != nil && next2 == "e" && !vowels.contains(next!)) ? "A" : "æ"
            case "b": out += "b"
            case "c": out += (next == "e" || next == "i" || next == "y") ? "s" : "k"
            case "d": out += "d"
            case "e": out += (next != nil && next2 == "e" && !vowels.contains(next!)) ? "i" : "ɛ"
            case "f": out += "f"
            case "g": out += (next == "e" || next == "i" || next == "y") ? "ʤ" : "ɡ"
            case "h": out += "h"
            case "i": out += (next != nil && next2 == "e" && !vowels.contains(next!)) ? "I" : "ɪ"
            case "j": out += "ʤ"
            case "k": out += "k"
            case "l": out += "l"
            case "m": out += "m"
            case "n": out += "n"
            case "o": out += (next != nil && next2 == "e" && !vowels.contains(next!)) ? "O" : "ɑ"
            case "p": out += "p"
            case "q": out += "k"
            case "r": out += "ɹ"
            case "s": out += "s"
            case "t": out += "t"
            case "u": out += (next != nil && next2 == "e" && !vowels.contains(next!)) ? "ju" : "ʌ"
            case "v": out += "v"
            case "w": out += "w"
            case "x": out += "ks"
            case "y": out += (i == 0) ? "j" : (i == n - 1 ? "i" : "ɪ")
            case "z": out += "z"
            default: break
            }
            i += 1
        }
        return out.isEmpty ? "" : "ˈ" + out
    }

    // MARK: - Text normalization (numbers, symbols, punctuation)

    static func normalizeText(_ text: String) -> String {
        var s = String(text.map { smartApostrophes.contains($0) ? "'" : $0 })
        s = s.replacingOccurrences(of: "–", with: "—")
        s = s.replacingOccurrences(of: "...", with: "…")
        s = s.replacingOccurrences(of: "&", with: " and ")

        // Currency like $50 or $3.50
        s = replaceRegex(#"\$(\d+)\.(\d{2})\b"#, in: s) { m in
            let dollars = spellNumber(Int(m[1]) ?? 0)
            let cents = Int(m[2]) ?? 0
            return cents == 0 ? "\(dollars) dollars" : "\(dollars) dollars and \(spellNumber(cents)) cents"
        }
        s = replaceRegex(#"\$(\d+)\b"#, in: s) { m in
            let v = Int(m[1]) ?? 0
            return "\(spellNumber(v)) \(v == 1 ? "dollar" : "dollars")"
        }
        // Percentages like 50% or 3.5%
        s = replaceRegex(#"(\d+)\.(\d+)%"#, in: s) { m in
            "\(spellNumber(Int(m[1]) ?? 0)) point \(spellDigits(m[2])) percent"
        }
        s = replaceRegex(#"(\d+)%"#, in: s) { m in
            "\(spellNumber(Int(m[1]) ?? 0)) percent"
        }
        // Decimals like 3.14
        s = replaceRegex(#"\b(\d+)\.(\d+)\b"#, in: s) { m in
            "\(spellNumber(Int(m[1]) ?? 0)) point \(spellDigits(m[2]))"
        }
        // Ordinals like 1st, 2nd, 3rd, 21st
        s = replaceRegex(#"\b(\d+)(st|nd|rd|th)\b"#, in: s, caseInsensitive: true) { m in
            guard let v = Int(m[1]), v >= 0, v < 10_000 else { return m[0] }
            return spellOrdinal(v)
        }
        // Standalone integers (including 4-digit years 1000..2099)
        s = replaceRegex(#"\b(\d+)\b"#, in: s) { m in
            let raw = m[1]
            if raw.count > 1, raw.hasPrefix("0") { return spellDigits(raw) }
            guard let v = Int(raw), v < 1_000_000_000 else { return spellDigits(raw) }
            if raw.count == 4, v >= 1000, v <= 2099 {
                return spellYear(v)
            }
            return spellNumber(v)
        }
        return s
    }

    private static func replaceRegex(
        _ pattern: String,
        in text: String,
        caseInsensitive: Bool = false,
        transform: ([String]) -> String
    ) -> String {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var lastEnd = 0
        for match in matches {
            result += ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            var groups: [String] = []
            for i in 0..<match.numberOfRanges {
                let r = match.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            lastEnd = match.range.location + match.range.length
        }
        result += ns.substring(from: lastEnd)
        return result
    }

    private static let ones = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"
    ]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    private static func spellDigits(_ s: String) -> String {
        s.compactMap { $0.wholeNumberValue.map { ones[$0] } }.joined(separator: " ")
    }

    private static func spellNumber(_ n: Int) -> String {
        if n < 0 { return "minus " + spellNumber(-n) }
        if n < 20 { return ones[n] }
        if n < 100 {
            let t = tens[n / 10]
            let r = n % 10
            return r == 0 ? t : "\(t) \(ones[r])"
        }
        if n < 1_000 {
            let h = "\(ones[n / 100]) hundred"
            let r = n % 100
            return r == 0 ? h : "\(h) \(spellNumber(r))"
        }
        if n < 1_000_000 {
            let k = "\(spellNumber(n / 1_000)) thousand"
            let r = n % 1_000
            return r == 0 ? k : "\(k) \(spellNumber(r))"
        }
        let m = "\(spellNumber(n / 1_000_000)) million"
        let r = n % 1_000_000
        return r == 0 ? m : "\(m) \(spellNumber(r))"
    }

    private static func spellYear(_ year: Int) -> String {
        let hi = year / 100
        let lo = year % 100
        if year >= 2000 && year < 2010 {
            return lo == 0 ? "two thousand" : "two thousand \(ones[lo])"
        }
        if lo == 0 { return "\(spellNumber(hi)) hundred" }
        if lo < 10 { return "\(spellNumber(hi)) oh \(ones[lo])" }
        return "\(spellNumber(hi)) \(spellNumber(lo))"
    }

    private static func spellOrdinal(_ n: Int) -> String {
        let base = spellNumber(n)
        let specials: [(String, String)] = [
            ("one", "first"), ("two", "second"), ("three", "third"), ("five", "fifth"),
            ("eight", "eighth"), ("nine", "ninth"), ("twelve", "twelfth")
        ]
        for (suffix, replacement) in specials where base.hasSuffix(suffix) {
            return String(base.dropLast(suffix.count)) + replacement
        }
        if base.hasSuffix("y") { return String(base.dropLast()) + "ieth" }
        return base + "th"
    }

    // MARK: - Word splitter & phoneme chunker

    private static func splitWords(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty { out.append(current); current.removeAll(keepingCapacity: true) }
        }
        for index in text.indices {
            let ch = text[index]
            if ch.isWhitespace {
                flush()
            } else if ch == "'" {
                let nextIndex = text.index(after: index)
                let nextIsWord = nextIndex < text.endIndex && (text[nextIndex].isLetter || text[nextIndex].isNumber)
                if !current.isEmpty && nextIsWord {
                    current.append(ch)
                } else if current.isEmpty && startsKnownLeadingApostropheWord(in: text, at: index) {
                    current.append(ch)
                } else {
                    flush(); out.append(String(ch))
                }
            } else if ch.isLetter || ch.isNumber || ch == "-" {
                current.append(ch)
            } else {
                flush(); out.append(String(ch))
            }
        }
        flush()
        return out
    }

    private static func startsKnownLeadingApostropheWord(in text: String, at apostropheIndex: String.Index) -> Bool {
        let nextIndex = text.index(after: apostropheIndex)
        guard nextIndex < text.endIndex, text[nextIndex].isLetter else { return false }
        var endIndex = nextIndex
        while endIndex < text.endIndex, text[endIndex].isLetter { endIndex = text.index(after: endIndex) }
        return knownLeadingApostropheWords.contains("'" + text[nextIndex..<endIndex].lowercased())
    }

    private static func chunkPhonemes(_ phonemes: String, maxLength: Int) -> [String] {
        if phonemes.unicodeScalars.count <= maxLength { return [phonemes] }
        var chunks: [String] = []
        var remaining = phonemes[...]
        let sentenceBreaks: Set<Character> = [".", "!", "?", "…"]
        let clauseBreaks: Set<Character> = [",", ";", ":", "—"]

        while !remaining.isEmpty {
            let trimmed = remaining.drop(while: \.isWhitespace)
            if trimmed.unicodeScalars.count <= maxLength {
                if !trimmed.isEmpty { chunks.append(String(trimmed)) }
                break
            }
            var limit = trimmed.startIndex
            var count = 0
            while limit < trimmed.endIndex {
                let next = trimmed.index(after: limit)
                let c = trimmed[limit].unicodeScalars.count
                if count + c > maxLength { break }
                count += c
                limit = next
            }
            let window = trimmed[..<limit]
            let cut: Substring.Index
            if let i = window.lastIndex(where: { sentenceBreaks.contains($0) }) {
                cut = window.index(after: i)
            } else if let i = window.lastIndex(where: { clauseBreaks.contains($0) }) {
                cut = window.index(after: i)
            } else if let i = window.lastIndex(where: \.isWhitespace) {
                cut = i
            } else {
                cut = limit
            }
            let part = String(trimmed[..<cut]).trimmingCharacters(in: .whitespaces)
            if !part.isEmpty { chunks.append(part) }
            remaining = trimmed[cut...]
        }
        return chunks
    }
}
