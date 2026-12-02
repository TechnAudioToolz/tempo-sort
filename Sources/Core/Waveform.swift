import Foundation
import AVFoundation
import CryptoKit

// Waveform overviews: 400 slices per track, each with its loudness and how much of it is bass, mids
// and highs (for colour). Made only when asked (it decodes the whole track), then saved, so each track
// is analysed once. About 1.6 KB per track.

struct Waveform: Sendable, Equatable {
    static let slices = 400
    var peak: [UInt8]      // 0…255 loudness per slice
    var low: [UInt8]       // share of bass (< 200 Hz)
    var mid: [UInt8]       // share of mids (200 Hz – 2 kHz)
    var high: [UInt8]      // share of highs (> 2 kHz)

    var data: Data { Data(peak + low + mid + high) }
    init(peak: [UInt8], low: [UInt8], mid: [UInt8], high: [UInt8]) { self.peak = peak; self.low = low; self.mid = mid; self.high = high }
    init?(data d: Data) {
        let n = Self.slices
        guard d.count == n * 4 else { return nil }
        let b = [UInt8](d)
        peak = Array(b[0..<n]); low = Array(b[n..<2 * n]); mid = Array(b[2 * n..<3 * n]); high = Array(b[3 * n..<4 * n])
    }
}

enum WaveformAnalyzer {
    /// Decodes the whole file once, in chunks. Nil if macOS can't decode it.
    static func analyze(_ url: URL) -> Waveform? {
        var repaired: URL?
        defer { if let r = repaired { try? FileManager.default.removeItem(at: r) } }
        var file = try? AVAudioFile(forReading: url)
        if file == nil { var why = ""; if let fixed = FileCheck.repairedCopy(of: url, why: &why) { repaired = fixed; file = try? AVAudioFile(forReading: fixed) } }
        guard let file, file.length > 0 else { return nil }
        let sr = file.processingFormat.sampleRate
        let total = Int(file.length), n = Waveform.slices
        let perSlice = max(1, total / n)
        var peak = [Float](repeating: 0, count: n), sq = [Float](repeating: 0, count: n), cnt = [Float](repeating: 0, count: n)
        var eL = [Float](repeating: 0, count: n)
        var eM = [Float](repeating: 0, count: n), eH = [Float](repeating: 0, count: n)
        // One-pole filters: low < 200 Hz, low+mid < 2 kHz; mid = (<2k) − (<200); high = all − (<2k).
        let aLow = Float(exp(-2 * Double.pi * 200 / sr)), aMid = Float(exp(-2 * Double.pi * 2000 / sr))
        var yL: Float = 0, yM: Float = 0
        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return nil }
        let chans = Int(file.processingFormat.channelCount)
        var pos = 0
        file.framePosition = 0
        while pos < total {
            guard (try? file.read(into: buf, frameCount: chunk)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { break }
            let len = Int(buf.frameLength)
            for i in 0..<len {
                var x: Float = 0
                for c in 0..<chans { x += ch[c][i] }
                x /= Float(chans)
                yL = (1 - aLow) * x + aLow * yL
                yM = (1 - aMid) * x + aMid * yM
                let s = min(n - 1, (pos + i) / perSlice)
                let ax = abs(x)
                if ax > peak[s] { peak[s] = ax }
                sq[s] += x * x; cnt[s] += 1
                let m = yM - yL, h = x - yM
                eL[s] += yL * yL; eM[s] += m * m; eH[s] += h * h
            }
            pos += len
        }
        guard pos > 0 else { return nil }
        // Height = loudness (RMS) relative to the loudest slice, on a curve, so breakdowns and drops show.
        let rms = (0..<n).map { cnt[$0] > 0 ? (sq[$0] / cnt[$0]).squareRoot() : 0 }
        let top = max(rms.max() ?? 1, 0.0001)
        var P = [UInt8](repeating: 0, count: n), L = P, M = P, H = P
        for s in 0..<n {
            P[s] = UInt8(min(255, pow(rms[s] / top, 1.6) * 255))
            // Weight the bands so a typical mix isn't all bass: highs and mids carry less energy.
            let l = eL[s], m = eM[s] * 3, h = eH[s] * 8, sum = l + m + h
            if sum > 0 { L[s] = UInt8(255 * l / sum); M[s] = UInt8(255 * m / sum); H[s] = UInt8(255 * h / sum) }
        }
        return Waveform(peak: P, low: L, mid: M, high: H)
    }
}

/// Saved waveforms: one small file each in Application Support/Tempo Sort/Waveforms, named by the
/// file's path, size and modification date, so a changed file is analysed again.
enum WaveformStore {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tempo Sort/Waveforms", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func cacheURL(_ url: URL) -> URL? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.int64Value, let m = a[.modificationDate] as? Date else { return nil }
        let key = "\(url.lastPathComponent)|\(size)|\(m.timeIntervalSince1970)"      // name, not path: survives a move
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(hash + ".wave")
    }

    static func load(_ url: URL) -> Waveform? {
        guard let c = cacheURL(url), let d = try? Data(contentsOf: c) else { return nil }
        return Waveform(data: d)
    }

    static func save(_ w: Waveform, for url: URL) {
        guard let c = cacheURL(url) else { return }
        try? w.data.write(to: c, options: .atomic)
    }

    static func clear() { try? FileManager.default.removeItem(at: dir); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
}
