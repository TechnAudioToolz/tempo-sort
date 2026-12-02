import AVFoundation
import Accelerate

// BPM from the file's tag, or detected from the audio.
// Taken from Crate Sort for VLC (same detector, tuned on tagged dance tracks).
// This is the only file tied to Apple's audio frameworks: a Windows or Linux port swaps the
// decoding here (AVAudioFile) and keeps everything else in Core.

// MARK: - Reading the BPM tag (ID3 TBPM, iTunes tmpo, FLAC/Ogg BPM comments)

enum BPMTag {
    static func read(_ url: URL) async -> Double? { await readDetailed(url)?.0 }

    /// The BPM tag and which kind it was: ID3v2 (any file that has one), FLAC/Ogg comments,
    /// then whatever macOS reads (MP4/M4A "tmpo", ID3 in other places).
    static func readDetailed(_ url: URL) async -> (Double, String)? {
        if let v = ID3Reader.bpm(url), v.1.hasPrefix("ID3") { return v }
        if url.pathExtension.lowercased() == "flac", let v = flacBPM(url) { return (v, "FLAC BPM comment") }
        if let v = await assetBPM(url) { return (v, url.pathExtension.lowercased() == "m4a" || url.pathExtension.lowercased() == "mp4" ? "MP4 BPM tag" : "BPM tag") }
        if let v = ID3Reader.bpm(url) { return v }             // Serato's own tag, if nothing else
        return nil
    }

    static func assetBPM(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for f in formats {
            guard let items = try? await asset.loadMetadata(for: f) else { continue }
            for item in items {
                let id = item.identifier?.rawValue.lowercased() ?? ""
                let key = (item.key as? String)?.lowercased() ?? ""
                let isBPM = item.identifier == .id3MetadataBeatsPerMinute
                    || item.identifier == .iTunesMetadataBeatsPerMin
                    || key == "tbpm" || key == "tbp" || key == "bpm" || key == "tmpo" || id.hasSuffix("/bpm") || id.hasSuffix("/tbpm")
                guard isBPM else { continue }
                if let n = try? await item.load(.numberValue)?.doubleValue, n > 20, n < 400 { return n }
                if let s = try? await item.load(.stringValue), let n = number(s) { return n }
            }
        }
        return nil
    }

    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let n = Double(t.prefix { "0123456789.".contains($0) }), n > 20, n < 400 else { return nil }
        return n
    }

    /// Reads the VORBIS_COMMENT block of a FLAC file and looks for BPM= / TBPM= / TEMPO=.
    static func flacBPM(_ url: URL) -> Double? {
        flacComment(url, names: ["bpm", "tbpm", "tempo"]).flatMap(number)
    }

    /// The first Vorbis comment in a FLAC file with one of these names (lower case), e.g. ["initialkey", "key"].
    static func flacComment(_ url: URL, names: [String]) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let start = FLACRepair.streamStart(url), (try? h.seek(toOffset: UInt64(start) + 4)) != nil else { return nil }
        while true {
            guard let hdr = try? h.read(upToCount: 4), hdr.count == 4 else { return nil }
            let last = hdr[0] & 0x80 != 0, type = hdr[0] & 0x7F
            let len = Int(hdr[1]) << 16 | Int(hdr[2]) << 8 | Int(hdr[3])
            if type == 4 {
                guard let b = try? h.read(upToCount: len), b.count == len else { return nil }
                func u32(_ i: Int) -> Int { Int(b[i]) | Int(b[i+1]) << 8 | Int(b[i+2]) << 16 | Int(b[i+3]) << 24 }
                var i = 0
                guard b.count >= 4 else { return nil }
                i += 4 + u32(0)                               // vendor string
                guard i + 4 <= b.count else { return nil }
                let n = u32(i); i += 4
                for _ in 0..<n {
                    guard i + 4 <= b.count else { return nil }
                    let l = u32(i); i += 4
                    guard i + l <= b.count else { return nil }
                    let c = String(decoding: b[i..<i+l], as: UTF8.self); i += l
                    let parts = c.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, names.contains(parts[0].lowercased()) { return parts[1] }
                }
                return nil
            }
            guard (try? h.seek(toOffset: h.offsetInFile + UInt64(len))) != nil, !last else { return nil }
        }
    }
}

