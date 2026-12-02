import SwiftUI
import AppKit

enum Phase: Equatable {
    case idle                         // no scan yet
    case scanning(done: Int, total: Int)
    case ready                        // BPMs known, nothing sorted yet
    case sorting(done: Int, total: Int)
    case lookingUp(done: Int, total: Int)
    case finished
}

enum Key {
    static let folder = "folder", ranges = "ranges", mode = "mode", useTags = "useTags"
    static let window = "detectWindow", libraries = "useDJLibraries"
    static let sortBy = "sortBy", keyGrouping = "keyGrouping", findKeys = "findKeys"
    static let minKbps = "minKbps", flagSampleRate = "flagLowSampleRate", exportFormat = "exportFormat", other = "otherFolder", disclaimer = "disclaimerAcceptedVersion"
}

@MainActor
final class AppModel: ObservableObject {
    @Published var folder: URL? { didSet { folderChanged() } }
    @Published var ranges: [TempoRange] { didSet { saveRanges() } }
    @Published var tracks: [Track] = []
    @Published var phase: Phase = .idle
    @Published var message: String?
    @Published var lastOps: [FileOp] = []
    @Published var lastMode: SortMode = .copy
    /// Folder name each track was put in by the last sort, by its new location.
    @Published var placed: [URL: String] = [:]

    @AppStorage(Key.mode) var modeRaw = SortMode.copy.rawValue
    @AppStorage(Key.useTags) var useTags = true
    @AppStorage(Key.sortBy) var sortByRaw = SortBy.bpm.rawValue
    @AppStorage(Key.keyGrouping) var keyGroupingRaw = KeyGrouping.each.rawValue
    @AppStorage(Key.findKeys) var findKeys = true
    @AppStorage(Key.libraries) var useLibraries = true
    @AppStorage(Key.window) var windowSetting = 0          // 0 = automatic
    @AppStorage(Key.other) var useOtherFolder = false

    private var job: Task<Void, Never>?
    private var infoJob: Task<Void, Never>?
    let palette: [Color] = [.blue, .purple, .pink, .orange, .teal]

    var mode: SortMode { SortMode(rawValue: modeRaw) ?? .copy }

