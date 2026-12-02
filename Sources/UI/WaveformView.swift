import SwiftUI

// Holds the waveforms of the listed tracks and runs the "Analyze waveforms" job.
@MainActor
final class WaveformBank: ObservableObject {
    static let shared = WaveformBank()
    @Published private(set) var waves: [URL: Waveform] = [:]
    @Published private(set) var progress: (done: Int, total: Int)?
    private var job: Task<Void, Never>?

    var analyzing: Bool { progress != nil }
    func wave(_ url: URL) -> Waveform? { waves[url] }
    func missing(in urls: [URL]) -> [URL] { urls.filter { waves[$0] == nil } }

    /// Loads saved waveforms for these files (fast: small files, no decoding).
    func loadSaved(_ urls: [URL]) {
        Task.detached(priority: .utility) {
            var found: [URL: Waveform] = [:]
            for u in urls { if let w = WaveformStore.load(u) { found[u] = w } }
            let result = found
            await MainActor.run { self.waves = result }
        }
    }

    /// Analyses the ones without a waveform, a few at a time at low priority, so the Mac stays responsive.
    func analyze(_ urls: [URL]) {
        guard !analyzing else { return }
        let todo = missing(in: urls)
        guard !todo.isEmpty else { return }
        progress = (0, todo.count)
        job = Task {
            let width = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
            var done = 0
            await withTaskGroup(of: (URL, Waveform?).self) { group in
                var next = 0
                func add() {
                    guard next < todo.count else { return }
                    let u = todo[next]; next += 1
                    group.addTask(priority: .utility) {
                        let w = WaveformAnalyzer.analyze(u)
                        if let w { WaveformStore.save(w, for: u) }
                        return (u, w)
                    }
                }
                for _ in 0..<width { add() }
                var batch: [URL: Waveform] = [:]
                while let (u, w) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let w { batch[u] = w }
                    done += 1
                    if batch.count >= 8 || done == todo.count { waves.merge(batch) { $1 }; batch = [:] }
                    progress = (done, todo.count)
                    add()
                }
                if !batch.isEmpty { waves.merge(batch) { $1 } }
            }
            progress = nil
        }
    }

    func stop() { job?.cancel(); progress = nil }

    /// After a move the same audio lives at a new path.
    func moved(from: URL, to: URL) { if let w = waves.removeValue(forKey: from) { waves[to] = w } }
}

/// Draws a waveform: bars coloured by frequency (blue bass, orange mids, white highs).
/// `played` (0…1) lights up the part already played; the rest is dimmed.
struct WaveformView: View {
    let wave: Waveform
    var played: Double? = nil
    var dim: Double = 0.75

    var body: some View {
        Canvas { ctx, size in
            let n = Waveform.slices
            let step = size.width / CGFloat(n)
            let mid = size.height / 2
            let barW = max(1, step)
            for i in 0..<n {
                let p = CGFloat(wave.peak[i]) / 255
                let h = max(1, p * size.height)
                let x = CGFloat(i) * step
                // Bass → blue, mids → orange, highs → white. Squaring the shares lets the strongest band
                // set the colour instead of everything blending to grey.
                var l = pow(Double(wave.low[i]) / 255, 2), m = pow(Double(wave.mid[i]) / 255, 2), hi = pow(Double(wave.high[i]) / 255, 2)
                let sum = max(l + m + hi, 0.0001); l /= sum; m /= sum; hi /= sum
                let r = 0.10 * l + 1.00 * m + 1.00 * hi
                let g = 0.42 * l + 0.50 * m + 0.97 * hi
                let b = 1.00 * l + 0.08 * m + 0.92 * hi
                let lit = played.map { Double(i) / Double(n) <= $0 } ?? true
                let opacity = played == nil ? dim : (lit ? 1.0 : 0.35)
                ctx.fill(Path(CGRect(x: x, y: mid - h / 2, width: barW, height: h)),
                         with: .color(Color(red: min(1, r), green: min(1, g), blue: min(1, b)).opacity(opacity)))
            }
            if let played {
                let px = CGFloat(played) * size.width
                ctx.fill(Path(CGRect(x: px - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.white))
            }
        }
    }
}
