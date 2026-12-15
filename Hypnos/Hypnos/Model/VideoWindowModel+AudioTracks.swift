/*
 Hypnos - Video Window: the Audio menu

 A video with more than one audio track (an MKV's languages, a commentary,
 an MP4 or HLS master with several) offers them in the control strip's
 Audio menu. They come from one of two places:

 - the player: the item's audible media-selection options (a file played
   directly, the on-device remux's renditions, YouTube's master), switched
   in place;
 - the server, for a Library title Jellyfin remuxes or transcodes: that
   stream carries the one audio stream `AudioStreamIndex` asked for, so a
   pick asks for a new stream at the playhead, as a quality change does,
   and is kept through later quality changes.

 The stereo players (AI 3D, live 3D) lend their AVPlayer
 (`noteStereoAudioPlayer`), so their tracks are offered the same way. tvOS
 has AVKit's own menu.

 A remux's Stable Audio copies ("English (Stable)", `StableAudioSetting`)
 are not listed: each is paired with its track by name, and the volume
 popover's switch picks between the two (`setStableAudio`). Picking a track
 here plays its copy while the switch is on.
 */

import AVFoundation
import CoreMedia
import DebugTrace
import Foundation
import MatroskaRemux
import RAVEFilm
import RAVEMedia

/// One entry of the Audio menu.
struct VideoAudioTrack: Identifiable, Hashable {
    enum ID: Hashable {
        /// The player's audible option at this position.
        case player(Int)
        /// The Library file's audio stream with this index.
        case server(Int)
        /// The plugin's object-audio track with this stream index, playing
        /// through the film engine beside the picture (`+ObjectAudio`).
        case objects(Int)
    }

    let id: ID
    let title: String
}

extension VideoWindowModel {
    /// Lists the tracks again: the player or the stream changed.
    func refreshAudioTracks() {
        audioTracksTask?.cancel()
        readPlayingAudio()
        if objectAudioActive {
            // What is heard is the objects; the player's own sound is silent.
            let film = objectAudioPlayer
            film.stableAudioEnabled = stableAudioOn
            let tracks = film.audioTracks.map { VideoAudioTrack(id: .objects($0.index), title: $0.title) }
            stableAudioPairs = [:]
            setAudioTracks(tracks.count > 1 ? tracks : [], selected: film.audioStream.map { .objects($0) })
            return
        }
        AudioEQ.shared.stableAudioEnabled = stableAudioOn
        let player = audioPlayer
        let itemId = libraryItemId
        // What plays, not what the window was opened with: the server's
        // transcode stands in for the original file once WebKit can't
        // decode it or AI 3D needs AVFoundation, and it carries one track.
        let stream = activeStreamURL
        audioTracksTask = Task { [weak self] in
            // The server's tracks, when what plays carries only one of them.
            if let itemId, JellyfinLibrary.isServerStream(stream), let library = LibraryService.current() {
                let tracks: [LibraryAudioTrack]
                if let known = self?.libraryAudioTracks, known.itemId == itemId {
                    tracks = known.tracks
                } else {
                    tracks = await library.audioTracks(itemId: itemId)
                    self?.libraryAudioTracks = (itemId, tracks)
                }
                guard !Task.isCancelled, let self, self.libraryItemId == itemId else { return }
                if tracks.count > 1 {
                    let playing = JellyfinLibrary.audioStreamIndex(ofStream: self.activeStreamURL)
                        ?? tracks.first(where: \.isDefault)?.index ?? tracks.first?.index
                    self.audioTracks = tracks.map { VideoAudioTrack(id: .server($0.index), title: $0.menuTitle) }
                    self.selectedAudioTrack = playing.map { .server($0) }
                    self.stableAudioPairs = [:]
                    if let item = player?.currentItem { AudioEQ.shared.setStableAudioBypass(false, for: item) }
                    return
                }
            }
            // The player's own options. The item settles its selection
            // after they load (AVFoundation picks by the preferred
            // languages, so a remux whose default is Japanese plays
            // English), and the viewer can change it elsewhere (AVKit's
            // menu on the Mac), so the checkmark follows each change. Only
            // a weak reference waits: a scene the system drops never runs
            // `cleanup`.
            guard let listed = await self?.listPlayerAudioTracks(player) else { return }
            let (item, group, rawNames, titles) = listed
            for await _ in NotificationCenter.default.notifications(
                named: AVPlayerItem.mediaSelectionDidChangeNotification, object: item) {
                guard !Task.isCancelled, let self, self.audioPlayer === player, player?.currentItem === item else { return }
                self.followAudioSelection(item: item, group: group, rawNames: rawNames, titles: titles)
            }
        }
    }