// MARK: - Detecting the BPM from the audio

enum BPMDetector {
    /// Decodes up to 40 s from the middle of the track, builds an onset (kick) envelope,
    /// and finds the beat period with a comb of autocorrelations.
    /// Finds the tempo within one octave, `low` ..< 2×`low` (a beat detector can't tell 85 from 170 on its own).
    nonisolated static func detect(_ url: URL, low: Double) -> Double? {
        var why = ""
        return detect(url, low: low, why: &why)
    }

    /// Same, and says what happened in `why` (for the analysis log and the No BPM tooltip).
    nonisolated static func detect(_ url: URL, low: Double, why: inout String) -> Double? {
        let range = (low: low, high: low * 2)
        var repaired: URL?
        defer { if let r = repaired { try? FileManager.default.removeItem(at: r) } }
        var file = try? AVAudioFile(forReading: url)
        if file == nil {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            if size < 4096 { why = "Broken file: only \(size) bytes, no audio in it"; return nil }
            if FileCheck.isAllZeros(url) { why = "Broken file: \(size / 1_000_000) MB of zeros, no audio (an unfinished download)"; return nil }
            // Apple's decoders give up on files other players read fine. Try a cleaned-up copy:
            // FLAC with an ID3 tag in front or damaged padding, or an M4A named .mp3 with an ID3 tag in front.
            if let fixed = FileCheck.repairedCopy(of: url, why: &why) {
                repaired = fixed
                file = try? AVAudioFile(forReading: fixed)
            }
            if file == nil {
                let ext = url.pathExtension.lowercased()
                if ["wma", "ogg", "opus"].contains(ext) { why = "macOS can't decode \(ext.uppercased()) files (a BPM tag or DJ app can still supply one)" }
                else if why.isEmpty { why = "macOS can't decode this file" } else { why += "; still can't decode it" }
                return nil
            }
        }
        guard let file else { return nil }
        let sr = file.processingFormat.sampleRate
        let total = file.length
        guard sr > 0, total > Int64(sr * 8) else {
            why = "Too short: \(sr > 0 ? String(format: "%.1f s", Double(total) / sr) : "no length") (needs 8 s)"; return nil
        }
        let want = min(total, AVAudioFramePosition(sr * 40))
        var note = ""
        guard let buf = FileCheck.readMiddle(file, frames: want, note: &note) else {
            why = "Couldn't read the audio (damaged in the middle?)"; return nil
        }
        if !note.isEmpty { why = why.isEmpty ? note : why + "; " + note }
        let n = Int(buf.frameLength)
        guard n > Int(sr * 6) else {
            why = (why.isEmpty ? "" : why + "; ") + String(format: "macOS's decoder stops after %.1f s (the file may be damaged; other players may still play it)", Double(n) / sr)
            return nil
        }

        // More slices of the track, so a breakdown in the middle doesn't decide the tempo
        // (TS_SEGMENTS=1 for the old single 40 s slice; default 3 slices of 30 s at 25%, 50%, 75%).
        let segCount = Int(ProcessInfo.processInfo.environment["TS_SEGMENTS"] ?? "") ?? 3
        var buffers: [AVAudioPCMBuffer] = [buf]
        if segCount > 1, Double(total) / sr > 120 {
            let len = AVAudioFramePosition(sr * 30)
            var extra: [AVAudioPCMBuffer] = []
            for f in [0.25, 0.5, 0.75] {
                file.framePosition = AVAudioFramePosition(Double(total) * f) - len / 2
                if let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(len)),
                   (try? file.read(into: b, frameCount: AVAudioFrameCount(len))) != nil, b.frameLength > AVAudioFrameCount(sr * 10) {
                    extra.append(b)
                }
            }
            if extra.count == 3 { buffers = extra }
        }
        let hop = max(1, Int(sr / 400)), fps = sr / Double(hop)

