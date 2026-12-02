import Foundation

// Core logic: no SwiftUI or AppKit here, so it can move to a Windows or Linux version as is.

// MARK: - Ranges

struct TempoRange: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var low: Int
    var high: Int

    /// "80bpm-100bpm"
    var folderName: String { "\(low)bpm-\(high)bpm" }
    var isValid: Bool { low >= 0 && high <= 400 && low < high }     // 0–100 = "everything under 100"
    func contains(_ bpm: Double) -> Bool { bpm >= Double(low) && bpm <= Double(high) }

    static let defaults: [TempoRange] = [
        TempoRange(low: 80, high: 100), TempoRange(low: 100, high: 120), TempoRange(low: 120, high: 140),
    ]
    static let minCount = 2, maxCount = 5

    /// Matches folder names this app makes, so a rescan doesn't pick up tracks it already sorted.
    static func isRangeFolderName(_ name: String) -> Bool {
        name.range(of: #"^\d{1,3}bpm-\d{2,3}bpm$"#, options: .regularExpression) != nil || name == otherFolderName
            || name.range(of: #"^(1[0-2]|[1-9])[AB](-(1[0-2]|[1-9])[AB])?$"#, options: .regularExpression) != nil || name == noKeyFolderName
    }
    static let otherFolderName = "other-bpm"
    static let noKeyFolderName = "no-key"

    /// Problems with a set of ranges, or nil if they're fine. Sharing a border (80–100, 100–120) is fine:
    /// a track at exactly 100 goes to the first range.
    static func problem(in ranges: [TempoRange]) -> String? {
        if ranges.count < minCount { return "Add at least \(minCount) ranges." }
        if let bad = ranges.first(where: { !$0.isValid }) {
            return "\(bad.low)–\(bad.high) isn't a valid range: the first number must be lower, between 0 and 400."
        }
        for i in ranges.indices {
            for j in ranges.indices where j > i {
                let a = ranges[i], b = ranges[j]
                if a.low < b.high && b.low < a.high { return "\(a.low)–\(a.high) and \(b.low)–\(b.high) overlap." }
            }
        }
        if Set(ranges.map(\.folderName)).count != ranges.count { return "Two ranges are the same." }
        return nil
    }
}

// MARK: - Tracks

enum BPMOrigin: String, Codable { case tag, library, detected, online }

struct Track: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let size: Int64
    var modified: Date? = nil   // to spot changed files on Refresh
    var bpm: Double?
    var origin: BPMOrigin?
    var failed = false          // couldn't be read
    var note: String?           // why there's no BPM, or how it was found
    var score: Double?          // detector confidence: under 1 is unsure (right ~70% of the time)
    var info: FileInfo?         // bitrate, sample rate, length (filled in after listing)
    var key: CamelotKey?
    var keyOrigin: KeyOrigin?
    var keyNote: String?
    var keyConf: Double?
    var keyTried = false        // looked for and not found

    /// Detected keys are estimates; under 0.1 confidence they're a guess.
    var keyUnsure: Bool { keyOrigin == .detected && (keyConf ?? 1) < 0.1 }
    var keySort: Int { key?.sortValue ?? -1 }
    var needsKey: Bool { key == nil && !keyTried }
    var keyText: String { key?.text ?? (keyTried ? "—" : "") }

    var unsure: Bool { origin == .detected && (score ?? 9) < 1 }
    /// No BPM, but the file has audio (not broken, not a short clip): worth looking up online.
    var lookupWorthy: Bool { failed && !(note ?? "").hasPrefix("Broken") && !(note ?? "").hasPrefix("Too short") }

    var name: String { url.lastPathComponent }
    /// "MP3", "FLAC", "WAV", "AIFF", "M4A", "WMA"…
    var format: String {
        switch url.pathExtension.lowercased() {
        case "aif", "aiff", "aifc": return "AIFF"
        case "wave": return "WAV"
        default: return url.pathExtension.uppercased()
        }
    }
    /// Lossless files (WAV, AIFF, FLAC, ALAC) have a bit depth; their bitrate depends on the music, not the quality.
    var isLossless: Bool { info?.bits != nil || ["WAV", "AIFF", "FLAC", "ALAC", "CAF"].contains(format) }
    /// A lossy file (MP3, AAC, OGG, WMA) under the bitrate threshold.
    func lowBitrate(_ minKbps: Int) -> Bool { !isLossless && (info?.kbps ?? Int.max) < minKbps }

    /// Below the quality threshold: bitrate under `minKbps`, or (optionally) sample rate under 44.1 kHz.
    func isBelow(minKbps: Int, flagSampleRate: Bool) -> Bool {
        if lowBitrate(minKbps) { return true }
        if flagSampleRate, let r = info?.sampleRate, r < 44_100 { return true }
        return false
    }
    // Sort keys (no value sorts first).
    var kbpsSort: Int { info?.kbps ?? -1 }
    var bitsSort: Int { info?.bits ?? -1 }
    var sampleRateSort: Double { info?.sampleRate ?? -1 }
    /// Groups tracks by the folder they're in, then by name within it.
    var folderSort: String { url.deletingLastPathComponent().path.lowercased() + "/\u{0}" + name.lowercased() }
    var folderName: String { url.deletingLastPathComponent().lastPathComponent }
    /// "16-bit", "24-bit", "32-bit float", or "—" for lossy files.
    var bitDepthText: String {
        guard let b = info?.bits else { return "—" }
        return info?.isFloat == true ? "\(b)-bit float" : "\(b)-bit"
    }
    var bpmSort: Double { bpm ?? -1 }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    var bitrateText: String {
        guard let k = info?.kbps else { return "—" }
        return "\(k.formatted()) kbps"
    }
    var sampleRateText: String? {
        guard let r = info?.sampleRate else { return nil }
        let k = r / 1000
        return (k == k.rounded() ? "\(Int(k))" : String(format: "%.1f", k)) + " kHz"
    }
    var bpmText: String {
        guard let bpm else { return failed ? "No BPM" : "—" }
        return bpm == bpm.rounded() ? "\(Int(bpm))" : String(format: "%.1f", bpm)
    }
}

