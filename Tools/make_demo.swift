// Makes royalty-free demo tracks (synthesized loops at known tempos and keys) for screenshots and testing.
//   swift Tools/make_demo.swift "<output folder>"
import Foundation
import AVFoundation

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Demo Tracks", isDirectory: true)
let sr = 44100.0

// (subfolder, name, bpm, seconds, extension, key root as MIDI note, minor?, AAC kbps). All names are made up.
// Keys in Camelot: A minor 8A, F minor 4A, C 8B, G minor 6A, D minor 7A, E minor 9A, B minor 10A,
// F# minor 11A, D 10B, G 9B, C minor 5A, Bb minor 3A, A 11B, E 12B, Eb minor 2A.
let tracks: [(String, String, Double, Double, String, Int, Bool, Int)] = [
    ("", "Lumen Drift - Harbor Lights (Extended Mix)", 124, 24, "flac", 57, true, 0),
    ("", "Velvet Static - Night Bus", 92, 24, "wav", 53, true, 0),
    ("", "Orrin Vale - Paper Satellites", 128, 24, "flac", 60, false, 0),
    ("", "Kiko Marsh - Slow Tide", 86, 24, "aiff", 55, true, 0),
    ("", "Quiet Engine - Low Orbit (Dub)", 118, 24, "m4a", 50, true, 128),
    ("Promos", "Sable Arcade - Glass Hours", 126, 24, "flac", 52, true, 0),
    ("Promos", "Tamsin Rook - Afterglow Avenue", 104, 24, "wav", 59, true, 0),
    ("Promos", "Noor Atlas - Copper Sky (Club Mix)", 132, 24, "flac", 54, true, 0),
    ("Promos", "Fenwick Hale - Static Bloom", 145, 24, "flac", 50, false, 0),
    ("Promos/Week 2", "Pell Moreau - Signal Fires", 122, 24, "aiff", 55, false, 0),
    ("Promos/Week 2", "Juniper Coil - Undertow", 98, 24, "flac", 48, true, 0),
    ("Promos/Week 2", "Ardent Folk - Riverlight", 112, 24, "m4a", 58, true, 128),
    ("Old Crate", "Marlo Finch - Second Wind", 138, 24, "wav", 57, false, 0),
    ("Old Crate", "Ivo Brandt - Tin Roof Rain", 96, 24, "flac", 52, false, 0),
    ("Old Crate", "Calder Ray - Long Way Home", 150, 24, "flac", 51, true, 0),
    ("Old Crate", "riser fx 03", 128, 4, "wav", 57, true, 0),          // too short for a BPM or key
]

var rng = SystemRandomNumberGenerator()
func render(bpm: Double, seconds: Double, root: Int, minor: Bool) -> [Float] {
    let n = Int(sr * seconds)
    var x = [Float](repeating: 0, count: n)
    let beat = 60 / bpm
    func hz(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }
    func tone(_ midi: Int, at t0: Double, for dur: Double, amp: Double, decay: Double) {
        let f = hz(midi), s = Int(t0 * sr)
        for i in 0..<max(0, min(Int(dur * sr), n - s)) {
            let tt = Double(i) / sr
            let v = sin(2 * .pi * f * tt) + 0.4 * sin(4 * .pi * f * tt) + 0.15 * sin(6 * .pi * f * tt)
            x[s + i] += Float(amp * v * exp(-tt * decay))
        }
    }
    // A four-bar progression in the key: i–iv–v–i (minor) or I–IV–V–I (major).
    let third = minor ? 3 : 4
    let progression = [0, 5, 7, 0]
    var t = 0.0, k = 0
    while t < seconds {
        let s = Int(t * sr)
        // Kick on every beat: falling sine with a fast decay.
        for i in 0..<min(Int(0.25 * sr), n - s) {
            let tt = Double(i) / sr
            let f = 50 + 90 * exp(-tt * 30)
            x[s + i] += Float(sin(2 * .pi * f * tt) * exp(-tt * 9) * 0.9)
        }
        // Hat on the off-beat.
        let h = Int((t + beat / 2) * sr)
        if h < n { for i in 0..<min(Int(0.04 * sr), n - h) { x[h + i] += Float.random(in: -1...1, using: &rng) * Float(exp(-Double(i) / sr * 90)) * 0.18 } }
        let chord = progression[(k / 4) % 4]
        // Bass on the off-beat, chord at the start of each bar.
        tone(root - 24 + chord, at: t + beat / 2, for: beat / 2, amp: 0.35, decay: 4)
        if k % 4 == 0 { for iv in [0, third, 7] { tone(root + chord + iv, at: t, for: beat * 4, amp: 0.10, decay: 0.8) } }
        t += beat; k += 1
    }
    let peak = x.map(abs).max() ?? 1
    return x.map { $0 / peak * 0.85 }
}

let fm = FileManager.default
for (sub, name, bpm, secs, ext, root, minor, kbps) in tracks {
    let dir = sub.isEmpty ? out : out.appendingPathComponent(sub, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let samples = render(bpm: bpm, seconds: secs, root: root, minor: minor)
    let wavURL = dir.appendingPathComponent(name + ".wav")
    let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
    buf.frameLength = buf.frameCapacity
    samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    do { let f = try AVAudioFile(forWriting: wavURL, settings: settings); try f.write(from: buf) }
    if ext != "wav" {
        let dest = dir.appendingPathComponent(name + "." + ext)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        switch ext {
        case "m4a": p.arguments = ["-f", "m4af", "-d", "aac", "-b", "\(kbps * 1000)", wavURL.path, dest.path]
        case "flac": p.arguments = ["-f", "flac", "-d", "flac", wavURL.path, dest.path]
        default: p.arguments = ["-f", "AIFF", "-d", "BEI16", wavURL.path, dest.path]
        }
        try p.run(); p.waitUntilExit()
        try fm.removeItem(at: wavURL)
    }
    print("\(Int(bpm)) BPM  \(sub.isEmpty ? "" : sub + "/")\(name).\(ext)")
}
