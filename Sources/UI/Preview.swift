import SwiftUI
import AVFoundation

// Plays one track at a time from the list, to check it before sorting.
@MainActor
final class Preview: ObservableObject {
    static let shared = Preview()

    @Published private(set) var current: URL?
    @Published private(set) var playing = false
    @Published private(set) var error: URL?          // last file that couldn't play
    let clock = PreviewClock()                        // time and length, published separately so only the playing row redraws
    var time: Double { clock.time }
    var duration: Double { clock.duration }

    private var player: AVAudioPlayer?
    private var timer: Timer?
    /// The list's order (filtered and sorted as shown), for next/previous and playing on.
    var queue: [URL] = []

    func isCurrent(_ url: URL) -> Bool { current == url }

    /// Play/pause this track; a different track starts from the beginning.
    func toggle(_ url: URL) {
        if current == url, let p = player {
            if p.isPlaying { p.pause(); playing = false } else { p.play(); playing = true }
            return
        }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            if CommandLine.arguments.contains("--muted") { p.volume = 0 }     // tests only
            p.play()
            player = p; current = url; playing = true; error = nil
            clock.duration = p.duration; clock.time = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } catch {
            self.error = url
        }
    }

    /// Jump to a point, 0…1 of the track.
    func seek(_ fraction: Double) {
        guard let p = player else { return }
        p.currentTime = max(0, min(1, fraction)) * p.duration
        clock.time = p.currentTime
    }

    func stop() {
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
        current = nil; playing = false; clock.time = 0; clock.duration = 0
    }

    /// Next track in the list (keeps playing). Starts the first one if nothing is loaded.
    func next() {
        guard !queue.isEmpty else { return }
        guard let cur = current, let i = queue.firstIndex(of: cur) else { toggle(queue[0]); return }
        if i + 1 < queue.count { toggle(queue[i + 1]) } else { stop() }
    }

    /// Back to the start of this track, or the previous one if it's in its first 3 seconds.
    func previous() {
        guard !queue.isEmpty else { return }
        guard let cur = current, let i = queue.firstIndex(of: cur) else { toggle(queue[0]); return }
        if time > 3 || i == 0 { seek(0) } else { toggle(queue[i - 1]) }
    }

    /// Play/pause what's loaded, or start the first track in the list.
    func playPause() {
        if let cur = current { toggle(cur) } else if let first = queue.first { toggle(first) }
    }

    private func tick() {
        guard let p = player else { return }
        clock.time = p.currentTime
        if !p.isPlaying && playing {                 // reached the end: play on through the list
            if p.currentTime < 0.05 || p.currentTime >= p.duration - 0.2 { next() } else { playing = false }
        }
    }

    static func format(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}

@MainActor
final class PreviewClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

/// The row's second line while its track plays: current time, then a progress line you can click or drag.
extension Color {
    /// Readable on both the dark list and the blue selected row.
    static let previewGold = Color(red: 1.0, green: 0.78, blue: 0.22)
}

struct PreviewProgress: View {
    @ObservedObject var preview: PreviewClock = Preview.shared.clock
    @ObservedObject var bank = WaveformBank.shared
    var selected = false

    var body: some View {
        let tint: Color = selected ? .previewGold : .accentColor
        let f = preview.duration > 0 ? preview.time / preview.duration : 0
        HStack(spacing: 8) {
            Text(Preview.format(preview.time)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(tint)
                .frame(minWidth: 36, alignment: .leading)
            GeometryReader { g in
                Group {
                    if let url = Preview.shared.current, let w = bank.wave(url) {
                        WaveformView(wave: w, played: f)          // the waveform is the progress bar
                    } else {
                        ZStack(alignment: .leading) {
                            Capsule().fill(selected ? Color.white.opacity(0.35) : Color.primary.opacity(0.18)).frame(height: 4)
                            Capsule().fill(tint).frame(width: max(4, g.size.width * f), height: 4)
                            Circle().fill(tint).frame(width: 11, height: 11)
                                .offset(x: max(0, g.size.width * f - 5.5))
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in Preview.shared.seek(v.location.x / max(1, g.size.width)) })
            }
            .frame(height: bank.wave(Preview.shared.current ?? URL(fileURLWithPath: "/")) == nil ? 12 : 16)
            Text(Preview.format(preview.duration)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(selected ? Color.white : .primary)
        }
        .help("Click or drag to jump")
    }
}

/// Track column: play button, file name, magnifier (show in Finder), then the folder or, while playing, the progress line.
struct TrackNameCell: View {
    let track: Track
    let folder: String
    var selected = false
    @ObservedObject var preview = Preview.shared
    @ObservedObject var bank = WaveformBank.shared

    var body: some View {
        let mine = preview.isCurrent(track.url)
        HStack(spacing: 8) {
            Button { preview.toggle(track.url) } label: {
                Image(systemName: mine && preview.playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(mine ? (selected ? Color.previewGold : .accentColor) : (preview.error == track.url ? Color.red : .secondary))
            }
            .buttonStyle(.plain)
            .help(preview.error == track.url ? "macOS can't play this file" : (mine && preview.playing ? "Pause" : "Play"))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(track.name).lineLimit(1).truncationMode(.middle)
                        .fontWeight(mine ? .semibold : .regular)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([track.url]) } label: {
                        Image(systemName: "magnifyingglass").font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                }
                if mine {
                    PreviewProgress(selected: selected)
                } else if let w = bank.wave(track.url) {
                    // Click anywhere on the waveform to play from there.
                    GeometryReader { g in
                        WaveformView(wave: w, dim: 0.7)
                            .contentShape(Rectangle())
                            .onTapGesture { p in
                                preview.toggle(track.url)
                                preview.seek(p.x / max(1, g.size.width))
                            }
                    }
                    .frame(height: 16)
                    .help("Click to play from here. \(folder)")
                } else {
                    Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
        }
    }
}
