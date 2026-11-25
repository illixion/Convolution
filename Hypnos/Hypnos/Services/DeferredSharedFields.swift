import Foundation
import RAVEMedia

/// A Smooth Motion field provider that exists before its fields do.
///
/// A film whose analysis is made while it plays (a Blu-ray's live pieces) gets
/// its provider from the coordinator a moment after the picture starts. The
/// picture interpolates only when it has a provider, so handing it one late
/// flipped the 3D picture from plain to interpolating and restarted it (and
/// its first decode with it). This one is handed over at the start: it says
/// "no fields here" until its `target` arrives and forwards to it afterwards,
/// so the picture plays at once and picks Smooth Motion up as pieces come.
final class DeferredSharedFields: SharedFieldProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _target: AnalysisTrackFieldProvider?

    var target: AnalysisTrackFieldProvider? {
        get { lock.withLock { _target } }
        set { lock.withLock { _target = newValue } }
    }

    func fields(from start: Double, to end: Double) -> SharedFields? {
        target?.fields(from: start, to: end)
    }

    var frameRate: Double? { target?.frameRate }
}
