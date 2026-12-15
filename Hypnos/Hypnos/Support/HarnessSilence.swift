/*
 Hypnos - silent harness runs

 A harness that plays video in a simulator must not be heard through the Mac's
 speakers. `HYPNOS_SILENT=1` in the launch environment
 (`SIMCTL_CHILD_HYPNOS_SILENT=1 xcrun simctl launch …`) starts every video
 player muted, Library titles included. DEBUG builds only; a shipped build
 ignores it.
 */

import Foundation

enum HarnessSilence {
    static let active: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["HYPNOS_SILENT"] == "1"
        #else
        false
        #endif
    }()
}
