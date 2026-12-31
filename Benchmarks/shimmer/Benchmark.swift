import AppKit
import SwiftUI

@MainActor
enum Probe {
    static var counts = [Int]()

    static func tick(_ seed: Int) {
        counts[seed] += 1
    }
}

private struct Rows: View {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(idType: Int.self)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                ForEach(0..<count, id: \.self) { seed in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Row \(seed)").font(.system(size: 32, weight: .semibold))
                        TranslationShimmer(font: .title3, seed: seed)
                            .opacity(0.55)
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .scrollPosition($position)
        .frame(width: 420, height: 600)
        .task {
            let top = await sample("top")
            position.scrollTo(edge: .bottom)
            let bottom = await sample("bottom")
            position.scrollTo(edge: .top)
            let back = await sample("return")
            if reduceMotion {
                precondition(top.isEmpty && bottom.isEmpty && back.isEmpty)
            } else {
                precondition(top.first == 0 && bottom.last == count - 1 && back == top)
                // The default workloads span many screens. Historical revisions may tick every row.
                if count >= 40 && ProcessInfo.processInfo.environment["REV"] == nil {
                    precondition(Set(top).isDisjoint(with: bottom))
                }
            }
            exit(0)
        }
    }

    private func sample(_ label: String) async -> [Int] {
        try? await Task.sleep(for: .seconds(1))
        Probe.counts = Array(repeating: 0, count: count)
        let start = ContinuousClock.now
        let cpu = clock()
        try? await Task.sleep(for: .seconds(2))
        let cpuSeconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        let elapsed = (ContinuousClock.now - start) / .seconds(1)
        let active = Probe.counts.indices.filter { Probe.counts[$0] > 1 }
        let total = Probe.counts.reduce(0, +)
        print("\(count) \(label) active=\(active.count) first=\(active.first ?? -1) last=\(active.last ?? -1)",
              String(format: "wall=%.3fs CPU=%.3fs updates/s=%.1f peak/row/s=%.1f",
                     elapsed, cpuSeconds, Double(total) / elapsed, Double(Probe.counts.max()!) / elapsed))
        fflush(stdout)
        return active
    }
}

@main
enum Benchmark {
    @MainActor static func main() {
        guard let count = Int(CommandLine.arguments[1]), count > 0 else { exit(2) }
        Probe.counts = Array(repeating: 0, count: count)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentViewController: NSHostingController(rootView: Rows(count: count)))
        window.center()
        window.orderFrontRegardless()
        withExtendedLifetime(window) { app.run() }
    }
}
