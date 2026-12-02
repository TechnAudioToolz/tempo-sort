import Foundation
import AVFoundation
import Accelerate

// Musical keys, always shown in Camelot (8A = A minor, 8B = C major).
// Read in the same order as BPM: the file's tag, the file name, DJ apps, then detection from the audio.

struct CamelotKey: Hashable, Codable, Comparable, Sendable {
    let number: Int      // 1…12
    let minor: Bool      // A = minor, B = major

    var text: String { "\(number)\(minor ? "A" : "B")" }
    var sortValue: Int { number * 2 + (minor ? 0 : 1) }
    static func < (a: Self, b: Self) -> Bool { a.sortValue < b.sortValue }

    /// From a pitch class (0 = C … 11 = B) and mode.
    init(pitchClass pc: Int, minor: Bool) {
        let fifths = (pc * 7) % 12
        self.number = ((fifths + (minor ? 4 : 7)) % 12) + 1
        self.minor = minor
    }
    init?(number: Int, minor: Bool) {
        guard (1...12).contains(number) else { return nil }
        self.number = number; self.minor = minor
    }

    /// "C minor" style name, for tooltips.
    var musicalName: String {
        let names = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        for pc in 0..<12 where CamelotKey(pitchClass: pc, minor: minor) == self {
            return names[pc] + (minor ? " minor" : " major")
        }
        return text
    }

    /// Understands Camelot (8A), Open Key (1m, 12d) and musical names (Am, A minor, F#m, Bbmin, E♭, Dbmaj).
    static func parse(_ raw: String) -> CamelotKey? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        guard !s.isEmpty, s.count <= 14 else { return nil }
        if let m = s.range(of: #"^0?(\d{1,2})\s*([ABab])$"#, options: .regularExpression) {
            let t = String(s[m]); let n = Int(t.filter(\.isNumber))!
            return CamelotKey(number: n, minor: t.last!.uppercased() == "A")
        }
        if let m = s.range(of: #"^0?(\d{1,2})\s*([dmDM])$"#, options: .regularExpression) {      // Open Key
            let t = String(s[m]); let n = Int(t.filter(\.isNumber))!
            guard (1...12).contains(n) else { return nil }
            return CamelotKey(number: ((n + 6) % 12) + 1, minor: t.last!.lowercased() == "m")
        }
        s = s.replacingOccurrences(of: " ", with: "")
        guard let first = s.first?.uppercased(), let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][first] else { return nil }
        var rest = s.dropFirst()
        var pc = base
        if rest.first == "#" { pc += 1; rest = rest.dropFirst() } else if rest.first == "b" { pc -= 1; rest = rest.dropFirst() }
        let minor: Bool
        switch rest.lowercased() {
        case "", "maj", "major", "dur": minor = false
        case "m", "min", "minor", "moll", "-": minor = true
        default: return nil
        }
        return CamelotKey(pitchClass: (pc + 12) % 12, minor: minor)
    }

    /// A Camelot key at the start of a file name: "8A - 126 - Artist - Title.mp3", "08B_Artist…".
    static func fromFileName(_ name: String) -> CamelotKey? {
        guard let r = name.range(of: #"^\s*0?(1[0-2]|[1-9])([ABab])(?![0-9A-Za-z])"#, options: .regularExpression) else { return nil }
        return parse(String(name[r]))
    }
}

enum KeyOrigin: String, Codable, Sendable { case tag, fileName, library, detected }

// MARK: - Reading key tags

enum KeyTag {
    /// The key from the file's tags: ID3 TKEY, FLAC/Ogg INITIALKEY/KEY, MP4 "initialkey".
    static func read(_ url: URL) async -> (CamelotKey, String)? {
        if let raw = ID3Reader.text(url, frame: "TKEY"), let k = CamelotKey.parse(raw) { return (k, "ID3 key tag (\(raw))") }
        if url.pathExtension.lowercased() == "flac", let raw = BPMTag.flacComment(url, names: ["initialkey", "key"]),
           let k = CamelotKey.parse(raw) { return (k, "FLAC key comment (\(raw))") }
        let asset = AVURLAsset(url: url)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for f in formats {
            guard let items = try? await asset.loadMetadata(for: f) else { continue }
            for item in items {
                let id = item.identifier?.rawValue.lowercased() ?? ""
                let key = (item.key as? String)?.lowercased() ?? ""
                guard key == "tkey" || key == "initialkey" || id.hasSuffix("initialkey") || id.hasSuffix("/tkey") else { continue }
                if let raw = try? await item.load(.stringValue), let k = CamelotKey.parse(raw) { return (k, "key tag (\(raw))") }
            }
        }
        return nil
    }
}

// MARK: - Detecting the key from the audio
//
// Chroma: how much of each of the 12 pitch classes the track has, from FFTs of three 20 s slices
// (25%, 50%, 75%), weighted towards the bass and mids where the harmony lives. Then the closest of 24
// key profiles (major and minor, every root). Confidence is how clearly the best key beats the runner-up.