enum Scanner {
    static let audioExtensions: Set<String> = ["mp3", "wav", "wave", "aif", "aiff", "aifc", "flac", "m4a", "aac", "alac", "caf",
                                               "wma", "ogg", "opus"]     // listed; macOS can't decode these three

    /// Every audio file in `folder` and its subfolders, skipping hidden files and folders this app made.
    static func audioFiles(in folder: URL) -> [Track] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .nameKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [Track] = []
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL,
                   TempoRange.isRangeFolderName(url.lastPathComponent) { e.skipDescendants() }
                continue
            }
            guard v?.isRegularFile == true, audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            out.append(Track(url: url, size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate))
        }
        return out.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }
}

// MARK: - Remembering BPMs, so a second scan of the same files is instant

final class BPMCache: @unchecked Sendable {
    struct Entry: Codable { var size: Int64; var modified: Double; var bpm: Double; var origin: BPMOrigin; var window: Int; var score: Double?; var note: String? }

    static let shared = BPMCache()
    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tempo Sort", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("bpm-cache-v2.json")      // v2: 3-slice detector; older saved values are ignored
    }()

    init() {
        if let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    private static func stamp(_ url: URL) -> (Int64, Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let s = (a[.size] as? NSNumber)?.int64Value, let m = a[.modificationDate] as? Date else { return nil }
        return (s, m.timeIntervalSince1970)
    }

    /// A saved value, if the file hasn't changed. Detected values only count if found with the same window.
    func get(_ url: URL, window: Int, useTags: Bool) -> (Double, BPMOrigin)? {
        entry(url, window: window, useTags: useTags).map { ($0.bpm, $0.origin) }
    }

    func entry(_ url: URL, window: Int, useTags: Bool) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[url.path], let (s, m) = Self.stamp(url), e.size == s, e.modified == m else { return nil }
        switch e.origin {
        case .tag: return useTags ? e : nil
        case .library: return nil                     // read fresh from the DJ apps every scan
        case .online: return e
        case .detected: return e.window == window && e.score != nil ? e : nil     // no score: saved by an older version
        }
    }

    func set(_ url: URL, bpm: Double, origin: BPMOrigin, window: Int, score: Double? = nil, note: String? = nil) {
        guard let (s, m) = Self.stamp(url) else { return }
        lock.lock()
        entries[url.path] = Entry(size: s, modified: m, bpm: bpm, origin: origin, window: window, score: score, note: note)
        lock.unlock()
    }

    /// After a move, the same file lives at a new path.
    func moved(from: URL, to: URL) {
        lock.lock(); if let e = entries.removeValue(forKey: from.path) { entries[to.path] = e }; lock.unlock()
    }

    func save() {
        lock.lock(); let snapshot = entries; lock.unlock()
        if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) }
    }

    func clear() { lock.lock(); entries = [:]; lock.unlock(); try? FileManager.default.removeItem(at: url) }
}

enum Analyzer {
    /// Tag first (if allowed), then detection within `window` ..< 2×`window` BPM.
    struct Result: Sendable { var bpm: Double?; var origin: BPMOrigin?; var note: String; var score: Double? = nil }