        /// Kick-weighted onset strength of one slice, ~400 values per second.
        func onsetOf(_ buf: AVAudioPCMBuffer) -> [Float] {
            let n = Int(buf.frameLength), chans = Int(buf.format.channelCount)
            guard let ch = buf.floatChannelData else { return [] }
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<chans { vDSP_vadd(mono, 1, ch[c], 1, &mono, 1, vDSP_Length(n)) }
            // Two bands: low (kick, < ~150 Hz) and full, via a simple one-pole low-pass.
            let a = Float(exp(-2 * Double.pi * 150 / sr))
            var low = [Float](repeating: 0, count: n)
            var y: Float = 0
            for i in 0..<n { y = (1 - a) * mono[i] + a * y; low[i] = y }
            let frames = n / hop
            func envelope(_ x: [Float]) -> [Float] {
                var e = [Float](repeating: 0, count: frames)
                x.withUnsafeBufferPointer { p in
                    for f in 0..<frames {
                        var s: Float = 0
                        vDSP_svesq(p.baseAddress! + f * hop, 1, &s, vDSP_Length(hop))
                        e[f] = log1p(1000 * s / Float(hop))
                    }
                }
                var o = [Float](repeating: 0, count: frames)          // rise in energy only
                for f in 1..<frames { o[f] = max(0, e[f] - e[f - 1]) }
                var mean: Float = 0
                vDSP_meanv(o, 1, &mean, vDSP_Length(frames))
                var neg = -mean
                vDSP_vsadd(o, 1, &neg, &o, 1, vDSP_Length(frames))
                return o
            }
            let oLow = envelope(low), oAll = envelope(mono)
            var onset = [Float](repeating: 0, count: frames)
            var two: Float = 2
            vDSP_vsma(oLow, 1, &two, oAll, 1, &onset, 1, vDSP_Length(frames))
            return onset
        }
        let onsets = buffers.map(onsetOf).filter { $0.count > 400 }
        guard !onsets.isEmpty else { why = "Couldn't read the audio"; return nil }
        let frames = onsets.map(\.count).min()!

        // Autocorrelation at a lag, averaged over the slices (fractional lags interpolated).
        func acf(_ lag: Int) -> Float {
            var total: Float = 0
            for onset in onsets {
                let fr = onset.count
                guard lag > 0, lag < fr else { continue }
                var r: Float = 0
                onset.withUnsafeBufferPointer { p in vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &r, vDSP_Length(fr - lag)) }
                total += r / Float(fr - lag)
            }
            return total / Float(onsets.count)
        }
        func acfF(_ lag: Double) -> Float {
            let l = Int(lag), f = Float(lag - Double(l))
            return acf(l) * (1 - f) + acf(l + 1) * f
        }

        let combN = 8, sigma = 0.9
        // Score each tempo with a comb of 1x..8x the beat period (long combs pin the tempo down),
        // gently favouring club tempos around 128 so a 3-beat or half-time pattern doesn't win.
        func score(_ bpm: Double) -> Float {
            let period = fps * 60 / bpm
            var s: Float = 0
            for k in 1...combN where period * Double(k) < Double(frames) * 0.6 {
                s += acfF(period * Double(k)) / Float(k).squareRoot()
            }
            let x = log2(bpm / 128) / sigma
            return s * Float(exp(-0.5 * x * x))
        }
        var best = 0.0, bestScore: Float = -.infinity
        var bpm = range.low
        while bpm < range.high {
            let s = score(bpm)
            if s > bestScore { bestScore = s; best = bpm }
            bpm += 0.05
        }
        guard best > 0, bestScore > 0 else { why = "No steady beat found (ambient, beatless or very quiet)"; return nil }
        // A 3-beat pattern can beat the real 4/4 pulse: if 1.5x (or 4/3x) the tempo scores almost
        // as well and is closer to club tempo, it's the real one. Search near it for the exact peak.
        let keep: Float = 0.7     // tuned on tagged tracks
        for ratio in [1.5, 4.0 / 3.0] {
            let c = best * ratio
            guard c < range.high, abs(log2(c / 128)) < abs(log2(best / 128)) else { continue }
            var cb = c, cs: Float = -.infinity
            var b = c - 1.5
            while b <= c + 1.5 { let s = score(b); if s > cs { cs = s; cb = b }; b += 0.05 }
            if cs >= bestScore * keep { best = cb; bestScore = cs; break }
        }
        // Most dance music sits on whole numbers.
        let whole = best.rounded()
        why = (why.isEmpty ? "" : why + "; ") + String(format: "detected (score %.3g)", bestScore)
        return abs(best - whole) <= 0.35 ? whole : (best * 10).rounded() / 10
    }
}



