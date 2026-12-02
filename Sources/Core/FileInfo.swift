import Foundation
import AudioToolbox

// Bitrate, sample rate and length of an audio file, read from its header (fast, no decoding).
// Apple-only (AudioToolbox), like BPMEngine.swift.

struct FileInfo: Sendable, Hashable {
    var kbps: Int?
    var sampleRate: Double?
    var seconds: Double?
    var bits: Int?              // bit depth: lossless files only (MP3/AAC have none)
    var isFloat = false

    static func read(_ url: URL, size: Int64) -> FileInfo {
        var info = FileInfo()
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return info }
        defer { AudioFileClose(file) }
        var asbd = AudioStreamBasicDescription()
        var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &sz, &asbd) == noErr, asbd.mSampleRate > 0 {
            info.sampleRate = asbd.mSampleRate
            if asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel > 0 {        // WAV, AIFF, CAF
                info.bits = Int(asbd.mBitsPerChannel)
                info.isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
            } else if asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless {
                var depth: Int32 = 0
                var dsz = UInt32(MemoryLayout<Int32>.size)
                if AudioFileGetProperty(file, kAudioFilePropertySourceBitDepth, &dsz, &depth) == noErr, depth > 0 {
                    info.bits = Int(depth)
                } else {
                    // Lossless format flags carry the source depth: 1 = 16, 2 = 20, 3 = 24, 4 = 32 bit.
                    info.bits = [1: 16, 2: 20, 3: 24, 4: 32][asbd.mFormatFlags]
                }
            }
        }
        var dur: Float64 = 0
        sz = UInt32(MemoryLayout<Float64>.size)
        if AudioFileGetProperty(file, kAudioFilePropertyEstimatedDuration, &sz, &dur) == noErr, dur > 0 { info.seconds = dur }
        var bitRate: UInt32 = 0
        sz = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileGetProperty(file, kAudioFilePropertyBitRate, &sz, &bitRate) == noErr, bitRate > 0 {
            info.kbps = Int((Double(bitRate) / 1000).rounded())
        } else if let s = info.seconds, s > 1 {
            info.kbps = Int((Double(size) * 8 / s / 1000).rounded())     // average over the file (FLAC, ALAC)
        }
        return info
    }
}
