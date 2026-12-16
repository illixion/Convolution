import DebugTrace
import Darwin
import Foundation
import os

/// A memory timeline that survives the app being killed for memory.
///
/// A jetsam kill leaves no crash report, and the in-memory log buffer dies with the
/// process, so an Apple TV kill used to leave nothing to read (2026-12-16: the app was
/// ended at its 2.1 GB limit and the run's logs were gone). DebugTrace's breadcrumbs are
/// the one thing a relaunch keeps (`breadcrumbs.previous.jsonl`, in every trace), so this
/// writes the footprint and the headroom into them on a slow timer, and `note` adds the
/// events around it (memory pressure, caption restarts). After a kill, read the last
/// `memory` lines of the previous run's breadcrumbs: the climb and what happened on it.
enum MemoryLedger {
    /// Slow while the app is small, quicker once it is big enough to be at risk.
    private static let quietInterval: Duration = .seconds(60)
    private static let busyInterval: Duration = .seconds(10)
    private static let busyFootprint: UInt64 = 600 * 1_048_576

    private static let started = OSAllocatedUnfairLock(initialState: false)

    static func start() {
        guard started.withLock({ let was = $0; $0 = true; return !was }) else { return }
        Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let footprint = record("memory")
                try? await Task.sleep(for: footprint > busyFootprint ? busyInterval : quietInterval)
            }
        }
    }

    /// An event worth finding next to the numbers (a pressure alert, a restart).
    static func note(_ event: String) { record(event) }

    @discardableResult
    private static func record(_ event: String) -> UInt64 {
        let footprint = currentFootprint()
        var detail = "footprint \(footprint / 1_048_576) MB"
        #if !os(macOS)
        detail += ", available \(os_proc_available_memory() / 1_048_576) MB"
        #endif
        DebugTrace.breadcrumbs.mark(event, detail)
        return footprint
    }

    private static func currentFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }
}
