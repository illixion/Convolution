/*
 Hypnos - Local Music: audio metadata reader, FLAC Vorbis/Picture parser,
 fast content fingerprinting, and accessible `cover.jpg` artwork export.
 */

import AudioToolbox
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct LocalMusicScannedTrack: Sendable {
    let sourceURL: URL
    let relativePath: String?
    let fileSize: Int64
    let mtime: Double
    let contentFingerprint: String

    var title: String
    var sortTitle: String
    var artist: String
    var albumArtist: String
    var album: String
    var composer: String
    var genre: String
    var year: Int?
    var trackNumber: Int?
    var trackTotal: Int?
    var discNumber: Int?
    var discTotal: Int?
    var isCompilation: Bool

    var durationSeconds: Double
    var container: String
    var codec: String
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var channels: Int?

    var replayGainTrackDB: Double?
    var replayGainAlbumDB: Double?
    var lyrics: String?
    var comment: String?
    var embeddedArtworkData: Data?
    var sidecarArtworkURL: URL?

    var hasArtwork: Bool { embeddedArtworkData != nil || sidecarArtworkURL != nil }

    var templateFields: MusicTemplateFields {
        MusicTemplateFields(
            albumArtist: albumArtist.isEmpty ? artist : albumArtist,
            artist: artist,
            album: album,
            year: year,
            discNumber: discNumber,
            discTotal: discTotal,
            trackNumber: trackNumber,
            title: title,
            genre: genre.isEmpty ? nil : genre,
            ext: sourceURL.pathExtension.lowercased(),
            isCompilation: isCompilation
        )
    }
}

enum LocalMusicMetadata {
    static let supportedExtensions: Set<String> = [
        "flac", "mp3", "m4a", "mp4", "m4b", "alac", "wav", "aiff", "aif", "caf", "aac", "ogg", "opus"
    ]

    static let sidecarArtworkNames: [String] = [
        "cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.jpeg", "front.jpg", "front.png", "artwork.jpg"
    ]

    static func isSupportedAudioFile(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func scan(url: URL, relativePath: String? = nil) async -> LocalMusicScannedTrack {
        let ext = url.pathExtension.lowercased()
        let attrs = (try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]))
        let fileSize = Int64(attrs?.fileSize ?? 0)
        let mtime = attrs?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let fingerprint = computeFingerprint(url: url, fileSize: fileSize)

        var track = LocalMusicScannedTrack(
            sourceURL: url,
            relativePath: relativePath,
            fileSize: fileSize,
            mtime: mtime,
            contentFingerprint: fingerprint,
            title: url.deletingPathExtension().lastPathComponent,
            sortTitle: "",
            artist: "Unknown Artist",
            albumArtist: "",
            album: "Unknown Album",
            composer: "",
            genre: "",
            year: nil,
            trackNumber: nil,
            trackTotal: nil,
            discNumber: nil,
            discTotal: nil,
            isCompilation: false,
            durationSeconds: 0,
            container: ext,
            codec: ext,
            sampleRate: nil,
            bitDepth: nil,
            bitrate: nil,
            channels: nil,
            replayGainTrackDB: nil,
            replayGainAlbumDB: nil,
            lyrics: nil,
            comment: nil,
            embeddedArtworkData: nil,
            sidecarArtworkURL: findSidecarArtwork(near: url)
        )

        // Read audio stream properties via AVAudioFile.
        if let audioFile = try? AVAudioFile(forReading: url) {
            let format = audioFile.fileFormat
            let rate = Int(format.sampleRate)
            if rate > 0 {
                track.sampleRate = rate
                track.durationSeconds = Double(audioFile.length) / format.sampleRate
            }
            if format.channelCount > 0 {
                track.channels = Int(format.channelCount)
            }
            if let depth = format.settings[AVLinearPCMBitDepthKey] as? Int, depth > 0 {
                track.bitDepth = depth
            } else if ext == "flac" || ext == "alac" {
                track.bitDepth = 16
            }
            if track.durationSeconds > 0 && fileSize > 0 {
                track.bitrate = Int((Double(fileSize) * 8.0) / track.durationSeconds)
            }
        }

