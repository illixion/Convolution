import Foundation

// Exercises PeerWireFraming, Codable round-trips, and JellyfinMusicSession remote mode.
// Compiled by scripts/check-peer-protocol.sh.

@main struct PeerProtocolChecks {
    static func main() {
        // 1. PeerWireFraming: encode, chunked decode, multi-frame, oversize rejection
        let msg1 = PeerWireMessage.request(id: "r1", body: .status)
        let msg2 = PeerWireMessage.response(id: "r1", body: .ok)
        let f1 = try! PeerWireFraming.encode(msg1)
        let f2 = try! PeerWireFraming.encode(msg2)

        var buf = Data()
        // Partial header
        buf.append(f1.prefix(2))
        precondition((try! PeerWireFraming.takeFrame(from: &buf)) == nil)
        // Rest of f1 + first 3 bytes of f2
        buf.append(f1.dropFirst(2))
        buf.append(f2.prefix(3))
        let out1 = try! PeerWireFraming.takeFrame(from: &buf)
        precondition(out1 != nil)
        let dec1 = try! JSONDecoder().decode(PeerWireMessage.self, from: out1!)
        if case .request(let id, .status) = dec1 {
            precondition(id == "r1")
        } else {
            preconditionFailure("Unexpected decoded message 1")
        }
        precondition((try! PeerWireFraming.takeFrame(from: &buf)) == nil)
        buf.append(f2.dropFirst(3))
        let out2 = try! PeerWireFraming.takeFrame(from: &buf)
        precondition(out2 != nil)
        precondition(buf.isEmpty)
        print("PeerWireFraming handles partial and concatenated frames: PASS")

        // Oversize frame rejection
        var oversize = Data([0xFF, 0xFF, 0xFF, 0xFF])
        var threwOversize = false
        do { _ = try PeerWireFraming.takeFrame(from: &oversize) } catch { threwOversize = true }
        precondition(threwOversize)
        print("PeerWireFraming rejects oversized frames: PASS")

        // 2. Mutual trust & address classification on PairedPeer
        var peer = PairedPeer(
            id: "servo-1",
            name: "Servo",
            platform: .macOS,
            apiPort: 8479,
            lanAddresses: [],
            tailscaleAddresses: [],
            otherAddresses: [],
            outboundGrants: [.handoff, .control],
            inboundGrants: [.handoff],
            pairedAt: Date()
        )
        peer.mergeAddresses(["172.20.48.1", "100.103.115.47", "servo.local", "172.20.48.1"])
        precondition(peer.lanAddresses == ["172.20.48.1"])
        precondition(peer.tailscaleAddresses == ["100.103.115.47"])
        precondition(peer.otherAddresses == ["servo.local"])
        precondition(peer.allAddresses == ["172.20.48.1", "100.103.115.47", "servo.local"])
        precondition(peer.canControlRemote == true)
        precondition(peer.allowsInboundControl == false)
        precondition(peer.canHandoffRemote == true)
        print("PairedPeer classifies LAN/Tailscale/host addresses and directional grants: PASS")

        // 3. Reciprocation, Handoff, and Music Command Codable round-trips
        let song = JellyfinMusicItem(Id: "song-1", Name: "Test Track", Type: "Audio", Album: "Album", AlbumArtist: "Artist", RunTimeTicks: 180_000_0000)
        let recip = PeerReciprocation(
            peerID: "mac-1",
            peerName: "MacBook Pro",
            platform: .macOS,
            apiPort: 8479,
            addresses: ["172.20.48.50", "100.64.0.5"],
            token: "test-token",
            grants: [.handoff]
        )
        let reqs: [PeerRequest] = [
            .reciprocate(recip),
            .status,
            .handoff(.libraryItem(id: "movie-42", title: "Blade Runner", positionSeconds: 1234.5)),
            .handoff(.link(url: URL(string: "hypnos://play?url=https://example.com/v.mp4&t=90")!, title: "Clip", positionSeconds: 90)),
            .handoff(.music(queue: [song], currentIndex: 0, positionSeconds: 42, isPlaying: true)),
            .music(.play(tracks: [song], startIndex: 0, startPosition: 12.5)),
            .music(.setVolume(0.75)),
            .subscribeMusic,
            .unsubscribeMusic,
            .video(.play), .video(.pause), .video(.toggle), .video(.seek(seconds: 200)),
            .video(.skip(seconds: -10)), .video(.stop),
            .youTubeSession, .youTubeSessionForget,
            .youTubeSessionSend(PeerAccountSession(cookies: [.init(name: "SAPISID", value: "v", domain: ".youtube.com", path: "/", expires: Date().addingTimeInterval(3600), isSecure: true, isHTTPOnly: false, sameSite: nil)])),
        ]
        for req in reqs {
            let data = try! PeerWireFraming.encode(PeerWireMessage.request(id: "x", body: req))
            var b = data
            let raw = try! PeerWireFraming.takeFrame(from: &b)!
            _ = try! JSONDecoder().decode(PeerWireMessage.self, from: raw)
        }
        print("PeerRequest reciprocate/handoff/music frames round-trip: PASS")

        let snap = PeerMusicSnapshot(
            queue: [song],
            currentIndex: 0,
            isPlaying: true,
            isMuted: false,
            volume: 0.8,
            currentTime: 30,
            duration: 180,
            isShuffled: false,
            repeatMode: .all,
            autoplayEnabled: true,
            error: nil,
            sampledAt: Date()
        )
        let status = PeerPlaybackStatus(
            peerID: "avp-1",
            peerName: "Apple Vision Pro",
            platform: .visionOS,
            activeHandoff: .music(queue: [song], currentIndex: 0, positionSeconds: 30, isPlaying: true),
            music: snap,
            updatedAt: Date()
        )
        let statusData = try! JSONEncoder().encode(PeerWireMessage.response(id: "s1", body: .status(status)))
        let decodedStatus = try! JSONDecoder().decode(PeerWireMessage.self, from: statusData)
        if case .response(_, .status(let s)) = decodedStatus {
            precondition(s.peerID == "avp-1")
            precondition(s.music?.current?.Name == "Test Track")
            precondition(s.activeHandoff?.title == "Test Track")
        } else {
            preconditionFailure("Unexpected status decode")
        }
        print("PeerPlaybackStatus and PeerMusicSnapshot round-trip: PASS")

        // 4. Video control: a status carries the video playing, and an older peer's status (no `video`
        //    key) still decodes.
        let sampled = Date(timeIntervalSinceNow: -4)
        let video = PeerVideoSnapshot(title: "Episode", subtitle: "Show", positionSeconds: 100, durationSeconds: 600,
                                      isPaused: false, sampledAt: sampled)
        precondition(abs(video.position(at: sampled.addingTimeInterval(4)) - 104) < 0.001)
        var paused = video
        paused.isPaused = true
        precondition(paused.position(at: Date()) == 100)
        var nearEnd = video
        nearEnd.positionSeconds = 598
        precondition(nearEnd.position(at: sampled.addingTimeInterval(10)) == 600)
        var withVideo = status
        withVideo.video = video
        let videoData = try! JSONEncoder().encode(withVideo)
        let decodedVideo = try! JSONDecoder().decode(PeerPlaybackStatus.self, from: videoData)
        precondition(decodedVideo.video?.title == "Episode" && decodedVideo.video?.durationSeconds == 600)
        var legacy = try! JSONSerialization.jsonObject(with: videoData) as! [String: Any]
        legacy.removeValue(forKey: "video")
        let legacyStatus = try! JSONDecoder().decode(PeerPlaybackStatus.self,
                                                     from: try! JSONSerialization.data(withJSONObject: legacy))
        precondition(legacyStatus.video == nil)
        print("PeerVideoSnapshot extrapolates the playhead and statuses decode with or without it: PASS")

        // 5. A handoff and the status it is checked against after a timed-out send.
        let sent = PeerHandoffPayload.libraryItem(id: "ep-1", title: "Episode", positionSeconds: 12)
        precondition(sent.sameTitle(as: .libraryItem(id: "ep-1", title: "Other", positionSeconds: 400)))
        precondition(!sent.sameTitle(as: .libraryItem(id: "ep-2", title: "Episode", positionSeconds: 12)))
        let link = PeerHandoffPayload.link(url: URL(string: "hypnos://play?url=x&t=5")!, title: "Clip", positionSeconds: 5)
        precondition(link.sameTitle(as: .link(url: URL(string: "hypnos://play?url=x&t=50")!, title: "Clip", positionSeconds: 50)))
        precondition(!link.sameTitle(as: .link(url: URL(string: "hypnos://play?url=y&t=5")!, title: "Clip", positionSeconds: 5)))
        precondition(sent.kindName == "libraryItem" && link.kindName == "link")
        print("Handoff payloads match by title, whatever the position: PASS")
    }
}