    /// Reads what the item's audio decodes to once it has tracks (an HLS item's appear as it loads),
    /// so the info panel can say "5.1" only when the player really decodes six channels.
    func readPlayingAudio() {
        playingAudioTask?.cancel()
        guard !objectAudioActive, let item = audioPlayer?.currentItem else {
            notePlayingAudio(nil)
            return
        }
        notePlayingAudio(nil)
        playingAudioTask = Task { [weak self, weak item] in
            for _ in 0..<60 {
                guard !Task.isCancelled, let item else { return }
                if item.status == .failed { break }
                if let audio = await Self.decodedAudio(of: item) {
                    self?.notePlayingAudio(audio)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// The item's audio track as decoded, the one with the most channels when it has several.
    private static func decodedAudio(of item: AVPlayerItem) async -> PlayingAudio? {
        var best: PlayingAudio?
        for itemTrack in item.tracks {
            guard let track = itemTrack.assetTrack, track.mediaType == .audio,
                  let descriptions = try? await track.load(.formatDescriptions) else { continue }
            for description in descriptions {
                guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      basic.mChannelsPerFrame > 0 else { continue }
                let audio = PlayingAudio(channels: Int(basic.mChannelsPerFrame),
                                         codec: PlayingAudio.codecName(CMFormatDescriptionGetMediaSubType(description)),
                                         sampleRate: basic.mSampleRate)
                if audio.channels > (best?.channels ?? 0) { best = audio }
            }
        }
        return best
    }

    /// Lists `player`'s audible options as the menu; returns its item and
    /// group when the menu has entries whose checkmark must follow the
    /// item's selection.
    private func listPlayerAudioTracks(_ player: AVPlayer?) async -> (AVPlayerItem, AVMediaSelectionGroup, [String?], [String])? {
        guard let item = player?.currentItem else {
            if !Task.isCancelled {
                stableAudioPairs = [:]
                setAudioTracks([], selected: nil)
            }
            return nil
        }
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              !Task.isCancelled, audioPlayer === player
        else {
            if !Task.isCancelled {
                stableAudioPairs = [:]
                setAudioTracks([], selected: nil)
                AudioEQ.shared.setStableAudioBypass(false, for: item)
            }
            return nil
        }
        let options = group.options
        var rawNames: [String?] = []
        var titles: [String] = []
        for (number, option) in options.enumerated() {
            let rawName = await Self.rawTitle(of: option)
            rawNames.append(rawName)
            titles.append(Self.title(of: option, number: number + 1, rawName: rawName))
        }
        guard !Task.isCancelled, audioPlayer === player else { return nil }
        let pairs = Self.stablePairs(rawNames: rawNames, titles: titles)
        let copies = Set(pairs.values)
        let suffix = AudioRendition.stableSuffix
        let tracks = options.indices.filter { idx in
            !copies.contains(idx)
                && rawNames[idx]?.hasSuffix(suffix) != true
                && !titles[idx].hasSuffix(suffix)
        }.map { VideoAudioTrack(id: .player($0), title: titles[$0]) }
        stableAudioPairs = pairs
        setAudioTracks(tracks.count > 1 ? tracks : [], selected: nil)
        followAudioSelection(item: item, group: group, rawNames: rawNames, titles: titles)
        return tracks.count > 1 || !pairs.isEmpty ? (item, group, rawNames, titles) : nil
    }

    /// Checks the menu's row for what `item` now plays, after playing the
    /// Stable Audio copy (or preferred surround track), or the base track,
    /// the switch asks for.
    private func followAudioSelection(item: AVPlayerItem, group: AVMediaSelectionGroup,
                                      rawNames: [String?], titles: [String]) {
        let options = group.options
        var selected = item.currentMediaSelection.selectedMediaOption(in: group)
            .flatMap { options.firstIndex(of: $0) }
        if stableAudioOn, let playing = selected, preStableAudioTrackIndex == nil,
           let surround = preferredSurroundOption(for: playing, options: options, rawNames: rawNames, titles: titles) {
            preStableAudioTrackIndex = playing
            let target = stableAudioPairs[surround] ?? surround
            if target != playing {
                item.select(options[target], in: group)
                AppLogger.videoWindow.info("Stable Audio: switched to surround option \(target + 1, privacy: .public) of \(options.count, privacy: .public)")
                selected = target
            }
        } else if let playing = selected, let wanted = stableAudioCounterpart(of: playing), wanted != playing {
            // The switch decides between a track and its copy, whichever the
            // player started on or chose since.
            item.select(options[wanted], in: group)
            AppLogger.videoWindow.info("Stable Audio \(self.stableAudioOn ? "on" : "off", privacy: .public): switched to option \(wanted + 1, privacy: .public) of \(options.count, privacy: .public)")
            selected = wanted
        }
        let playingStableCopy = selected.map { idx in
            stableAudioPairs.values.contains(idx) || rawNames[idx]?.hasSuffix(AudioRendition.stableSuffix) == true
        } ?? false
        AudioEQ.shared.setStableAudioBypass(playingStableCopy, for: item)
        guard !audioTracks.isEmpty else { return }
        let shown = selected.map { playing in stableAudioPairs.first { $0.value == playing }?.key ?? playing }
        setAudioTracks(audioTracks, selected: shown.map { .player($0) })
    }

    /// The player whose audio options are offered: the native renderer's,
    /// else the stereo engine's.
    var audioPlayer: AVPlayer? { nativePlayer ?? stereoAudioPlayer }

    /// Stable Audio stands as its own feature on every native, stereo, and
    /// object-audio player (including mono/stereo streams via real-time
    /// dynamics compression); only WebKit cannot be processed.
    var offersStableAudio: Bool {
        objectAudioActive || showsStereoPicture || playbackRenderer == .nativeMetal
    }

    /// Each track's position paired with its Stable Audio copy's, by raw HLS
    /// `NAME` first (`AudioRendition.stableSuffix`), falling back to display
    /// titles when raw names are absent.
    static func stablePairs(rawNames: [String?], titles: [String]) -> [Int: Int] {
        let suffix = AudioRendition.stableSuffix
        var pairs: [Int: Int] = [:]
        var pairedCopies = Set<Int>()
        for (copy, raw) in rawNames.enumerated() {
            guard let raw, raw.hasSuffix(suffix) else { continue }
            let base = String(raw.dropLast(suffix.count))
            if let track = rawNames.indices.first(where: { $0 != copy && rawNames[$0] == base && pairs[$0] == nil }) {
                pairs[track] = copy
                pairedCopies.insert(copy)
            }
        }
        for (copy, title) in titles.enumerated() where !pairedCopies.contains(copy) && title.hasSuffix(suffix) {
            let name = String(title.dropLast(suffix.count))
            if let track = titles.indices.first(where: { $0 != copy && titles[$0] == name && pairs[$0] == nil }) {
                pairs[track] = copy
            }
        }
        return pairs
    }

    /// Returns a surround option in the same language as `option` if `option`
    /// itself is not surround, preferring one with a pre-levelled `(Stable)` copy.
    private func preferredSurroundOption(for option: Int, options: [AVMediaSelectionOption],
                                         rawNames: [String?], titles: [String]) -> Int? {
        guard options.indices.contains(option) else { return nil }
        let baseIndex = stableAudioPairs.first { $0.value == option }?.key ?? option
        let renditions = MatroskaRemuxService.shared.session(playing: activeStreamURL)?.audioRenditions
        func isSurround(_ idx: Int) -> Bool {
            if let renditions, let raw = rawNames[idx],
               let r = renditions.first(where: { $0.name == raw }) {
                return r.channels >= 6
            }
            let text = (rawNames[idx] ?? titles[idx]).lowercased()
            return text.contains("5.1") || text.contains("7.1") || text.contains("surround")
                || text.contains("6ch") || text.contains("8ch") || text.contains("atmos")
        }
        if isSurround(baseIndex) { return nil }
        let lang = options[baseIndex].extendedLanguageTag?.lowercased()
            ?? options[baseIndex].locale?.language.languageCode?.identifier.lowercased()
        let candidates = options.indices.filter { idx in
            guard idx != baseIndex, !stableAudioPairs.values.contains(idx),
                  rawNames[idx]?.hasSuffix(AudioRendition.stableSuffix) != true,
                  isSurround(idx) else { return false }
            guard let lang else { return true }
            let candLang = options[idx].extendedLanguageTag?.lowercased()
                ?? options[idx].locale?.language.languageCode?.identifier.lowercased()
            return candLang == nil || candLang == lang
        }
        return candidates.first { stableAudioPairs[$0] != nil } ?? candidates.first
    }

    /// The option that should play instead of `option` with the switch as
    /// it is, if not `option` itself.
    func stableAudioCounterpart(of option: Int) -> Int? {
        if stableAudioOn { return stableAudioPairs[option] }
        return stableAudioPairs.first { $0.value == option }?.key
    }

    /// The volume popover's switch: turns Stable Audio on or off across every
    /// player, preferring a surround track (and its `(Stable)` copy when
    /// present) and otherwise applying real-time dynamics compression.
    func setStableAudio(_ on: Bool) {
        stableAudioOn = on
        if on, StableAudioSetting.useML, let model = SpeechEnhancementModelManager.compiledModelURL() {
            SpeechSeparatorPool.shared.prewarm(model)
        }
        StableAudioSetting.isOn = on
        AudioEQ.shared.stableAudioEnabled = on
        objectAudioPlayer.stableAudioEnabled = on
        guard !objectAudioActive, let item = audioPlayer?.currentItem else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else {
                AudioEQ.shared.setStableAudioBypass(false, for: item)
                await AudioEQ.shared.refreshAttachment(for: item, player: audioPlayer)
                return
            }
            let options = group.options
            var rawNames: [String?] = []
            var titles: [String] = []
            for (number, opt) in options.enumerated() {
                let raw = await Self.rawTitle(of: opt)
                rawNames.append(raw)
                titles.append(Self.title(of: opt, number: number + 1, rawName: raw))
            }
            guard !Task.isCancelled, audioPlayer?.currentItem === item else { return }
            let playing = item.currentMediaSelection.selectedMediaOption(in: group)
                .flatMap { options.firstIndex(of: $0) }
            if on {
                guard let playing else {
                    AudioEQ.shared.setStableAudioBypass(false, for: item)
                    return
                }
                var target = playing
                if let surround = preferredSurroundOption(for: playing, options: options, rawNames: rawNames, titles: titles) {
                    preStableAudioTrackIndex = stableAudioPairs.first { $0.value == playing }?.key ?? playing
                    target = surround
                }
                let finalOption = stableAudioPairs[target] ?? target
                if finalOption != playing {
                    item.select(options[finalOption], in: group)
                    AppLogger.videoWindow.info("Stable Audio on: option \(finalOption + 1, privacy: .public) of \(options.count, privacy: .public)")
                }
                let isPrelevelled = stableAudioPairs[target] != nil
                    || rawNames[finalOption]?.hasSuffix(AudioRendition.stableSuffix) == true
                // A copy the remux still has to make with the speech model: wait for its next segment.
                if finalOption != playing, isPrelevelled, StableAudioSetting.useML,
                   SpeechEnhancementModelManager.compiledModelURL() != nil {
                    stableAudioSwitchMark = StableAudioActivity.shared.segmentsReady
                }
                AudioEQ.shared.setStableAudioBypass(isPrelevelled, for: item)
                await AudioEQ.shared.refreshAttachment(for: item, player: audioPlayer)
                watchStableAudioPreparation()
            } else {
                stableAudioSwitchMark = nil
                watchStableAudioPreparation()
                AudioEQ.shared.setStableAudioBypass(false, for: item)
                let restore = preStableAudioTrackIndex
                preStableAudioTrackIndex = nil
                if let playing {
                    let base = stableAudioPairs.first { $0.value == playing }?.key ?? playing
                    let target = (restore.flatMap { options.indices.contains($0) ? $0 : nil }) ?? base
                    if target != playing {
                        item.select(options[target], in: group)
                        AppLogger.videoWindow.info("Stable Audio off: option \(target + 1, privacy: .public) of \(options.count, privacy: .public)")
                    }
                }
                await AudioEQ.shared.refreshAttachment(for: item, player: audioPlayer)
            }
        }
    }

    // MARK: - Stable Audio getting ready

    /// What the badge in the picture's corner says while Stable Audio is on and not heard yet.
    var stableAudioActivity: SubtitleActivity? {
        guard stableAudioOn, !objectAudioActive else { return nil }
        if StableAudioActivity.shared.modelLoading {
            return SubtitleActivity(title: String(localized: "Loading the speech model for Stable Audio…",
                                                  comment: "Badge in the picture's corner while the AI speech model loads"))
        }
        if stableAudioPreparing {
            return SubtitleActivity(title: String(localized: "Preparing Stable Audio…",
                                                  comment: "Badge in the picture's corner until Stable Audio is heard"))
        }
        return nil
    }

    /// Follows the switch until Stable Audio is what plays (or 90 s), for `stableAudioPreparing`.
    func watchStableAudioPreparation() {
        stableAudioWatchTask?.cancel()
        guard stableAudioOn else {
            stableAudioPreparing = false
            return
        }
        stableAudioWatchTask = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(90)
            // The selection and the EQ's attachment settle first.
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard let self else { return }
                let waiting = self.isWaitingForStableAudio
                if waiting != self.stableAudioPreparing {
                    if !waiting, self.stableAudioSwitchMark != nil {
                        // The segment is made; the player switches to it a moment later.
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        self.stableAudioSwitchMark = nil
                    }
                    self.stableAudioPreparing = waiting
                }
                if !waiting { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.stableAudioSwitchMark = nil
            self?.stableAudioPreparing = false
        }
    }

    private var isWaitingForStableAudio: Bool {
        guard stableAudioOn, let item = audioPlayer?.currentItem else { return false }
        // A remux's copy: until the remux has levelled a segment since the switch.
        if let mark = stableAudioSwitchMark { return StableAudioActivity.shared.segmentsReady <= mark }
        // The EQ stream (an HLS stream, or a file with AI speech separation): until its sound plays.
        guard StableAudioSetting.useML, let stream = AudioEQ.shared.streamPlayback(for: item) else { return false }
        return !stream.isSounding && stream.failure == nil
    }

    private func setAudioTracks(_ tracks: [VideoAudioTrack], selected: VideoAudioTrack.ID?) {
        if audioTracks != tracks { audioTracks = tracks }
        if selectedAudioTrack != selected { selectedAudioTrack = selected }
    }

    /// The viewer picked `track` from the Audio menu.
    func selectAudioTrack(_ track: VideoAudioTrack) {
        guard track.id != selectedAudioTrack else { return }
        preStableAudioTrackIndex = nil
        switch track.id {
        case .player(let number):
            guard let item = audioPlayer?.currentItem else { return }
            selectedAudioTrack = track.id
            // With Stable Audio on, the track's copy plays when it has one.
            let hasCopy = stableAudioPairs[number] != nil
            let option = stableAudioOn ? stableAudioPairs[number] ?? number : number
            AudioEQ.shared.setStableAudioBypass(stableAudioOn && hasCopy, for: item)
            Task {
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
                      group.options.indices.contains(option) else { return }
                item.select(group.options[option], in: group)
                AppLogger.videoWindow.info("Audio track \(number + 1, privacy: .public) of \(group.options.count, privacy: .public) chosen")
            }
        case .server(let index):
            guard let itemId = libraryItemId else { return }
            selectedAudioTrack = track.id
            libraryAudioStreamIndex = (itemId, index)
            AppLogger.videoWindow.info("Library audio stream \(index, privacy: .public) chosen")
            switchStream(to: streamLevel, reason: "audio track")
        case .objects(let index):
            selectedAudioTrack = track.id
            AppLogger.videoWindow.info("Object audio track \(index, privacy: .public) chosen")
            Task { await objectAudioPlayer.selectAudioTrack(index) }
        }
    }

    /// The audio stream picked for this Library title, if one was.
    func chosenLibraryAudioStream(itemId: String) -> Int? {
        guard let chosen = libraryAudioStreamIndex, chosen.itemId == itemId else { return nil }
        return chosen.index
    }

    static func rawTitle(of option: AVMediaSelectionOption) async -> String? {
        let titleItem = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle)
            .first
        return try? await titleItem?.load(.stringValue)
    }

    /// "English", "Commentary", "English, Commentary", "Track 2": the
    /// option's language and its own name, when it has them. AVFoundation's
    /// display name says "Unknown language" for an option without one.
    static func title(of option: AVMediaSelectionOption, number: Int, rawName: String? = nil) -> String {
        let language = option.locale != nil || option.extendedLanguageTag != nil ? option.displayName : nil
        // A name that already starts with the language ("English (Stable)")
        // stands alone.
        if let language, let name = rawName, !language.isEmpty, name.hasPrefix(language) { return name }
        let named = [language, rawName == language ? nil : rawName].compactMap { $0 }.filter { !$0.isEmpty }
        return named.isEmpty ? String(localized: "Track \(number)", comment: "An audio track with no name or language") : named.joined(separator: ", ")
    }
}
