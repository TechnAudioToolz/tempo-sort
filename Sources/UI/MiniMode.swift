import SwiftUI
import AppKit

// Mini mode (⌘⇧M): a small window that floats above other apps, for listening through tracks.
// Play/pause, previous/next through the list as it's filtered and sorted, the track's BPM and quality,
// show in Finder and Delete. The full window comes back where it was.

enum MiniMode {
    static let key = "miniMode"
    static let fullFrameKey = "miniMode.fullFrame"
    static let size = NSSize(width: 560, height: 150)

    static var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.contentView != nil && $0.sheetParent == nil }
    }

    /// Resizes the window for mini or full. Called after the view switches.
    @MainActor
    static func apply(_ mini: Bool) {
        DispatchQueue.main.async {
            guard let w = window else { return }
            if mini {
                if w.frame.width > size.width + 50 { UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: fullFrameKey) }
                w.contentMinSize = NSSize(width: 460, height: size.height)
                w.contentMaxSize = NSSize(width: 1200, height: size.height)
                let content = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
                let top = w.frame.maxY
                w.setFrame(NSRect(x: w.frame.minX, y: top - content.height, width: content.width, height: content.height), display: true, animate: true)
                w.level = .floating
            } else {
                w.level = .normal
                w.contentMinSize = NSSize(width: 1240, height: 680)
                w.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                if let s = UserDefaults.standard.string(forKey: fullFrameKey) {
                    w.setFrame(NSRectFromString(s), display: true, animate: true)
                } else {
                    w.setContentSize(NSSize(width: 1400, height: 800))
                }
            }
        }
    }
}

struct MiniView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var preview = Preview.shared
    @AppStorage(MiniMode.key) var mini = false
    @State private var confirmTrash = false

    /// What's playing, or what Play would start.
    var url: URL? { preview.current ?? preview.queue.first }
    var track: Track? { url.flatMap { u in model.tracks.first { $0.url == u } } }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                transport
                info
                Spacer(minLength: 8)
                bpm
                actions
            }
            if preview.current != nil {
                PreviewProgress()
            } else {
                Text(url == nil ? "Choose a folder in the full window (⌘⇧M)" : "Space plays · ← → previous / next · plays on through the list")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: MiniMode.size.height, maxHeight: MiniMode.size.height)
        .onAppear { if preview.queue.isEmpty { preview.queue = model.tracks.map(\.url) } }
        .onChange(of: model.tracks.count) { _, _ in
            if preview.queue.isEmpty || !model.tracks.contains(where: { $0.url == preview.queue.first }) {
                preview.queue = model.tracks.map(\.url)
            }
        }
        .confirmationDialog("Move “\(track?.name ?? "")” to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { trashCurrent() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You can put it back from the Trash until you empty it. The next track plays.") }
    }

    var transport: some View {
        HStack(spacing: 6) {
            Button { preview.previous() } label: { Image(systemName: "backward.fill") }
                .keyboardShortcut(.leftArrow, modifiers: []).help("Previous (←)")
            Button { preview.playPause() } label: {
                Image(systemName: preview.playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34)).foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: []).help(preview.playing ? "Pause (Space)" : "Play (Space)")
            .disabled(url == nil)
            Button { preview.next() } label: { Image(systemName: "forward.fill") }
                .keyboardShortcut(.rightArrow, modifiers: []).help("Next (→)")
        }
        .buttonStyle(.borderless)
        .font(.title3)
    }

    var info: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track?.name ?? "Nothing to play").font(.headline).lineLimit(1).truncationMode(.middle)
                .help(track?.url.path ?? "")
            if let t = track {
                HStack(spacing: 6) {
                    Text(t.folderName).foregroundStyle(.secondary).lineLimit(1)
                    Text("·").foregroundStyle(.tertiary)
                    Text(t.format).foregroundStyle(TrackList.formatColor(t.format)).fontWeight(.semibold)
                    Text(t.bitrateText).foregroundStyle(t.isBelow(minKbps: minKbps, flagSampleRate: flagSR) ? Color.orange : .secondary)
                    if t.info?.bits != nil { Text(t.bitDepthText).foregroundStyle(.secondary) }
                }
                .font(.caption.monospacedDigit())
            }
        }
    }

    @AppStorage(Key.minKbps) var minKbps = 320
    @AppStorage(Key.flagSampleRate) var flagSR = true

    var bpm: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(track?.bpmText ?? "—").font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
            HStack(spacing: 4) {
                if let k = track?.key {
                    Text(k.text).font(.caption.monospaced().bold())
                        .padding(.horizontal, 4).background(RoundedRectangle(cornerRadius: 3).fill(AppModel.keyColor(k).opacity(0.3)))
                        .help("\(k.musicalName). \(track?.keyNote ?? "")")
                }
                Text(track?.unsure == true ? "BPM ?" : "BPM").font(.caption2.bold()).foregroundStyle(track?.unsure == true ? Color.orange : .secondary)
            }
        }
        .help(track?.note ?? "")
    }

    var actions: some View {
        HStack(spacing: 8) {
            Button { if let u = url { NSWorkspace.shared.activateFileViewerSelecting([u]) } } label: { Image(systemName: "magnifyingglass") }
                .help("Show in Finder").disabled(url == nil)
            Button { confirmTrash = true } label: { Image(systemName: "trash") }
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Move this track to the Trash (⌘⌫)").disabled(track == nil || model.busy)
            Button { mini = false } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Full window (⌘⇧M)")
        }
        .buttonStyle(.borderless)
        .font(.body)
    }

    func trashCurrent() {
        guard let u = url else { return }
        let wasPlaying = preview.playing && preview.current == u
        let i = preview.queue.firstIndex(of: u)
        model.trash([u])
        preview.queue.removeAll { $0 == u }
        if wasPlaying, let i, i < preview.queue.count { preview.toggle(preview.queue[i]) }
    }
}
