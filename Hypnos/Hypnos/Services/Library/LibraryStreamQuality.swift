@_exported import RAVEUI
// Streaming quality, the sound rules and stall bookkeeping live in RAVEMediaCore, exported by RAVEUI.

extension LibrarySourcePicture {
    /// The picture class a server may send at `level` when smaller than the
    /// file's: it shrinks by its own bitrate table whatever size is asked for
    /// (as an H.264 encode, the smaller of the two it makes). Nil when the
    /// picture keeps its class.
    func shrunkLabel(at level: LibraryStreamQuality?) -> String? {
        guard let level, let cap = level.videoBitrate, level.caps(sourceBitrate: videoBitrate ?? bitrate),
              let width, let height, width > 0, height > 0 else { return nil }
        let sent = LibraryServerPicture.size(width: width, height: height, videoBitrate: cap, codec: "h264",
                                             frameRate: frameRate ?? 0)
        guard sent.width < width else { return nil }
        let picture = LibraryStreamQuality.pictureClass(width: sent.width, height: sent.height)
        let label = picture == 2160 ? "4K" : "\(picture)p"
        return label == classLabel ? nil : label
    }
}
