import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Saves a list of tracks as CSV (spreadsheets), plain text, or an M3U playlist (DJ apps, VLC, Music).
enum ExportFormat: String, CaseIterable, Identifiable {
    case csv, txt, m3u
    var id: String { rawValue }
    var label: String {
        switch self {
        case .csv: return "CSV spreadsheet (Numbers, Excel)"
        case .txt: return "Text list"
        case .m3u: return "M3U playlist (Rekordbox, Traktor, Serato, VLC)"
        }
    }
    var ext: String { rawValue == "m3u" ? "m3u8" : rawValue }
}

enum Exporter {
    @MainActor
    static func save(_ tracks: [Track], as fmt: ExportFormat, title: String, folderName: String) {
        UserDefaults.standard.set(fmt.rawValue, forKey: Key.exportFormat)         // remembered as the default
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(folderName) - \(title).\(fmt.ext)"
        panel.allowedContentTypes = [UTType(filenameExtension: fmt.ext) ?? .plainText]
        panel.message = "\(tracks.count) track\(tracks.count == 1 ? "" : "s") as \(fmt.label)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text(tracks, as: fmt).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func text(_ tracks: [Track], as fmt: ExportFormat) -> String {
        switch fmt {
        case .csv:
            func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let head = "Track,Type,Size (MB),Bitrate (kbps),Sample rate (kHz),Bit depth,Length,BPM,BPM from,Key,Key from,Path"
            var rows: [String] = []
            for t in tracks {
                let mb = String(format: "%.1f", Double(t.size) / 1_000_000)
                let kbps = t.info?.kbps.map { String($0) } ?? ""
                let khz = t.info?.sampleRate.map { String(format: "%.1f", $0 / 1000) } ?? ""
                var length = ""
                if let secs = t.info?.seconds { length = String(format: "%d:%02d", Int(secs) / 60, Int(secs) % 60) }
                let bpm = t.bpm.map { String(format: "%.1f", $0) } ?? ""
                let from = t.origin?.rawValue ?? ""
                let depth = t.info?.bits == nil ? "" : t.bitDepthText
                let key = t.key?.text ?? "", keyFrom = t.keyOrigin?.rawValue ?? ""
                let cells: [String] = [q(t.name), t.format, mb, kbps, khz, depth, length, bpm, from, key, keyFrom, q(t.url.path)]
                rows.append(cells.joined(separator: ","))
            }
            return ([head] + rows).joined(separator: "\n") + "\n"
        case .txt:
            return tracks.map { t in
                var bits = [t.format, t.bitrateText]
                if let sr = t.sampleRateText { bits.append(sr) }
                if t.info?.bits != nil { bits.append(t.bitDepthText) }
                if t.bpm != nil { bits.append("\(t.bpmText) BPM") }
                if let k = t.key { bits.append(k.text) }
                return "\(t.name)  (\(bits.joined(separator: ", ")))\n    \(t.url.path)"
            }.joined(separator: "\n") + "\n"
        case .m3u:
            let lines = tracks.map { t in
                "#EXTINF:\(Int(t.info?.seconds ?? -1)),\(t.url.deletingPathExtension().lastPathComponent)\n\(t.url.path)"
            }
            return "#EXTM3U\n" + lines.joined(separator: "\n") + "\n"
        }
    }
}