// MARK: - Files Apple's decoders refuse or can't seek in

enum FileCheck {
    /// The first 1 MB is all zeros: space reserved by a download that never finished.
    static func isAllZeros(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 1_000_000), !d.isEmpty else { return false }
        try? h.close()
        return !d.contains { $0 != 0 }
    }

    /// A temporary copy macOS can decode, or nil.
    static func repairedCopy(of url: URL, why: inout String) -> URL? {
        if let fixed = FLACRepair.cleanCopy(of: url, why: &why) { return fixed }
        // ID3 tag in front of something that isn't MP3 (often an M4A renamed to .mp3).
        guard let h = try? FileHandle(forReadingFrom: url), let head = try? h.read(upToCount: 10), head.count == 10,
              head.prefix(3) == Data("ID3".utf8) else { return nil }
        let size = head[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) } + 10 + (head[5] & 0x10 != 0 ? 10 : 0)
        try? h.seek(toOffset: UInt64(size))
        guard let body = try? h.readToEnd(), body.count > 12 else { try? h.close(); return nil }
        try? h.close()
        let ext: String
        if body[4..<8] == Data("ftyp".utf8) { ext = "m4a"; why = "M4A named .\(url.pathExtension) with an ID3 tag in front" }
        else if body.prefix(4) == Data("RIFF".utf8) { ext = "wav"; why = "WAV with an ID3 tag in front" }
        else if body.prefix(4) == Data("FORM".utf8) { ext = "aiff"; why = "AIFF with an ID3 tag in front" }
        else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        do { try body.write(to: tmp) } catch { return nil }
        return tmp
    }

    /// Reads `frames` from the middle. Some files (often MP3s with a bad header) can't jump there,
    /// so then it reads from the start up to the middle, or takes what it can get.
    static func readMiddle(_ file: AVAudioFile, frames want: AVAudioFramePosition, note: inout String) -> AVAudioPCMBuffer? {
        let fmt = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(want)) else { return nil }
        let start = max(0, (file.length - want) / 2)
        file.framePosition = start
        if (try? file.read(into: buf, frameCount: AVAudioFrameCount(want))) != nil, buf.frameLength > 0 { return buf }

        // Walk from the start, keeping the last `want` frames read before the middle (or before it breaks).
        file.framePosition = 0
        let chunk: AVAudioFrameCount = 65536
        guard let c = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return nil }
        var ring: [[Float]] = Array(repeating: [], count: Int(fmt.channelCount))
        var read: AVAudioFramePosition = 0
        while read < start + want {
            guard (try? file.read(into: c, frameCount: chunk)) != nil, c.frameLength > 0 else { break }
            for ch in 0..<ring.count {
                ring[ch].append(contentsOf: UnsafeBufferPointer(start: c.floatChannelData![ch], count: Int(c.frameLength)))
                if ring[ch].count > Int(want) { ring[ch].removeFirst(ring[ch].count - Int(want)) }
            }
            read += AVAudioFramePosition(c.frameLength)
        }
        let n = ring.first?.count ?? 0
        guard n > 0 else { return nil }
        for ch in 0..<ring.count { ring[ch].withUnsafeBufferPointer { buf.floatChannelData![ch].update(from: $0.baseAddress!, count: n) } }
        buf.frameLength = AVAudioFrameCount(n)
        note = read < start ? String(format: "file breaks at %.0f s, used the audio before that", Double(read) / fmt.sampleRate)
                            : "couldn't jump to the middle, read from the start"
        return buf
    }
}

// MARK: - FLAC files Apple's decoder refuses

