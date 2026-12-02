import SwiftUI
import AppKit

// Test hooks, used only when launched with these arguments:
//   --ranges 80-100,100-120   use these ranges
//   --folder <path>     open this folder
//   --scan              find BPMs and wait for them
//   --lookup            then verify No BPM and unsure tracks online
//   --sort              then copy or move (no confirmation)
//   --undo              then undo it
//   --snapshot <png>    save a picture of the window, then quit
enum Snapshot {
    @MainActor
    static func runIfAsked(_ model: AppModel) async {
        let a = CommandLine.arguments
        func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard a.contains(where: { $0.hasPrefix("--") }) else { return }
        if let f = value("--evaluate") {
            await evaluate(URL(fileURLWithPath: f), limit: Int(value("--limit") ?? "") ?? 400, window: Int(value("--window") ?? "") ?? 85)
            exit(0)
        }
        if let f = value("--sources") {           // where each file's BPM would come from (no detection)
            let t0 = Date(); DJLibraries.shared.load()
            let log = AnalysisLog.shared
            log.append("# SOURCES libraries loaded in \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(DJLibraries.shared.summary)")
            var counts: [String: Int] = [:], agree = 0, disagree = 0
            for t in Scanner.audioFiles(in: URL(fileURLWithPath: f)) {
                let tag = await BPMTag.readDetailed(t.url), lib = DJLibraries.shared.lookup(t.url)
                if let tag { counts["tag: " + tag.1, default: 0] += 1 }
                else if let lib { counts["library: " + lib.app, default: 0] += 1 }
                else { counts["needs detection", default: 0] += 1 }
                if let tag, let lib {
                    var a = lib.bpm; while a < tag.0 * 0.75 { a *= 2 }; while a > tag.0 * 1.5 { a /= 2 }
                    if abs(a - tag.0) <= 1.05 { agree += 1 } else { disagree += 1; log.append("DISAGREE\ttag \(tag.0)\t\(lib.app) \(lib.bpm)\t\(t.url.path)") }
                }
            }
            for (k, v) in counts.sorted(by: { $0.value > $1.value }) { log.append("# SOURCES \(k): \(v)") }
            log.append("# SOURCES tag vs DJ app (same file, half/double allowed): agree \(agree), disagree \(disagree)")
            exit(0)
        }
        if let f = value("--detect-keys") {      // print detected keys for every file in a folder
            for t in Scanner.audioFiles(in: URL(fileURLWithPath: f)) {
                var why = ""; let r = KeyDetector.detect(t.url, why: &why)
                AnalysisLog.shared.append("KEYDETECT\t\(t.name)\t\(r.map { "\($0.0.text) \($0.0.musicalName)" } ?? "-")\t\(why)")
            }
            exit(0)
        }
        if let f = value("--evaluate-keys") {
            await evaluateKeys(URL(fileURLWithPath: f), limit: Int(value("--limit") ?? "") ?? 300)
            exit(0)
        }
        if let f = value("--analyze") {          // log every file without the window (no tags)
            let files = Scanner.audioFiles(in: URL(fileURLWithPath: f)).map(\.url)
            AnalysisLog.shared.append("# analyze \(files.count) files in \(f)")
            for u in files { var why = ""; let s = Date(); let d = BPMDetector.detect(u, low: 85, why: &why)
                AnalysisLog.shared.write(u, bpm: d, how: why, ms: s, window: 85) }
            exit(0)
        }
        if let r = value("--ranges") {           // "80-100,100-120"
            let parsed = r.split(separator: ",").compactMap { part -> TempoRange? in
                let n = part.split(separator: "-").compactMap { Int($0) }
                return n.count == 2 ? TempoRange(low: n[0], high: n[1]) : nil
            }
            if parsed.count >= 2 { model.ranges = parsed }
        }
        if let f = value("--folder") { model.folder = URL(fileURLWithPath: f, isDirectory: true) }
        if a.contains("--scan") {
            model.scan()
            while model.busy { try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        // Wait for bitrates (read in the background after listing).
        for _ in 0..<100 where model.tracks.contains(where: { $0.info == nil }) { try? await Task.sleep(nanoseconds: 100_000_000) }
        if let out = value("--export-low") {       // CSV of tracks below the threshold
            let minK = UserDefaults.standard.object(forKey: Key.minKbps) as? Int ?? 320
            let low = model.tracks.filter { $0.isBelow(minKbps: minK, flagSampleRate: true) }
            try? Exporter.text(low, as: .csv).write(toFile: out, atomically: true, encoding: .utf8)
            try? Exporter.text(low, as: .m3u).write(toFile: out + ".m3u8", atomically: true, encoding: .utf8)
        }
        if let w = value("--refresh-after").flatMap(Double.init) {    // test: change files meanwhile, then refresh
            AnalysisLog.shared.append("# TEST listed \(model.tracks.count)")
            try? await Task.sleep(nanoseconds: UInt64(w * 1_000_000_000))
            model.refresh()
            AnalysisLog.shared.append("# TEST refresh: \(model.message ?? "")")
        }
        if a.contains("--trash-first"), let t = model.tracks.first {
            model.trash([t.url])
            AnalysisLog.shared.append("# TEST trash: \(model.message ?? "") \(t.name)")
        }
        if a.contains("--lookup") {
            model.lookupOnline(includeUnsure: true)
            while model.busy { try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        if a.contains("--sort") {
            model.sort()
            while model.busy { try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        if a.contains("--undo") { model.undo() }
        if a.contains("--waves") {                // test: analyze waveforms and log the time
            let t0 = Date()
            WaveformBank.shared.analyze(model.tracks.map(\.url))
            while WaveformBank.shared.analyzing { try? await Task.sleep(nanoseconds: 100_000_000) }
            AnalysisLog.shared.append("# TEST waves: \(model.tracks.count) tracks in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        }
        if a.contains("--play-first"), let t = model.tracks.first {     // test: play muted, jump to 40% (and select it)
            NotificationCenter.default.post(name: .init("ts.selectFirst"), object: t.url)
            Preview.shared.toggle(t.url)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            Preview.shared.seek(0.4)
        }
        if a.contains("--filter-low") { NotificationCenter.default.post(name: .init("ts.filterLow"), object: nil) }
        if let w = value("--width").flatMap(Double.init), let win = MiniMode.window {        // test: window width
            var f = win.frame; f.size.width = w
            if let h = value("--height").flatMap(Double.init) { f.origin.y += f.size.height - h; f.size.height = h }
            win.setFrame(f, display: true)
        }
        if let path = value("--snapshot") {
            try? await Task.sleep(nanoseconds: 800_000_000)
            if let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let view = win.contentView?.superview ?? win.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            BPMCache.shared.save()
            exit(0)          // terminate() is refused while a sheet is open
        }
    }
}


extension Snapshot {
    /// Detects tracks that already have a BPM tag and logs how close detection gets.
    /// Lines start with EVAL; a summary line follows.
    static func evaluate(_ folder: URL, limit: Int, window: Int) async {
        let log = AnalysisLog.shared
        var tagged: [(URL, Double)] = []
        // A text file of paths (one per line) gives the same set every run, for comparing changes.
        let urls: [URL] = folder.pathExtension == "txt"
            ? ((try? String(contentsOf: folder, encoding: .utf8)) ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            : Scanner.audioFiles(in: folder).shuffled().map(\.url)
        for u in urls where tagged.count < limit {
            if let b = await BPMTag.read(u) { tagged.append((u, b)) }
        }
        log.append("# EVAL \(tagged.count) tagged files from \(folder.path), window \(window)-\(window * 2)")
        var counts: [String: Int] = [:]
        await withTaskGroup(of: String.self) { group in
            var next = 0
            func add() {
                guard next < tagged.count else { return }
                let (u, tag) = tagged[next]; next += 1
                group.addTask {
                    var why = ""
                    let s = Date()
                    let d = BPMDetector.detect(u, low: Double(window), why: &why)
                    let ms = Int(Date().timeIntervalSince(s) * 1000)
                    let verdict: String
                    if let d {
                        // A tag outside the window can only be matched as half or double.
                        var t = tag
                        while t < Double(window) { t *= 2 }
                        while t >= Double(window * 2) { t /= 2 }
                        let r = d / t
                        if abs(d - t) <= 1.05 { verdict = "OK" }
                        else if abs(r - 1.5) < 0.03 || abs(r - 2.0 / 3) < 0.03 { verdict = "THIRDS" }
                        else if abs(r - 4.0 / 3) < 0.03 || abs(r - 0.75) < 0.03 { verdict = "QUARTERS" }
                        else if abs(d - t) <= 3 { verdict = "CLOSE" }
                        else { verdict = "WRONG" }
                    } else { verdict = "NO_BPM" }
                    let dt = d.map { String(format: "%.1f", $0) } ?? "-"
                    log.append("EVAL\t\(verdict)\ttag \(String(format: "%.1f", tag))\tdetected \(dt)\t\(ms)ms\t\(AnalysisLog.format(u))\t\(u.path)\t\(why)")
                    return verdict
                }
            }
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount - 1) { add() }
            while let v = await group.next() { counts[v, default: 0] += 1; add() }
        }
        let total = max(1, tagged.count)
        let summary = counts.sorted { $0.value > $1.value }
            .map { "\($0.key) \($0.value) (\(Int((Double($0.value) / Double(total) * 100).rounded()))%)" }.joined(separator: ", ")
        log.append("# EVAL SUMMARY \(tagged.count) files: \(summary)")
    }
}

extension Snapshot {
    /// Detects the key of tracks that already have a key tag and logs how close it gets (KEYEVAL lines).
    static func evaluateKeys(_ folder: URL, limit: Int) async {
        let log = AnalysisLog.shared
        let urls: [URL] = folder.pathExtension == "txt"
            ? ((try? String(contentsOf: folder, encoding: .utf8)) ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            : Scanner.audioFiles(in: folder).map(\.url).shuffled()
        var tagged: [(URL, CamelotKey)] = []
        let byName = ProcessInfo.processInfo.environment["TS_KEYTRUTH"] == "filename"   // Mixed In Key's "8A - …" names
        for u in urls where tagged.count < limit {
            if byName { if let k = CamelotKey.fromFileName(u.lastPathComponent) { tagged.append((u, k)) } }
            else if let (k, _) = await KeyTag.read(u) { tagged.append((u, k)) }
        }
        log.append("# KEYEVAL truth \(byName ? "file names" : "tags"), \(tagged.count) tagged files, profile \(ProcessInfo.processInfo.environment["TS_KEYPROFILE"] ?? "edm")")
        var counts: [String: Int] = [:]
        await withTaskGroup(of: String.self) { group in
            var next = 0
            func add() {
                guard next < tagged.count else { return }
                let (u, tag) = tagged[next]; next += 1
                group.addTask {
                    var why = ""
                    guard let (d, conf) = KeyDetector.detect(u, why: &why) else {
                        log.append("KEYEVAL\tNONE\t\(tag.text)\t-\t\(u.path)\t\(why)"); return "NONE"
                    }
                    let v: String
                    if d == tag { v = "OK" }
                    else if d.number == tag.number { v = "RELATIVE" }                      // 8A vs 8B
                    else if d.minor == tag.minor && (abs(d.number - tag.number) == 1 || abs(d.number - tag.number) == 11) { v = "FIFTH" }
                    else { v = "WRONG" }
                    log.append("KEYEVAL\t\(v)\t\(tag.text)\t\(d.text)\t\(String(format: "%.3f", conf))\t\(u.path)")
                    return v
                }
            }
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount - 1) { add() }
            while let v = await group.next() { counts[v, default: 0] += 1; add() }
        }
        let t = max(1, tagged.count)
        log.append("# KEYEVAL SUMMARY " + counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) (\($0.value * 100 / t)%)" }.joined(separator: ", "))
    }
}