    init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Key.ranges), let r = try? JSONDecoder().decode([TempoRange].self, from: data), r.count >= 2 {
            ranges = r
        } else {
            ranges = TempoRange.defaults
        }
        if let p = d.string(forKey: Key.folder), FileManager.default.fileExists(atPath: p) {
            folder = URL(fileURLWithPath: p, isDirectory: true)
            folderChanged()
        }
    }

    private func saveRanges() {
        if let d = try? JSONEncoder().encode(ranges) { UserDefaults.standard.set(d, forKey: Key.ranges) }
    }

    private func folderChanged() {
        job?.cancel()
        Preview.shared.stop()
        UserDefaults.standard.set(folder?.path, forKey: Key.folder)
        lastOps = []; placed = [:]; message = nil
        tracks = folder.map(Scanner.audioFiles(in:)) ?? []
        // Fill in anything already known, so a folder you've scanned before shows its BPMs at once.
        let w = window
        for i in tracks.indices {
            if let e = BPMCache.shared.entry(tracks[i].url, window: w, useTags: useTags) {
                tracks[i].bpm = e.bpm; tracks[i].origin = e.origin; tracks[i].score = e.score; tracks[i].note = e.note
            }
            Self.quickKey(&tracks[i])
        }
        phase = tracks.isEmpty || tracks.contains(where: { $0.bpm == nil || (findKeys && $0.needsKey) }) ? .idle : .ready
        loadFileInfo()
        WaveformBank.shared.loadSaved(tracks.map(\.url))
    }

    /// Bitrate and sample rate for every file, in the background (header reads only; a few ms each).
    private func loadFileInfo() {
        infoJob?.cancel()
        let items = tracks.filter { $0.info == nil }.map { ($0.url, $0.size) }
        guard !items.isEmpty else { return }
        infoJob = Task {
            var found: [URL: FileInfo] = [:]
            func flush() {
                let batch = found
                found = [:]
                MainActor.assumeIsolated {
                    for i in self.tracks.indices { if let f = batch[self.tracks[i].url] { self.tracks[i].info = f } }
                }
            }
            await withTaskGroup(of: (URL, FileInfo).self) { group in
                var next = 0
                func add() {
                    guard next < items.count else { return }
                    let (u, sz) = items[next]; next += 1
                    group.addTask { (u, FileInfo.read(u, size: sz)) }
                }
                for _ in 0..<8 { add() }
                var n = 0
                while let (u, f) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); return }
                    found[u] = f; n += 1
                    if n % 300 == 0 { flush() }          // update the list in batches, not per file
                    add()
                }
            }
            if !Task.isCancelled { flush() }
        }
    }

    /// File types in this folder with counts, most common first: [("MP3", 412), ("FLAC", 200)…]
    var formatCounts: [(String, Int)] {
        Dictionary(grouping: tracks, by: \.format).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
    }

    // MARK: Derived

    var window: Int { windowSetting == 0 ? Analyzer.automaticWindow(for: ranges) : windowSetting }
    var rangeProblem: String? { sortBy == .bpm ? TempoRange.problem(in: ranges) : nil }
    var busy: Bool {
        switch phase { case .scanning, .sorting, .lookingUp: return true; default: return false }
    }
    var unscannedCount: Int { tracks.filter { $0.bpm == nil && !$0.failed }.count }

    var sortBy: SortBy { SortBy(rawValue: sortByRaw) ?? .bpm }
    var keyGrouping: KeyGrouping { KeyGrouping(rawValue: keyGroupingRaw) ?? .each }

    /// A key's file name or cached detection, without decoding anything (used when a folder is listed).
    static func quickKey(_ t: inout Track) {
        if let k = CamelotKey.fromFileName(t.url.lastPathComponent) { t.key = k; t.keyOrigin = .fileName; t.keyNote = "From the file name" }
        else if let e = KeyCache.shared.get(t.url) { t.key = e.key; t.keyOrigin = .detected; t.keyConf = e.conf; t.keyNote = e.note }
    }

    func color(for name: String) -> Color {
        if let i = ranges.firstIndex(where: { $0.folderName == name }) { return palette[i % palette.count] }
        if let k = CamelotKey.parse(String(name.prefix { $0 != "-" })) { return Self.keyColor(k) }
        return .gray
    }

    /// Camelot wheel colours: each number its own hue, minor a little deeper than major.
    static func keyColor(_ k: CamelotKey) -> Color {
        Color(hue: Double((k.number - 1) % 12) / 12, saturation: k.minor ? 0.65 : 0.45, brightness: 0.95)
    }

    /// Which folder a track goes into, or nil if it stays where it is.
    func target(for t: Track) -> String? {
        if let p = placed[t.url] { return p }
        switch sortBy {
        case .bpm:
            guard let bpm = t.bpm else { return nil }
            if let r = ranges.first(where: { $0.contains(bpm) }) { return r.folderName }
            return useOtherFolder ? TempoRange.otherFolderName : nil
        case .key:
            guard let k = t.key else { return useOtherFolder && t.keyTried ? TempoRange.noKeyFolderName : nil }
            switch keyGrouping {
            case .each: return k.text
            case .pairs: return "\(k.number)A-\(k.number)B"          // relative minor and major mix together
            }
        }
    }

    /// Key folders that will be made, with counts, in Camelot order.
    var keyFolders: [(String, Int)] {
        Dictionary(grouping: tracks.compactMap { target(for: $0) }.filter { $0 != TempoRange.noKeyFolderName }, by: { $0 })
            .map { ($0.key, $0.value.count) }
            .sorted { (CamelotKey.parse(String($0.0.prefix { $0 != "-" }))?.sortValue ?? 99) < (CamelotKey.parse(String($1.0.prefix { $0 != "-" }))?.sortValue ?? 99) }
    }
    var noKeyCount: Int { tracks.filter { $0.key == nil && $0.keyTried }.count }

    func count(in r: TempoRange) -> Int { tracks.filter { target(for: $0) == r.folderName }.count }
    var plan: [Track] { tracks.filter { placed[$0.url] == nil && target(for: $0) != nil } }
    var outsideCount: Int { tracks.filter { t in t.bpm.map { b in !ranges.contains { $0.contains(b) } } ?? false }.count }
    var noBPMCount: Int { tracks.filter { $0.failed }.count }

    // MARK: Folder

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.prompt = "Choose"
        p.message = "Choose the folder with your music. Subfolders are included."
        if let f = folder { p.directoryURL = f }
        if p.runModal() == .OK, let u = p.url { folder = u }
    }

    // MARK: Refresh: what's new, changed or gone since the list was made

    /// Re-lists the folder and compares each file's path, size and modified date with what's shown.
    /// Unchanged tracks keep their BPM and info; new and changed ones need their BPM found.
    func refresh() {
        guard let root = folder, !busy else { return }
        let fresh = Scanner.audioFiles(in: root)
        let old = Dictionary(uniqueKeysWithValues: tracks.map { ($0.url, $0) })
        var added = 0, changed = 0
        var next: [Track] = []
        for var t in fresh {
            if let o = old[t.url] {
                if o.size == t.size && o.modified == t.modified { next.append(o); continue }
                changed += 1
            } else { added += 1 }
            if let e = BPMCache.shared.entry(t.url, window: window, useTags: useTags) {
                t.bpm = e.bpm; t.origin = e.origin; t.score = e.score; t.note = e.note
            }
            Self.quickKey(&t)
            next.append(t)
        }
        let removed = old.count - (fresh.count - added)
        if let cur = Preview.shared.current, !fresh.contains(where: { $0.url == cur }) { Preview.shared.stop() }
        tracks = next
        placed = placed.filter { k, _ in fresh.contains { $0.url == k } }
        message = added + changed + removed == 0
            ? "Nothing new: all \(fresh.count) files are the same."
            : [added > 0 ? "\(added) new" : nil, changed > 0 ? "\(changed) changed" : nil, removed > 0 ? "\(removed) gone" : nil]
                .compactMap { $0 }.joined(separator: ", ") + "." + (tracks.contains { $0.bpm == nil && !$0.failed } ? " Click Find BPMs for the new ones." : "")
        if tracks.contains(where: { $0.bpm == nil && !$0.failed }) { phase = .idle }
        loadFileInfo()
        WaveformBank.shared.loadSaved(tracks.map(\.url))
    }

    // MARK: Delete (to the Trash)

    /// Moves these files to the Trash (they can be put back from there). Returns how many couldn't be.
    @discardableResult
    func trash(_ urls: Set<URL>) -> Int {
        guard !urls.isEmpty, !busy else { return 0 }
        if let cur = Preview.shared.current, urls.contains(cur) { Preview.shared.stop() }
        var failed = 0, done: [URL] = []
        for u in urls {
            do { try FileManager.default.trashItem(at: u, resultingItemURL: nil); done.append(u) } catch { failed += 1 }
        }
        tracks.removeAll { done.contains($0.url) }
        AnalysisLog.shared.append("# \(Date()) moved to Trash: " + done.map(\.path).joined(separator: " | "))
        message = "Moved \(done.count) track\(done.count == 1 ? "" : "s") to the Trash." + (failed > 0 ? " \(failed) couldn't be moved." : "")
        return failed
    }

    func revealFolder() { if let f = folder { NSWorkspace.shared.activateFileViewerSelecting([f]) } }

    // MARK: Scan

    func scan(rescanAll: Bool = false) {
        guard folder != nil, !busy else { return }
        if rescanAll { BPMCache.shared.clear(); KeyCache.shared.clear() }
        let f = folder; folder = f              // re-list the files (picks up new ones, drops moved ones)
        let keysOn = findKeys || sortBy == .key
        let todo = tracks.indices.filter { tracks[$0].bpm == nil || (keysOn && tracks[$0].needsKey) }
        let urls = todo.map { tracks[$0].url }
        let w = window, tags = useTags, libs = useLibraries
        phase = .scanning(done: 0, total: urls.count)
        message = nil
        guard !urls.isEmpty else { phase = .ready; return }
        AnalysisLog.shared.append("# \(Date()) scan of \(urls.count) files in \(folder?.path ?? "")  tags:\(tags) window:\(w)-\(w * 2)")

        job = Task {
            if libs { await Task.detached(priority: .userInitiated) { DJLibraries.shared.load() }.value }
            let width = max(2, ProcessInfo.processInfo.activeProcessorCount - 1)
            var done = 0
            await withTaskGroup(of: (URL, Analyzer.Result, KeyResult?).self) { group in
                var next = 0
                func add() {
                    guard next < urls.count else { return }
                    let u = urls[next]; next += 1
                    group.addTask {
                        let b = await Analyzer.bpm(for: u, window: w, useTags: tags, useLibraries: libs)
                        let k = keysOn ? await KeyFinder.key(for: u, useTags: tags, useLibraries: libs) : nil
                        return (u, b, k)
                    }
                }
                for _ in 0..<width { add() }
                while let (u, result, keyResult) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let i = tracks.firstIndex(where: { $0.url == u }), let k = keyResult {
                        tracks[i].key = k.key; tracks[i].keyOrigin = k.origin; tracks[i].keyNote = k.note
                        tracks[i].keyConf = k.conf; tracks[i].keyTried = k.key == nil
                    }
                    if let i = tracks.firstIndex(where: { $0.url == u }) {
                        tracks[i].note = result.note
                        tracks[i].score = result.score
                        if let b = result.bpm { tracks[i].bpm = b; tracks[i].origin = result.origin } else { tracks[i].failed = true }
                    }
                    done += 1
                    phase = .scanning(done: done, total: urls.count)
                    add()
                }
            }
            BPMCache.shared.save()
            KeyCache.shared.save()
            phase = Task.isCancelled ? .idle : .ready
        }
    }

    func stop() { job?.cancel() }

    // MARK: Online lookup (only when asked)

    var lookupNoBPM: [Track] { tracks.filter(\.lookupWorthy) }
    var lookupUnsure: [Track] { tracks.filter(\.unsure) }

    /// Looks up artist and title on Deezer, then MusicBrainz/AcousticBrainz. Found BPMs replace
    /// No BPM and unsure detections; nothing else changes.
    func lookupOnlineUnsureOnly() { lookupOnline(includeUnsure: true, includeNoBPM: false) }

    func lookupOnline(includeUnsure: Bool, includeNoBPM: Bool = true) {
        guard !busy else { return }
        let todo = ((includeNoBPM ? lookupNoBPM : []) + (includeUnsure ? lookupUnsure : [])).map(\.url)
        guard !todo.isEmpty else { return }
        let w = window
        phase = .lookingUp(done: 0, total: todo.count)
        message = nil
        AnalysisLog.shared.append("# \(Date()) online lookup of \(todo.count) tracks")
        job = Task {
            var found = 0, done = 0
            await withTaskGroup(of: (URL, OnlineMatch?, String).self) { group in
                var next = 0
                func add() {
                    guard next < todo.count else { return }
                    let u = todo[next]; next += 1
                    group.addTask {
                        guard let id = await OnlineBPM.identify(u) else { return (u, nil, "no artist and title to search for") }
                        let m = await OnlineBPM.lookup(artist: id.artist, title: id.title, seconds: id.seconds)
                        return (u, m, "\(id.artist) – \(id.title)")
                    }
                }
                for _ in 0..<4 { add() }
                while let (u, m, searched) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    done += 1
                    if let i = tracks.firstIndex(where: { $0.url == u }) {
                        if let m {
                            found += 1
                            let note = "From \(m.source): \(m.matched)"
                            if let old = tracks[i].bpm, tracks[i].origin == .detected {
                                tracks[i].note = note + String(format: " (detected %.1f)", old)
                            } else { tracks[i].note = note }
                            tracks[i].bpm = m.bpm; tracks[i].origin = .online; tracks[i].failed = false; tracks[i].score = nil
                            BPMCache.shared.set(u, bpm: m.bpm, origin: .online, window: w, note: tracks[i].note)
                        } else if tracks[i].failed || tracks[i].unsure {
                            tracks[i].note = (tracks[i].note ?? "") + "; not found online (searched \(searched))"
                        }
                    }
                    AnalysisLog.shared.write(u, bpm: m?.bpm, how: m.map { "ONLINE \($0.source): \($0.matched)" } ?? "ONLINE not found (\(searched))", ms: Date())
                    phase = .lookingUp(done: done, total: todo.count)
                    add()
                }
            }
            BPMCache.shared.save()
            message = "Found \(found) of \(todo.count) online." + (found < todo.count ? " The rest stay as they were." : "")
            phase = .ready
        }
    }

    // MARK: Sort

    /// Bytes a copy would add, and whether the disk has room for it.
    var copyBytes: Int64 { plan.reduce(0) { $0 + $1.size } }
    var freeBytes: Int64? {
        guard let f = folder,
              let v = try? f.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else { return nil }
        return v.volumeAvailableCapacityForImportantUsage
    }

    func sort() {
        guard let root = folder, !busy, rangeProblem == nil else { return }
        let items = plan.compactMap { t in target(for: t).map { (t, $0) } }
        guard !items.isEmpty else { return }
        let m = mode
        if m == .copy, let free = freeBytes, free < copyBytes + 200_000_000 {
            message = "Not enough free space: copying needs \(bytes(copyBytes)) and the disk has \(bytes(free)). Try Move, or free up space."
            return
        }
        Preview.shared.stop()                    // a playing file may be about to move
        phase = .sorting(done: 0, total: items.count)
        message = nil
        lastMode = m

        job = Task {
            var ops: [FileOp] = [], skipped: [String] = []
            for (n, (t, folderName)) in items.enumerated() {
                if Task.isCancelled { break }
                let dir = root.appendingPathComponent(folderName, isDirectory: true)
                let result: Result<FileOp?, Error> = await Task.detached(priority: .userInitiated) {
                    // Already there from an earlier copy? (same name and size) Then skip it.
                    let existing = dir.appendingPathComponent(t.url.lastPathComponent)
                    if m == .copy, let s = (try? FileManager.default.attributesOfItem(atPath: existing.path)[.size] as? NSNumber)?.int64Value,
                       s == t.size { return .success(nil) }
                    return Result { try FileSorter.perform(m, file: t.url, into: dir) }
                }.value
                switch result {
                case .success(let op?):
                    ops.append(op)
                    if m == .move { BPMCache.shared.moved(from: op.from, to: op.to); KeyCache.shared.moved(from: op.from, to: op.to); WaveformBank.shared.moved(from: op.from, to: op.to) }
                    if let i = tracks.firstIndex(where: { $0.url == t.url }) {
                        if m == .move {
                            var moved = Track(url: op.to, size: t.size, bpm: t.bpm, origin: t.origin)
                            moved.info = t.info
                            moved.key = t.key; moved.keyOrigin = t.keyOrigin; moved.keyNote = t.keyNote; moved.keyConf = t.keyConf; moved.keyTried = t.keyTried
                            tracks[i] = moved
                            placed[op.to] = folderName
                        } else {
                            placed[t.url] = folderName
                        }
                    }
                case .success(nil):
                    skipped.append("\(t.name): already in \(folderName)")
                    placed[t.url] = folderName
                case .failure(let e):
                    skipped.append("\(t.name): \(e.localizedDescription)")
                }
                phase = .sorting(done: n + 1, total: items.count)
            }
            BPMCache.shared.save()
            lastOps = ops
            let verb = m == .copy ? "Copied" : "Moved"
            let folders = Set(ops.map { $0.to.deletingLastPathComponent().lastPathComponent }).count
            var msg = "\(verb) \(ops.count) track\(ops.count == 1 ? "" : "s") into \(folders) folder\(folders == 1 ? "" : "s")."
            if !skipped.isEmpty { msg += " Skipped \(skipped.count): " + skipped.prefix(3).joined(separator: "; ") + (skipped.count > 3 ? "…" : "") }
            if Task.isCancelled { msg = "Stopped. " + msg }
            message = msg
            phase = .finished
            writeLog(ops: ops, skipped: skipped, mode: m)
        }
    }

    func undo() {
        guard !lastOps.isEmpty, !busy else { return }
        let ops = lastOps, m = lastMode
        let failed = FileSorter.undo(ops, mode: m)
        lastOps = []
        BPMCache.shared.save()
        let f = folder; folder = f           // re-list from disk
        message = failed == 0
            ? (m == .move ? "Undone: \(ops.count) tracks are back where they were." : "Undone: \(ops.count) copies moved to the Trash.")
            : "Undone, except \(failed) file\(failed == 1 ? "" : "s") that couldn't be put back (something else is in its place)."
    }

    /// A plain-text record of every file copied or moved, in Application Support (not in your music folder).
    private func writeLog(ops: [FileOp], skipped: [String], mode: SortMode) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tempo Sort/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"
        var text = "Tempo Sort \(mode.rawValue) — \(Date())\n\n"
        text += ops.map { "\($0.from.path)\n  -> \($0.to.path)" }.joined(separator: "\n")
        if !skipped.isEmpty { text += "\n\nSkipped:\n" + skipped.joined(separator: "\n") }
        try? text.write(to: dir.appendingPathComponent("\(f.string(from: Date())) \(mode.rawValue).txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Ranges

    func addRange() {
        guard ranges.count < TempoRange.maxCount else { return }
        let top = ranges.map(\.high).max() ?? 120
        ranges.append(TempoRange(low: top, high: min(400, top + 20)))
    }

    func removeRange(_ r: TempoRange) {
        guard ranges.count > TempoRange.minCount else { return }
        ranges.removeAll { $0.id == r.id }
    }

    func usePreset(_ p: [(Int, Int)]) { ranges = p.map { TempoRange(low: $0.0, high: $0.1) } }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }


enum SortBy: String, CaseIterable, Identifiable {
    case bpm, key
    var id: String { rawValue }
}

enum KeyGrouping: String, CaseIterable, Identifiable {
    case each, pairs
    var id: String { rawValue }
    var label: String { self == .each ? "One folder per key (8A, 8B…)" : "Minor and major together (8A-8B…)" }
}