enum FLACRepair {
    /// Where "fLaC" starts: 0 normally, later if an ID3 tag was put in front.
    static func streamStart(_ url: URL) -> Int? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 10), head.count == 10 else { return nil }
        if head.prefix(4) == Data("fLaC".utf8) { return 0 }
        if head.prefix(3) == Data("ID3".utf8) {
            // ID3v2 size: 4 syncsafe bytes, plus 10 for the header (and 10 more for a footer).
            let size = head[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) } + 10 + (head[5] & 0x10 != 0 ? 10 : 0)
            try? h.seek(toOffset: UInt64(size))
            if let m = try? h.read(upToCount: 4), m == Data("fLaC".utf8) { return size }
        }
        return nil
    }

    /// Writes a temporary copy with only "fLaC", STREAMINFO and the audio frames. Nil if it can't.
    static func cleanCopy(of url: URL, why: inout String) -> URL? {
        guard url.pathExtension.lowercased() == "flac" else { return nil }
        guard let start = streamStart(url), let data = try? Data(contentsOf: url, options: .alwaysMapped) else {
            why = "Not a readable FLAC stream"; return nil
        }
        var notes: [String] = []
        if start > 0 { notes.append("ID3 tag in front of the FLAC data") }
        var i = start + 4
        guard i + 4 + 34 <= data.count, data[i] & 0x7F == 0 else { why = "FLAC without STREAMINFO"; return nil }
        let streamInfo = data[(i + 4)..<(i + 4 + 34)]
        // Walk the metadata blocks while they look sane.
        var sane = true
        while i + 4 <= data.count {
            let h = data[i], len = Int(data[i + 1]) << 16 | Int(data[i + 2]) << 8 | Int(data[i + 3])
            let type = h & 0x7F
            if type > 6 && type != 127 || (type == 0 && i > start + 4) { sane = false; break }
            i += 4 + len
            if h & 0x80 != 0 { break }
        }
        if !sane { notes.append("damaged metadata after the tags") }
        // Audio starts at the first frame sync (FF F8 / FF F9) from here.
        var j = i
        while j + 1 < data.count {
            if data[j] == 0xFF, data[j + 1] & 0xFE == 0xF8 { break }
            j += 1
        }
        guard j + 1 < data.count else { why = "No audio frames found"; return nil }
        if j > i { notes.append("\(j - i) junk bytes before the audio") }
        if notes.isEmpty { notes.append("unknown problem") }
        var out = Data("fLaC".utf8)
        out.append(contentsOf: [0x80, 0, 0, 34])          // STREAMINFO, marked as the last block
        out.append(streamInfo)
        out.append(data[j...])
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
        do { try out.write(to: tmp) } catch { why = "Couldn't write a repaired copy"; return nil }
        why = "Repaired FLAC: " + notes.joined(separator: ", ")
        return tmp
    }
}

// MARK: - ID3v2 (2.2, 2.3, 2.4) read directly: TBPM/TBP, and Serato's "Serato Autotags" frame.
// Finds the tag at the start of MP3/FLAC files and inside WAV ("id3 " chunk) and AIFF ("ID3 " chunk).

