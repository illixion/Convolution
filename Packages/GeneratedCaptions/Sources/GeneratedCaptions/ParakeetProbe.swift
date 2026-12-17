import Darwin
import Foundation
#if !os(macOS)
import os
#endif

/// Measures what the speech model alone costs, with no player, remux or window around it.
///
/// On 2026-12-16 an Apple TV 4K ran at ~1.6 GB with AI captions on (limit 2.1 GB) and was ended for
/// memory, while the same package on a Mac holds the model in ~40 MB. This loads the model the way a
/// caption run does, feeds it synthetic audio, and reports the footprint after each step, so the model's
/// share can be told apart from the rest of the app's. Debug use only (`captionsMemoryProbe`).
public enum RAVEParakeetProbe {
    public static func run(passes: Int = 6, reloads: Int = 1, units: String? = nil) async throws -> [String] {
        var lines: [String] = []
        let key = "captions.computeUnits"
        let saved = UserDefaults.standard.string(forKey: key)
        if let units, !units.isEmpty { UserDefaults.standard.set(units, forKey: key) }
        defer { UserDefaults.standard.set(saved, forKey: key) }
        lines.append("compute units: \(ParakeetRecognizer.computeUnits().1)")
        let began = Date()
        func note(_ step: String) { lines.append("\(step): footprint \(footprintMB()) MB\(availableText()), t=\(String(format: "%.1f", Date().timeIntervalSince(began))) s") }
        note("start")
        guard let plan = ParakeetPlan.plan(for: Locale(identifier: "en_US")) else { return ["no Parakeet plan for en_US"] }
        for round in 1...max(1, reloads) {
            let recognizer = try await ParakeetRecognizer.load(plan) { _, _ in }
            note("round \(round) after load")
            var time = 0.0
            var done = 0
            var seed: UInt64 = 0x9E3779B97F4A7C15
            while done < passes {
                // Noise shaped in bursts, one second at a time: enough to run the encoder at its normal size.
                let chunk = (0..<16_000).map { index -> Float in
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let noise = Float(Int64(bitPattern: seed >> 11) % 2000) / 20_000
                    return noise * (0.4 + 0.6 * sin(Float(index) / 400))
                }
                if try await recognizer.append(chunk, at: time) != nil { done += 1; note("round \(round) pass \(done)") }
                time += 1
            }
            await recognizer.cancel()
            note("round \(round) before release")
        }
        try? await Task.sleep(for: .seconds(2))
        note("after release")
        return lines
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    private static func availableText() -> String {
        #if os(macOS)
        ""
        #else
        ", available \(os_proc_available_memory() / 1_048_576) MB"
        #endif
    }
}