enum KeyDetector {
    /// Krumhansl–Kessler profiles (major, minor), and Temperley's, chosen with TS_KEYPROFILE.
    static let profiles: [String: ([Double], [Double])] = [
        "kk": ([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
               [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]),
        "temperley": ([5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0],
                      [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0]),
        // Shaped for electronic music: strong root, fifth and minor third, little else.
        "edm": ([7.0, 1.0, 3.0, 1.0, 4.0, 3.5, 1.0, 5.5, 1.0, 3.0, 1.0, 2.0],
                [7.0, 1.0, 3.0, 5.5, 1.0, 3.5, 1.0, 5.0, 3.5, 1.0, 3.0, 1.0]),
    ]

    static func detect(_ url: URL, why: inout String) -> (CamelotKey, Double)? {
        var repaired: URL?
        defer { if let r = repaired { try? FileManager.default.removeItem(at: r) } }
        var file = try? AVAudioFile(forReading: url)
        if file == nil, let fixed = FileCheck.repairedCopy(of: url, why: &why) { repaired = fixed; file = try? AVAudioFile(forReading: fixed) }
        guard let file else { why = "can't decode"; return nil }
        let sr = file.processingFormat.sampleRate
        let total = file.length
        guard sr > 0, total > AVAudioFramePosition(sr * 8) else { why = "too short"; return nil }

        // Slices: three of 20 s on longer tracks, else the middle.
        let len = AVAudioFramePosition(sr * 20)
        let sliceCount = Int(ProcessInfo.processInfo.environment["TS_KEYSLICES"] ?? "") ?? 3
        let spots: [Double] = sliceCount >= 5 ? [0.15, 0.3, 0.45, 0.6, 0.75, 0.9].prefix(sliceCount).map { $0 } : [0.25, 0.5, 0.75]
        let starts: [AVAudioFramePosition] = Double(total) / sr > 90
            ? spots.map { AVAudioFramePosition(Double(total) * $0) - len / 2 }
            : [max(0, (total - min(total, len)) / 2)]
        var chroma = [Double](repeating: 0, count: 12)
        var used = 0
        for st in starts {
            file.framePosition = max(0, st)
            let want = AVAudioFrameCount(min(len, total - max(0, st)))
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: want),
                  (try? file.read(into: buf, frameCount: want)) != nil, buf.frameLength > AVAudioFrameCount(sr * 4) else { continue }
            add(buf, sr: sr, into: &chroma)
            used += 1
        }
        if used == 0 {                                   // couldn't jump: read from the start
            var note = ""
            if let buf = FileCheck.readMiddle(file, frames: min(total, AVAudioFramePosition(sr * 40)), note: &note) {
                add(buf, sr: sr, into: &chroma); used = 1
            }
        }
        guard used > 0, chroma.reduce(0, +) > 0 else { why = "no audio"; return nil }

        let name = ProcessInfo.processInfo.environment["TS_KEYPROFILE"] ?? "edm"      // best of three on the test set
        let (maj, min) = profiles[name] ?? profiles["edm"]!
        var scores: [(CamelotKey, Double)] = []
        for root in 0..<12 {
            let rotated = (0..<12).map { chroma[($0 + root) % 12] }
            scores.append((CamelotKey(pitchClass: root, minor: false), pearson(rotated, maj)))
            scores.append((CamelotKey(pitchClass: root, minor: true), pearson(rotated, min)))
        }
        scores.sort { $0.1 > $1.1 }
        let best = scores[0], second = scores[1]
        let confidence = best.1 - second.1
        why = String(format: "detected (confidence %.3f)", confidence)
        return (best.0, confidence)
    }