enum ID3Reader {
    /// The text of one ID3 text frame ("TKEY", "TBPM"…), or nil.
    static func text(_ url: URL, frame want: String) -> String? {
        var found: String?
        _ = walk(url) { id, body in
            if id == want || (want == "TKEY" && id == "TKE") { found = text(body); return true }
            return false
        }
        return found.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// (bpm, where it came from) or nil.
    static func bpm(_ url: URL) -> (Double, String)? {
        var result: (Double, String)?, serato: Double?, version = 0
        version = walk(url) { id, body in
            if id == "TBPM" || id == "TBP", let v = BPMTag.number(text(body)) { result = (v, ""); return true }
            if id == "GEOB" || id == "GEO", serato == nil { serato = seratoAutotags(body) }
            return false
        }
        if let r = result { return (r.0, "ID3v2.\(version) BPM tag") }
        return serato.map { ($0, "Serato's tag in the file") }
    }

    /// Calls `visit` with each frame's id and body until it returns true. Returns the ID3 version (0 if none).
    @discardableResult
    static func walk(_ url: URL, _ visit: (String, Data) -> Bool) -> Int {
        guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 12), head.count == 12 else { return 0 }
        var tagStart: UInt64?
        if head.prefix(3) == Data("ID3".utf8) { tagStart = 0 }
        else if head.prefix(4) == Data("RIFF".utf8) || head.prefix(4) == Data("FORM".utf8) {
            let little = head.prefix(4) == Data("RIFF".utf8)
            var pos: UInt64 = 12
            while (try? h.seek(toOffset: pos)) != nil, let c = try? h.read(upToCount: 8), c.count == 8 {
                let id = String(decoding: c.prefix(4), as: UTF8.self).lowercased()
                let b = [UInt64](c[4..<8].map { UInt64($0) })
                let size = little ? b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24 : b[3] | b[2] << 8 | b[1] << 16 | b[0] << 24
                if id == "id3 " { tagStart = pos + 8; break }
                pos += 8 + size + (size & 1)
            }
        }
        guard let start = tagStart, (try? h.seek(toOffset: start)) != nil,
              let hdr = try? h.read(upToCount: 10), hdr.count == 10, hdr.prefix(3) == Data("ID3".utf8) else { return 0 }
        let ver = Int(hdr[3]), flags = hdr[5]
        let size = hdr[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
        guard ver >= 2, ver <= 4, size > 0, size < 50_000_000, var tag = try? h.read(upToCount: size) else { return 0 }
        if flags & 0x80 != 0, ver < 4 { tag = unsync(tag) }
        var i = 0
        if flags & 0x40 != 0, ver >= 3, tag.count >= 4 {          // extended header
            let n = ver == 4 ? tag[0...3].reduce(0) { $0 << 7 | Int($1 & 0x7F) } : Int(tag[0]) << 24 | Int(tag[1]) << 16 | Int(tag[2]) << 8 | Int(tag[3]) + 4
            i = n
        }
        let idLen = ver == 2 ? 3 : 4, hLen = ver == 2 ? 6 : 10
        while i + hLen <= tag.count {
            let id = String(decoding: tag[i..<i + idLen], as: UTF8.self)
            guard id.first?.isLetter == true || id.first?.isNumber == true, id.first != "\0" else { break }
            let n: Int
            if ver == 2 { n = Int(tag[i + 3]) << 16 | Int(tag[i + 4]) << 8 | Int(tag[i + 5]) }
            else if ver == 4 { n = tag[(i + 4)...(i + 7)].reduce(0) { $0 << 7 | Int($1 & 0x7F) } }
            else { n = Int(tag[i + 4]) << 24 | Int(tag[i + 5]) << 16 | Int(tag[i + 6]) << 8 | Int(tag[i + 7]) }
            let body0 = i + hLen, body1 = min(tag.count, body0 + n)
            guard n > 0, body0 < body1 else { break }
            var body = tag.subdata(in: body0..<body1)
            if ver == 4, tag[i + 9] & 0x02 != 0 { body = unsync(body) }
            if visit(id, body) { break }
            i = body1
        }
        return ver
    }

    static func unsync(_ d: Data) -> Data {
        var out = Data(capacity: d.count), prevFF = false
        for b in d { if prevFF && b == 0 { prevFF = false; continue }; out.append(b); prevFF = b == 0xFF }
        return out
    }

    /// A text frame: encoding byte, then the string.
    static func text(_ b: Data) -> String {
        guard let enc = b.first else { return "" }
        let s = b.dropFirst()
        let str: String
        switch enc {
        case 1: str = String(data: s, encoding: .utf16) ?? ""
        case 2: str = String(data: s, encoding: .utf16BigEndian) ?? ""
        case 3: str = String(decoding: s, as: UTF8.self)
        default: str = String(data: s, encoding: .isoLatin1) ?? ""
        }
        return str.trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
    }

    /// GEOB "Serato Autotags": encoding, MIME\0, file name\0, "Serato Autotags"\0, then 2 bytes and "128.00\0…".
    static func seratoAutotags(_ b: Data) -> Double? {
        guard let r = b.range(of: Data("Serato Autotags".utf8)) else { return nil }
        var j = r.upperBound
        while j < b.count, b[j] == 0 { j += 1 }
        j += 2                                                   // version bytes
        guard j < b.count else { return nil }
        let rest = b[j...].prefix { $0 != 0 }
        return BPMTag.number(String(decoding: rest, as: UTF8.self))
    }
}