        // Read AVURLAsset metadata.
        let asset = AVURLAsset(url: url)
        if track.durationSeconds <= 0, let duration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(duration)
            if secs.isFinite && secs > 0 { track.durationSeconds = secs }
        }
        if let formatDescriptions = try? await asset.load(.tracks).first?.load(.formatDescriptions),
           let firstDesc = formatDescriptions.first {
            let subType = CMFormatDescriptionGetMediaSubType(firstDesc)
            if let codec = codecName(for: subType) {
                track.codec = codec
            }
        }
        if let items = try? await asset.load(.metadata) {
            for item in items {
                await applyMetadataItem(item, to: &track)
            }
        }
        // Also check commonMetadata if any field is still empty.
        if let common = try? await asset.load(.commonMetadata) {
            for item in common {
                await applyCommonMetadataItem(item, to: &track)
            }
        }

        // FLAC Vorbis comment & PICTURE block fallback (AVFoundation often misses Vorbis tags/ReplayGain/art).
        if ext == "flac" {
            parseFLACMetadata(url: url, into: &track)
        }

        // Sidecar .lrc lyrics fallback if no embedded lyrics were found.
        if (track.lyrics ?? "").isEmpty {
            let lrcURL = url.deletingPathExtension().appendingPathExtension("lrc")
            if let lrcText = try? String(contentsOf: lrcURL, encoding: .utf8), !lrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                track.lyrics = lrcText
            }
        }

        if track.albumArtist.isEmpty {
            track.albumArtist = track.artist
        }
        if track.sortTitle.isEmpty {
            track.sortTitle = track.title
        }
        return track
    }

    /// Fast content fingerprint: SHA-256 of fileSize + first 64 KB + last 64 KB.
    static func computeFingerprint(url: URL, fileSize: Int64) -> String {
        var hasher = SHA256()
        var sizeLE = fileSize.littleEndian
        withUnsafeBytes(of: &sizeLE) { hasher.update(data: Data($0)) }
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let chunk = 65_536
            if let head = try? handle.read(upToCount: chunk) {
                hasher.update(data: head)
            }
            if fileSize > Int64(chunk) {
                let tailOffset = UInt64(max(0, fileSize - Int64(chunk)))
                try? handle.seek(toOffset: tailOffset)
                if let tail = try? handle.read(upToCount: chunk) {
                    hasher.update(data: tail)
                }
            }
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func findSidecarArtwork(near audioURL: URL) -> URL? {
        let dir = audioURL.deletingLastPathComponent()
        guard let contents = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        let byLower = Dictionary(contents.map { ($0.lastPathComponent.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        for name in sidecarArtworkNames {
            if let match = byLower[name] { return match }
        }
        return nil
    }

    /// Exports image bytes (JPEG/PNG/HEIC/etc.) as a clean JPEG file at `destinationURL`.
    static func exportArtworkAsJPEG(data: Data, to destinationURL: URL, quality: Double = 0.9) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return false }
        let dir = destinationURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).tmp.jpg")
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        let clampedQuality = min(1.0, max(0.3, quality))
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: clampedQuality]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
    }

    // MARK: - AVMetadataItem helpers

    private static func applyCommonMetadataItem(_ item: AVMetadataItem, to track: inout LocalMusicScannedTrack) async {
        guard let key = item.commonKey else { return }
        switch key {
        case .commonKeyTitle:
            if let v = try? await item.load(.stringValue), !v.isEmpty { track.title = v }
        case .commonKeyArtist:
            if let v = try? await item.load(.stringValue), !v.isEmpty { track.artist = v }
        case .commonKeyAlbumName:
            if let v = try? await item.load(.stringValue), !v.isEmpty { track.album = v }
        case .commonKeyType:
            if let v = try? await item.load(.stringValue), !v.isEmpty, track.genre.isEmpty { track.genre = v }
        case .commonKeyArtwork:
            if track.embeddedArtworkData == nil, let data = try? await item.load(.dataValue), !data.isEmpty {
                track.embeddedArtworkData = data
            }
        case .commonKeyCreationDate:
            if track.year == nil, let v = try? await item.load(.stringValue), let y = parseYear(v) {
                track.year = y
            }
        default:
            break
        }
    }

    private static func applyMetadataItem(_ item: AVMetadataItem, to track: inout LocalMusicScannedTrack) async {
        let id = (item.identifier?.rawValue.removingPercentEncoding ?? item.identifier?.rawValue ?? "").lowercased()
        let keyStr = (item.key as? String)?.lowercased() ?? ""
        let combined = id + "|" + keyStr

        if combined.contains("artwork") || combined.contains("apic") || combined.contains("covr") {
            if track.embeddedArtworkData == nil, let data = try? await item.load(.dataValue), !data.isEmpty {
                track.embeddedArtworkData = data
            }
            return
        }

        if combined.contains("tracknumber") || combined.contains("trkn") || combined.contains("trck") {
            if let data = try? await item.load(.dataValue), data.count >= 4 {
                let bytes = [UInt8](data)
                if bytes.count >= 4 {
                    let num = Int(bytes[2]) << 8 | Int(bytes[3])
                    if num > 0 { track.trackNumber = num }
                    if bytes.count >= 6 {
                        let tot = Int(bytes[4]) << 8 | Int(bytes[5])
                        if tot > 0 { track.trackTotal = tot }
                    }
                    return
                }
            }
            if let str = try? await item.load(.stringValue) {
                let (num, tot) = parseSlashPair(str)
                if let num { track.trackNumber = num }
                if let tot { track.trackTotal = tot }
            }
            return
        }

        if combined.contains("discnumber") || combined.contains("disk") || combined.contains("tpos") {
            if let data = try? await item.load(.dataValue), data.count >= 4 {
                let bytes = [UInt8](data)
                let num = Int(bytes[2]) << 8 | Int(bytes[3])
                if num > 0 { track.discNumber = num }
                if bytes.count >= 6 {
                    let tot = Int(bytes[4]) << 8 | Int(bytes[5])
                    if tot > 0 { track.discTotal = tot }
                }
                return
            }
            if let str = try? await item.load(.stringValue) {
                let (num, tot) = parseSlashPair(str)
                if let num { track.discNumber = num }
                if let tot { track.discTotal = tot }
            }
            return
        }

        guard let str = try? await item.load(.stringValue), !str.isEmpty else {
            if combined.contains("cpil") || combined.contains("compilation"),
               let num = try? await item.load(.numberValue) {
                track.isCompilation = num.boolValue
            }
            return
        }

        if combined.contains("albumartist") || combined.contains("aart") || combined.contains("tpe2") {
            track.albumArtist = str
        } else if combined.contains("artist") || combined.contains("tpe1") || combined.contains("©art") || combined.contains("%a9art") {
            if track.artist == "Unknown Artist" || track.artist.isEmpty { track.artist = str }
        } else if combined.contains("album") || combined.contains("talb") || combined.contains("©alb") || combined.contains("%a9alb") {
            if track.album == "Unknown Album" || track.album.isEmpty { track.album = str }
        } else if combined.contains("title") || combined.contains("tit2") || combined.contains("©nam") || combined.contains("%a9nam") {
            if !combined.contains("sort") { track.title = str }
            else { track.sortTitle = str }
        } else if combined.contains("sorttitle") || combined.contains("sonm") || combined.contains("tsot") {
            track.sortTitle = str
        } else if combined.contains("composer") || combined.contains("tcom") || combined.contains("©wrt") || combined.contains("%a9wrt") {
            track.composer = str
        } else if combined.contains("genre") || combined.contains("tcon") || combined.contains("©gen") || combined.contains("%a9gen") || combined.contains("gnre") {
            track.genre = str
        } else if combined.contains("year") || combined.contains("tyer") || combined.contains("tdrc") || combined.contains("©day") || combined.contains("%a9day") {
            if let y = parseYear(str) { track.year = y }
        } else if combined.contains("lyrics") || combined.contains("uslt") || combined.contains("©lyr") || combined.contains("%a9lyr") {
            track.lyrics = str
        } else if combined.contains("comment") || combined.contains("comm") || combined.contains("©cmt") || combined.contains("%a9cmt") {
            track.comment = str
        } else if combined.contains("cpil") || combined.contains("compilation") {
            track.isCompilation = str == "1" || str.lowercased() == "true"
        } else if combined.contains("replaygain_track_gain") {
            track.replayGainTrackDB = parseReplayGain(str)
        } else if combined.contains("replaygain_album_gain") {
            track.replayGainAlbumDB = parseReplayGain(str)
        }
    }

    // MARK: - FLAC VORBIS_COMMENT + PICTURE Parser

    private static func parseFLACMetadata(url: URL, into track: inout LocalMusicScannedTrack) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return }

        var isLast = false
        while !isLast {
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            let first = header[0]
            isLast = (first & 0x80) != 0
            let blockType = first & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard length >= 0, length < 32_000_000 else { break }

            if blockType == 0 && length >= 18 {
                // STREAMINFO: sampleRate (20 bits at byte 10), channels (3 bits), bps (5 bits), totalSamples (36 bits)
                guard let info = try? handle.read(upToCount: length), info.count >= 18 else { break }
                let sr = (Int(info[10]) << 12) | (Int(info[11]) << 4) | (Int(info[12]) >> 4)
                let ch = ((Int(info[12]) >> 1) & 0x07) + 1
                let bps = (((Int(info[12]) & 0x01) << 4) | (Int(info[13]) >> 4)) + 1
                let totalSamples = (Int64(info[13] & 0x0F) << 32) | (Int64(info[14]) << 24) | (Int64(info[15]) << 16) | (Int64(info[16]) << 8) | Int64(info[17])
                if sr > 0 {
                    track.sampleRate = sr
                    if totalSamples > 0 { track.durationSeconds = Double(totalSamples) / Double(sr) }
                }
                if ch > 0 { track.channels = ch }
                if bps > 0 { track.bitDepth = bps }
                track.codec = "flac"
            } else if blockType == 4 {
                // VORBIS_COMMENT
                guard let payload = try? handle.read(upToCount: length), payload.count == length else { break }
                parseVorbisComments(payload, into: &track)
            } else if blockType == 6 && track.embeddedArtworkData == nil {
                // PICTURE
                guard let payload = try? handle.read(upToCount: length), payload.count == length else { break }
                if let picData = parseFLACPicture(payload) {
                    track.embeddedArtworkData = picData
                }
            } else {
                let offset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: offset + UInt64(length))
            }
        }
    }

    private static func parseVorbisComments(_ data: Data, into track: inout LocalMusicScannedTrack) {
        var pos = 0
        func readUInt32LE() -> Int? {
            guard pos + 4 <= data.count else { return nil }
            let v = Int(data[pos]) | (Int(data[pos + 1]) << 8) | (Int(data[pos + 2]) << 16) | (Int(data[pos + 3]) << 24)
            pos += 4
            return v
        }
        guard let vendorLen = readUInt32LE(), vendorLen >= 0, pos + vendorLen <= data.count else { return }
        pos += vendorLen
        guard let count = readUInt32LE(), count >= 0, count < 5000 else { return }
        for _ in 0..<count {
            guard let len = readUInt32LE(), len >= 0, pos + len <= data.count else { break }
            let commentData = data.subdata(in: pos..<(pos + len))
            pos += len
            guard let line = String(data: commentData, encoding: .utf8),
                  let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].uppercased()
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }
            switch key {
            case "TITLE": track.title = val
            case "TITLESORT": track.sortTitle = val
            case "ARTIST": track.artist = val
            case "ALBUMARTIST", "ALBUM ARTIST": track.albumArtist = val
            case "ALBUM": track.album = val
            case "COMPOSER": track.composer = val
            case "GENRE": track.genre = val
            case "DATE", "YEAR": if let y = parseYear(val) { track.year = y }
            case "TRACKNUMBER":
                let (n, t) = parseSlashPair(val)
                if let n { track.trackNumber = n }
                if let t { track.trackTotal = t }
            case "TRACKTOTAL", "TOTALTRACKS":
                if let t = Int(val), t > 0 { track.trackTotal = t }
            case "DISCNUMBER":
                let (n, t) = parseSlashPair(val)
                if let n { track.discNumber = n }
                if let t { track.discTotal = t }
            case "DISCTOTAL", "TOTALDISCS":
                if let t = Int(val), t > 0 { track.discTotal = t }
            case "COMPILATION":
                track.isCompilation = val == "1" || val.lowercased() == "true"
            case "LYRICS", "UNSYNCEDLYRICS":
                track.lyrics = val
            case "COMMENT", "DESCRIPTION":
                track.comment = val
            case "REPLAYGAIN_TRACK_GAIN":
                track.replayGainTrackDB = parseReplayGain(val)
            case "REPLAYGAIN_ALBUM_GAIN":
                track.replayGainAlbumDB = parseReplayGain(val)
            default:
                break
            }
        }
    }

    private static func parseFLACPicture(_ data: Data) -> Data? {
        var pos = 0
        func readUInt32BE() -> Int? {
            guard pos + 4 <= data.count else { return nil }
            let v = (Int(data[pos]) << 24) | (Int(data[pos + 1]) << 16) | (Int(data[pos + 2]) << 8) | Int(data[pos + 3])
            pos += 4
            return v
        }
        guard readUInt32BE() != nil, // picture type
              let mimeLen = readUInt32BE(), mimeLen >= 0, pos + mimeLen <= data.count else { return nil }
        pos += mimeLen
        guard let descLen = readUInt32BE(), descLen >= 0, pos + descLen <= data.count else { return nil }
        pos += descLen
        guard pos + 16 <= data.count else { return nil }
        pos += 16 // width, height, depth, colors
        guard let picLen = readUInt32BE(), picLen > 0, pos + picLen <= data.count else { return nil }
        return data.subdata(in: pos..<(pos + picLen))
    }

    // MARK: - Parsers

    private static func parseYear(_ raw: String) -> Int? {
        let digits = raw.prefix(4)
        if digits.count == 4, let y = Int(digits), (1900...2100).contains(y) { return y }
        return nil
    }

    private static func parseSlashPair(_ raw: String) -> (Int?, Int?) {
        let parts = raw.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let first = parts.first ?? nil
        let second = parts.count > 1 ? parts[1] : nil
        return (first, second)
    }

    private static func parseReplayGain(_ raw: String) -> Double? {
        let cleaned = raw.lowercased().replacingOccurrences(of: "db", with: "").trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }

    private static func codecName(for subType: FourCharCode) -> String? {
        switch subType {
        case kAudioFormatFLAC: "flac"
        case kAudioFormatMPEGLayer3: "mp3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD: "aac"
        case kAudioFormatAppleLossless: "alac"
        case kAudioFormatLinearPCM: "pcm"
        case kAudioFormatOpus: "opus"
        default: nil
        }
    }
}