    /// Adds one slice's chroma. FFT 8192 (~5 Hz bins), hop 4096, 55–2000 Hz, each bin to its nearest pitch class.
    static func add(_ buf: AVAudioPCMBuffer, sr: Double, into chroma: inout [Double]) {
        guard let ch = buf.floatChannelData else { return }
        let n = Int(buf.frameLength), chans = Int(buf.format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<chans { vDSP_vadd(mono, 1, ch[c], 1, &mono, 1, vDSP_Length(n)) }
        let env = ProcessInfo.processInfo.environment
        let log2n = vDSP_Length(Int(env["TS_KEYLOG2"] ?? "") ?? 14)            // 16384-point FFT (~2.7 Hz bins)
        let size = 1 << Int(log2n), hop = size / 2
        let fmin = Double(env["TS_KEYFMIN"] ?? "") ?? 80, fmax = Double(env["TS_KEYFMAX"] ?? "") ?? 1600
        let tol = Double(env["TS_KEYTOL"] ?? "") ?? 0.3
        let harmonic = (env["TS_KEYHARM"] ?? "1") == "1"
        guard n > size, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        // Which pitch class each bin belongs to, and a weight favouring bass and mids.
        let binHz = sr / Double(size)
        var binPC = [Int](repeating: -1, count: size / 2), binW = [Float](repeating: 0, count: size / 2)
        for b in 1..<(size / 2) {
            let f = Double(b) * binHz
            guard f >= fmin, f <= fmax else { continue }
            let midi = 69 + 12 * log2(f / 440)
            let nearest = midi.rounded()
            guard abs(midi - nearest) < tol else { continue }      // skip bins between notes
            binPC[b] = ((Int(nearest) % 12) + 12) % 12
            binW[b] = Float(f < 400 ? 1.0 : 400 / f)
        }
        var frame = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: size / 2), imag = [Float](repeating: 0, count: size / 2)
        var mags = [Float](repeating: 0, count: size / 2)
        var start = 0
        while start + size <= n {
            vDSP_vmul(Array(mono[start..<start + size]), 1, window, 1, &frame, 1, vDSP_Length(size))
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(size / 2))
                }
            }
            // Per frame: log-compressed, normalised, so loud moments don't drown out the rest.
            if harmonic {
                // A note's 3rd harmonic sounds a fifth above it and makes keys read a fifth too high:
                // take out part of each bin that sits at 3x a stronger lower bin.
                for b in stride(from: size / 2 - 1, to: 2, by: -1) where b % 3 == 0 {
                    let f0 = mags[b / 3]
                    if f0 > mags[b] * 0.5 { mags[b] = max(0, mags[b] - 0.6 * f0) }
                }
            }
            var frameChroma = [Double](repeating: 0, count: 12)
            for b in 1..<(size / 2) where binPC[b] >= 0 { frameChroma[binPC[b]] += Double(log1p(mags[b]) * binW[b]) }
            let sum = frameChroma.reduce(0, +)
            if sum > 0 { for i in 0..<12 { chroma[i] += frameChroma[i] / sum } }
            start += hop
        }
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<12 { num += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
        return da > 0 && db > 0 ? num / (da * db).squareRoot() : 0
    }
}


// MARK: - Remembering detected keys (tags, file names and DJ apps are re-read each scan)

final class KeyCache: @unchecked Sendable {
    struct Entry: Codable { var size: Int64; var modified: Double; var key: CamelotKey; var conf: Double; var note: String }
    static let shared = KeyCache()
    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tempo Sort", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("key-cache.json")
    }()
    init() { if let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e } }
    private static func stamp(_ u: URL) -> (Int64, Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: u.path),
              let s = (a[.size] as? NSNumber)?.int64Value, let m = a[.modificationDate] as? Date else { return nil }
        return (s, m.timeIntervalSince1970)
    }
    func get(_ u: URL) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[u.path], let (s, m) = Self.stamp(u), e.size == s, e.modified == m else { return nil }
        return e
    }
    func set(_ u: URL, key: CamelotKey, conf: Double, note: String) {
        guard let (s, m) = Self.stamp(u) else { return }
        lock.lock(); entries[u.path] = Entry(size: s, modified: m, key: key, conf: conf, note: note); lock.unlock()
    }
    func moved(from: URL, to: URL) { lock.lock(); if let e = entries.removeValue(forKey: from.path) { entries[to.path] = e }; lock.unlock() }
    func save() {
        lock.lock(); let snap = entries; lock.unlock()
        if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: .atomic) }
    }
    func clear() { lock.lock(); entries = [:]; lock.unlock(); try? FileManager.default.removeItem(at: url) }
}

struct KeyResult: Sendable {
    var key: CamelotKey?
    var origin: KeyOrigin?
    var note: String
    var conf: Double?
}

enum KeyFinder {
    /// 1. Mixed In Key-style file name ("8A - …")  2. the file's key tag  3. a DJ app's library  4. detection.
    /// The file name goes first: on the library we tested, key tags (mostly written by Traktor) disagreed with
    /// those names more than half the time, and Mixed In Key is the more careful analyser.
    static func key(for url: URL, useTags: Bool, useLibraries: Bool) async -> KeyResult {
        if let k = CamelotKey.fromFileName(url.lastPathComponent) { return KeyResult(key: k, origin: .fileName, note: "From the file name") }
        if useTags, let (k, kind) = await KeyTag.read(url) { return KeyResult(key: k, origin: .tag, note: "From the file: \(kind)") }
        if useLibraries, let (k, app) = DJLibraries.shared.key(url) { return KeyResult(key: k, origin: .library, note: "From \(app)'s library") }
        if let e = KeyCache.shared.get(url) { return KeyResult(key: e.key, origin: .detected, note: e.note, conf: e.conf) }
        var why = ""
        guard let (k, conf) = KeyDetector.detect(url, why: &why) else { return KeyResult(note: "No key: \(why)") }
        KeyCache.shared.set(url, key: k, conf: conf, note: why)
        return KeyResult(key: k, origin: .detected, note: why, conf: conf)
    }
}
