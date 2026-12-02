import SwiftUI
import AppKit

enum TrackFilter: String, CaseIterable, Identifiable {
    case all = "All", sorting = "Will be sorted", outside = "Outside ranges", unreadable = "No BPM"
    case unsure = "Unsure", online = "Found online", library = "From DJ apps"
    case lowQuality = "Below quality threshold", noKey = "No key"
    var id: String { rawValue }
}

struct TrackList: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Key.other) var useOther = false        // re-draws when it changes
    @State private var filter: TrackFilter = .all
    @State private var search = ""
    @State private var selection = Set<URL>()
    @State private var sortOrder: [KeyPathComparator<Track>] = []
    @State private var typeFilter = "All types"
    @State private var confirmTrash = false

    var shown: [Track] {
        model.tracks.filter { t in
            let ok: Bool
            switch filter {
            case .all: ok = true
            case .sorting: ok = model.target(for: t) != nil
            case .outside: ok = t.bpm != nil && model.target(for: t) == nil
            case .unreadable: ok = t.failed
            case .unsure: ok = t.unsure
            case .online: ok = t.origin == .online
            case .library: ok = t.origin == .library
            case .lowQuality: ok = t.isBelow(minKbps: minKbps, flagSampleRate: flagSampleRate)
            case .noKey: ok = t.key == nil
            }
            return ok && (typeFilter == "All types" || t.format == typeFilter)
                && (search.isEmpty || t.name.localizedCaseInsensitiveContains(search))
        }.sorted(using: sortOrder)
    }

    @AppStorage(Key.minKbps) var minKbps = 320
    @AppStorage(Key.flagSampleRate) var flagSampleRate = true

    var body: some View {
        VStack(spacing: 0) {
            summary.padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            content
            if !selection.isEmpty { selectionBar }
        }
        .confirmationDialog("Move \(selection.count) track\(selection.count == 1 ? "" : "s") to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { model.trash(selection); selection = [] }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can put them back from the Trash in Finder until you empty it." + (selection.count <= 3 ? "\n\n" + selectedNames : ""))
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Find a track")
        .onAppear { Preview.shared.queue = shown.map(\.url) }
        .onChange(of: shown.map(\.url)) { _, urls in Preview.shared.queue = urls }
        .onReceive(NotificationCenter.default.publisher(for: .init("ts.selectFirst"))) { n in   // test hook
            if let u = n.object as? URL { selection = [u] }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("ts.filterLow"))) { _ in filter = .lowQuality }   // test hook
    }

    @ViewBuilder
    var content: some View {
        if model.folder == nil {
            empty("Choose a music folder", "Tempo Sort looks through it and every subfolder, finds each track's BPM, then copies or moves it into a folder for its range.", "folder")
        } else if model.tracks.isEmpty {
            empty("No audio files here", "Tempo Sort looks for MP3, WAV, AIFF, FLAC, M4A, AAC, WMA and OGG files in the folder and its subfolders.", "music.note")
        } else {
            table
        }
    }

    var table: some View {
        Table(shown, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Track", value: \.name) { t in trackCell(t) }
                .width(min: 200, ideal: 230)
            TableColumn("Folder", value: \.folderSort) { t in
                Text(t.folderName).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(relativeFolder(t))
            }
            .width(min: 52, ideal: 68, max: 240)
            TableColumn("Type", value: \.format) { t in typeCell(t) }
                .width(min: 44, ideal: 52, max: 64)
            TableColumn("Size", value: \.size) { t in
                Text(t.sizeText).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 56, ideal: 64, max: 90)
            TableColumn("Bitrate", value: \.kbpsSort) { t in bitrateCell(t) }
                .width(min: 64, ideal: 76, max: 110)
            TableColumn("Sample rate", value: \.sampleRateSort) { t in sampleRateCell(t) }
                .width(min: 78, ideal: 84, max: 110)
            TableColumn("Depth", value: \.bitsSort) { t in
                Text(t.bitDepthText).monospacedDigit()
                    .foregroundStyle(t.info?.bits == nil ? .secondary : ((t.info?.bits ?? 16) >= 24 ? Color.teal : .primary))
                    .help(t.info?.bits == nil ? "Bit depth only applies to lossless files (WAV, AIFF, FLAC, ALAC)" : "\(t.bitDepthText) \(t.format)")
            }
            .width(min: 48, ideal: 56, max: 90)
            TableColumn("BPM", value: \.bpmSort) { t in bpmCell(t) }
                .width(min: 64, ideal: 72, max: 100)
            TableColumn("Key", value: \.keySort) { t in keyCell(t) }
                .width(min: 46, ideal: 52, max: 80)
            TableColumn("Goes to") { t in destination(t) }
                .width(min: 86, ideal: 100, max: 200)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
            Divider()
            Button("Move to Trash…", role: .destructive) { selection = urls; confirmTrash = true }
        } primaryAction: { urls in
            NSWorkspace.shared.activateFileViewerSelecting(Array(urls))
        }
    }

    func trackCell(_ t: Track) -> some View {
        TrackNameCell(track: t, folder: relativeFolder(t), selected: selection.contains(t.url))
    }

    func typeCell(_ t: Track) -> some View {
        Text(t.format).font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(Self.formatColor(t.format))
            .help(t.sampleRateText.map { "\(t.format), \($0)" } ?? t.format)
    }

    func bitrateCell(_ t: Track) -> some View {
        let low = t.lowBitrate(minKbps)
        return Text(t.bitrateText).monospacedDigit()
            .foregroundStyle(t.info?.kbps == nil ? .secondary : (low ? Color.orange : .primary))
            .help(low ? "\(t.info!.kbps!) kbps is under your \(minKbps) kbps threshold." : (t.info?.kbps == nil ? "Not read yet, or macOS can't read this type" : ""))
    }

    func sampleRateCell(_ t: Track) -> some View {
        let low = flagSampleRate && (t.info?.sampleRate ?? 44_100) < 44_100
        let nyquist = Int((t.info?.sampleRate ?? 0) / 2000)
        return Text(t.sampleRateText ?? "—").monospacedDigit()
            .foregroundStyle(t.info?.sampleRate == nil ? .secondary : (low ? Color.orange : .primary))
            .fontWeight(low ? .semibold : .regular)
            .help(low ? "Under 44.1 kHz: nothing above \(nyquist) kHz survives, so the top end (hi-hats, air) is cut off, whatever the bitrate." : "")
    }

    func bpmCell(_ t: Track) -> some View {
        HStack(spacing: 4) {
            Text(t.bpmText).monospacedDigit().foregroundStyle(t.bpm == nil ? .secondary : .primary)
                .help(t.note ?? "")
            if let o = t.origin {
                Image(systemName: Self.originIcon(o))
                    .font(.caption2).foregroundStyle(o == .online ? Color.accentColor : .secondary)
                    .help(t.note ?? "")
            }
            if t.unsure {
                Text("?").font(.caption.bold()).foregroundStyle(.orange)
                    .help("Unsure: the beat wasn't clear. Check it, or verify it online.")
            }
        }
    }

    func keyCell(_ t: Track) -> some View {
        HStack(spacing: 3) {
            if let k = t.key {
                Text(k.text).font(.callout.monospaced().weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(AppModel.keyColor(k).opacity(t.keyOrigin == .detected ? 0.15 : 0.3)))
                if t.keyUnsure { Text("?").font(.caption.bold()).foregroundStyle(.orange) }
            } else {
                Text(t.keyTried ? "—" : "").foregroundStyle(.secondary)
            }
        }
        .help(t.key.map { "\($0.text) = \($0.musicalName). " + (t.keyNote ?? "") } ?? (t.keyNote ?? ""))
    }

    static func originIcon(_ o: BPMOrigin) -> String {
        switch o {
        case .tag: return "tag"
        case .online: return "globe"
        case .library: return "opticaldisc"
        case .detected: return "waveform"
        }
    }

    var selectedNames: String {
        model.tracks.filter { selection.contains($0.url) }.map(\.name).joined(separator: "\n")
    }

    /// Shown under the list while tracks are selected.
    var selectionBar: some View {
        HStack(spacing: 12) {
            Text("\(selection.count) selected").font(.callout.weight(.medium))
            Text("⌘-click or Shift-click to select more, ⌘A for all").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Deselect") { selection = [] }
            Button(role: .destructive) { confirmTrash = true } label: {
                Label("Delete \(selection.count)", systemImage: "trash")
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .help("Move the selected tracks to the Trash (⌘⌫)")
            .disabled(model.busy)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    var lowCount: Int { model.tracks.filter { $0.isBelow(minKbps: minKbps, flagSampleRate: flagSampleRate) }.count }

    func export(as format: ExportFormat) {
        Exporter.save(shown, as: format, title: filter == .lowQuality ? "Below \(minKbps) kbps" : "Tempo Sort tracks",
                      folderName: model.folder?.lastPathComponent ?? "Tracks")
    }

    @ViewBuilder
    var chips: some View {
            if model.sortBy == .key {
                let withKey = model.tracks.filter { $0.key != nil }.count
                chip("keys", withKey, .purple)
                if model.noKeyCount > 0 { chip("no key", model.noKeyCount, .gray) }
            } else {
                ForEach(model.ranges) { r in
                    chip("\(r.low)–\(r.high)", model.phase == .idle ? nil : model.count(in: r), model.color(for: r.folderName))
                }
            }
            if model.phase != .idle && model.outsideCount > 0 {
                chip(useOther ? TempoRange.otherFolderName : "outside ranges", model.outsideCount, .gray)
            }
            if model.noBPMCount > 0 { chip("no BPM", model.noBPMCount, .red) }
            let unsure = model.tracks.filter(\.unsure).count
            if unsure > 0 { chip("unsure", unsure, .orange) }
    }

    var summary: some View {
        HStack(spacing: 6) {
            // The chips scroll sideways when the window is narrow, instead of pushing the layout off screen.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { chips }
            }
            .frame(minWidth: 40)
            Button { filter = filter == .lowQuality ? .all : .lowQuality } label: {
                Label("< \(minKbps) kbps · \(lowCount)", systemImage: "waveform.badge.exclamationmark").fixedSize()
            }
            .help("Show tracks below your quality threshold (set it in Settings)")
            .tint(filter == .lowQuality ? .orange : nil)
            Menu {
                Section("Export the \(shown.count) track\(shown.count == 1 ? "" : "s") shown as") {
                    ForEach(ExportFormat.allCases) { f in Button(f.label) { export(as: f) } }
                }
            } label: {
                Label(filter == .lowQuality ? "Export \(shown.count)…" : "Export…", systemImage: "square.and.arrow.up").fixedSize()
            }
            .fixedSize()
            .help("Save the tracks shown as a CSV spreadsheet, a text list or an M3U playlist")
            .disabled(shown.isEmpty)
            Picker("Type", selection: $typeFilter) {
                Text("All types").tag("All types")
                ForEach(model.formatCounts, id: \.0) { f in Text("\(f.0) (\(f.1))").tag(f.0) }
            }
            .fixedSize()
            Picker("Show", selection: $filter) {
                ForEach(TrackFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
        }
    }

    func chip(_ label: String, _ n: Int?, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 7, height: 7)
            Text(label).font(.caption).lineLimit(1).fixedSize()
            if let n { Text("\(n)").font(.caption.monospacedDigit().bold()) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(c.opacity(0.13)))
        .fixedSize()
    }

    @ViewBuilder
    func destination(_ t: Track) -> some View {
        if let placed = model.placed[t.url] {
            Label(placed, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(model.color(for: placed))
        } else if let f = model.target(for: t) {
            Text(f).font(.caption.monospaced())
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(model.color(for: f).opacity(0.18)))
        } else if t.bpm != nil {
            Text("stays").font(.caption).foregroundStyle(.secondary)
        } else if t.failed {
            Text(t.note.map { "stays: " + Self.short($0) } ?? "stays (no BPM)").font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).help(t.note ?? "")
        } else {
            Text("—").foregroundStyle(.tertiary)
        }
    }

    static func lossy(_ f: String) -> Bool { ["MP3", "M4A", "AAC", "WMA", "OGG", "OPUS"].contains(f) }
    static func formatColor(_ f: String) -> Color {
        switch f {
        case "WAV", "AIFF", "FLAC", "ALAC": return .teal          // lossless
        case "WMA", "OGG", "OPUS": return .red                    // macOS can't decode
        default: return .secondary
        }
    }

    /// "Broken file: only 120 bytes…" → "broken file"
    static func short(_ note: String) -> String {
        let n = note.lowercased()
        if n.hasPrefix("broken") { return "broken file" }
        if n.hasPrefix("too short") { return "too short" }
        if n.contains("no steady beat") { return "no steady beat" }
        if n.contains("decode") || n.contains("flac") { return "can't decode" }
        return "no BPM"
    }

    func relativeFolder(_ t: Track) -> String {
        guard let root = model.folder?.path else { return "" }
        let dir = t.url.deletingLastPathComponent().path
        let rel = dir.hasPrefix(root) ? String(dir.dropFirst(root.count)) : dir
        return (model.folder?.lastPathComponent ?? "") + rel
    }

    func empty(_ title: String, _ text: String, _ icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