    /// 1. the file's own BPM tag  2. a DJ app's library  3. our detection (or a BPM found online earlier).
    static func bpm(for url: URL, window: Int, useTags: Bool, useLibraries: Bool = true) async -> Result {
        let start = Date()
        if useTags {
            if let e = BPMCache.shared.entry(url, window: window, useTags: true), e.origin == .tag {
                return Result(bpm: e.bpm, origin: .tag, note: e.note ?? "from the file's BPM tag")
            }
            if let (t, kind) = await BPMTag.readDetailed(url) {
                let note = "From the file: \(kind)"
                BPMCache.shared.set(url, bpm: t, origin: .tag, window: window, note: note)
                AnalysisLog.shared.write(url, bpm: t, how: note, ms: start)
                return Result(bpm: t, origin: .tag, note: note)
            }
        }
        if useLibraries, let l = DJLibraries.shared.lookup(url) {
            let note = "From \(l.app)'s library"
            AnalysisLog.shared.write(url, bpm: l.bpm, how: note, ms: start)
            return Result(bpm: l.bpm, origin: .library, note: note)
        }
        if let e = BPMCache.shared.entry(url, window: window, useTags: useTags), e.origin != .tag {
            return Result(bpm: e.bpm, origin: e.origin, note: e.note ?? "saved earlier (\(e.origin.rawValue))", score: e.score)
        }
        var why = ""
        let d = BPMDetector.detect(url, low: Double(window), why: &why)
        AnalysisLog.shared.write(url, bpm: d, how: why, ms: start, window: window)
        guard let d else { return Result(bpm: nil, origin: nil, note: why) }
        let score = why.range(of: #"score ([0-9.e+-]+)"#, options: .regularExpression)
            .flatMap { Double(why[$0].dropFirst(6)) }
        BPMCache.shared.set(url, bpm: d, origin: .detected, window: window, score: score, note: why)
        return Result(bpm: d, origin: .detected, note: why, score: score)
    }

    /// The detection window for a set of ranges. 85–170 suits most dance music and was right 95% of
    /// the time on tagged tracks. Only when every range is slow (all end at 120 or below, like hip-hop)
    /// does it move down to start at the lowest range, so slow tracks aren't doubled.
    /// (A range starting at 0 used to pull it to 60–120, halving everything over 120.)
    static func automaticWindow(for ranges: [TempoRange]) -> Int {
        let valid = ranges.filter(\.isValid)
        guard let top = valid.map(\.high).max(), top <= 120 else { return 85 }
        return min(85, max(60, valid.map(\.low).min() ?? 85))
    }
}

// MARK: - Copying or moving

enum SortMode: String, CaseIterable, Identifiable {
    case copy, move
    var id: String { rawValue }
}

struct FileOp: Codable { let from: URL; let to: URL }

struct SortReport {
    var done: [FileOp] = []
    var skipped: [(URL, String)] = []
}

enum FileSorter {
    /// A free name in `dir`: "Track.mp3", then "Track (2).mp3", …
    static func freeDestination(for name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }

    /// Copies or moves one file into `dir`. Never overwrites: a name that's taken gets " (2)".
    static func perform(_ mode: SortMode, file: URL, into dir: URL) throws -> FileOp {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = freeDestination(for: file.lastPathComponent, in: dir)
        switch mode {
        case .copy: try fm.copyItem(at: file, to: dest)
        case .move: try fm.moveItem(at: file, to: dest)
        }
        return FileOp(from: file, to: dest)
    }

    /// Undo: moves go back where they came from; copies go to the Trash. Returns how many couldn't be undone.
    static func undo(_ ops: [FileOp], mode: SortMode) -> Int {
        let fm = FileManager.default
        var failed = 0
        for op in ops.reversed() {
            do {
                switch mode {
                case .move:
                    try fm.createDirectory(at: op.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard !fm.fileExists(atPath: op.from.path) else { failed += 1; continue }
                    try fm.moveItem(at: op.to, to: op.from)
                    BPMCache.shared.moved(from: op.to, to: op.from)
                case .copy:
                    try fm.trashItem(at: op.to, resultingItemURL: nil)
                }
            } catch { failed += 1 }
        }
        // Remove range folders that are now empty.
        for dir in Set(ops.map { $0.to.deletingLastPathComponent() }) {
            if let items = try? fm.contentsOfDirectory(atPath: dir.path), items.filter({ $0 != ".DS_Store" }).isEmpty {
                try? fm.trashItem(at: dir, resultingItemURL: nil)
            }
        }
        return failed
    }
}


// MARK: - Analysis log: one line per track, so No BPM results can be looked into
//   ~/Library/Application Support/Tempo Sort/Logs/analysis.log   (Help → Show Logs Folder)

final class AnalysisLog: @unchecked Sendable {
    static let shared = AnalysisLog()
    private let lock = NSLock()
    let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tempo Sort/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("analysis.log")
    }()
    private let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()

    /// Tab-separated: time, result, ms, format, file, details.
    func write(_ file: URL, bpm: Double?, how: String, ms start: Date, window: Int? = nil) {
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let result = bpm.map { String(format: "%.1f", $0) } ?? "NO_BPM"
        var details = how
        if let window { details += " [window \(window)-\(window * 2)]" }
        append([stamp.string(from: Date()), result, "\(ms)ms", Self.format(file), file.path, details].joined(separator: "\t"))
    }

    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        // Keep it from growing forever: start over past 5 MB.
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.size] as? NSNumber)?.intValue ?? 0 > 5_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    /// "flac 44.1k 2ch 41.2MB"
    static func format(_ url: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        return "\(url.pathExtension.lowercased()) " + String(format: "%.1fMB", size / 1_000_000)
    }
}
