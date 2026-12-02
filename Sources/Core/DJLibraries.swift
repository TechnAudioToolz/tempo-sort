import Foundation
import SQLite3

// BPMs other DJ apps have already worked out, read straight from their libraries on this Mac.
// Read-only: nothing here ever writes to another app's files.
//
//   Rekordbox  ~/Library/Pioneer/rekordbox/share/PIONEER/USBANLZ/**/ANLZ0000.DAT  (beat grid; file name only)
//              and any rekordbox.xml export in Documents, Desktop or Music (full paths)
//              (master.db is encrypted by Pioneer, so it isn't read)
//   Traktor    ~/Documents/Native Instruments/Traktor */collection.nml
//   Serato     ~/Music/_Serato_/database V2   (and Serato's tag inside the file, read with the tags)
//   Engine DJ  ~/Music/Engine Library/Database2/m.db
//   Mixxx      ~/Library/Containers/org.mixxx.mixxx/.../Mixxx/mixxxdb.sqlite  (or ~/Library/Application Support/Mixxx)

struct LibraryBPM: Sendable { let bpm: Double; let app: String }

final class DJLibraries: @unchecked Sendable {
    static let shared = DJLibraries()
    private let lock = NSLock()
    private var byPath: [String: LibraryBPM] = [:]
    private var byName: [String: [LibraryBPM]] = [:]       // Rekordbox analysis files know only the file name
    private var keys: [String: (CamelotKey, String)] = [:]

    /// The key a DJ app has for this file (Traktor, Serato, Engine DJ, Mixxx; Rekordbox's readable files have none).
    func key(_ url: URL) -> (CamelotKey, String)? {
        lock.lock(); defer { lock.unlock() }
        return keys[Self.key(url.path)]
    }
    private(set) var counts: [String: Int] = [:]           // app → tracks with a BPM
    private(set) var loaded = false

    static func key(_ path: String) -> String {
        (path as NSString).standardizingPath.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The BPM a DJ app has for this file, if any. Full-path matches win over Rekordbox's name-only ones.
    func lookup(_ url: URL) -> LibraryBPM? {
        lock.lock(); defer { lock.unlock() }
        if let b = byPath[Self.key(url.path)] { return b }
        let name = url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        if let list = byName[name], let first = list.first,
           list.allSatisfy({ abs($0.bpm - first.bpm) < 0.6 }) {      // same name, different BPMs: can't tell which
            return first
        }
        return nil
    }

    /// Reads every library found. Takes a second or two for tens of thousands of tracks.
    func load() {
        var path: [String: LibraryBPM] = [:], name: [String: [LibraryBPM]] = [:], counts: [String: Int] = [:]
        var keyMap: [String: (CamelotKey, String)] = [:]
        func addKey(_ p: String, _ k: CamelotKey?, _ app: String) {
            guard let k else { return }
            let kk = Self.key(p)
            if keyMap[kk] == nil { keyMap[kk] = (k, app) }
        }
        func add(_ p: String, _ bpm: Double, _ app: String) {
            guard bpm > 30, bpm < 300 else { return }
            let k = Self.key(p)
            if path[k] == nil { path[k] = LibraryBPM(bpm: (bpm * 100).rounded() / 100, app: app); counts[app, default: 0] += 1 }
        }
        // Order sets which app wins when two have the same file.
        Self.mixxx(add, addKey)
        Self.traktor(add, addKey)
        Self.serato(add, addKey)
        Self.engine(add, addKey)
        Self.rekordboxXML(add)
        for (n, bpm) in Self.rekordboxAnalysis() {
            name[n, default: []].append(LibraryBPM(bpm: bpm, app: "Rekordbox"))
            counts["Rekordbox", default: 0] += 1
        }
        lock.lock(); byPath = path; byName = name; keys = keyMap; self.counts = counts; loaded = true; lock.unlock()
    }

    var summary: String {
        lock.lock(); defer { lock.unlock() }
        if counts.isEmpty { return "No DJ app libraries found on this Mac." }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.formatted())" }.joined(separator: " · ")
    }

    // MARK: SQLite helper (read-only, immutable, so a running app's database isn't touched)

    static func query(_ dbPath: String, _ sql: String, _ row: (OpaquePointer) -> Void) {
        guard FileManager.default.fileExists(atPath: dbPath) else { return }
        var db: OpaquePointer?
        let uri = "file:" + (dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbPath) + "?mode=ro&immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { sqlite3_close(db); return }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    }
    static func text(_ s: OpaquePointer, _ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }

    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    // MARK: Mixxx

    static func mixxx(_ add: (String, Double, String) -> Void, _ addKey: (String, CamelotKey?, String) -> Void = { _, _, _ in }) {
        for p in ["\(home)/Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx/mixxxdb.sqlite",
                  "\(home)/Library/Application Support/Mixxx/mixxxdb.sqlite"] {
            query(p, "SELECT t.location, l.bpm, l.key FROM library l JOIN track_locations t ON l.location = t.id WHERE l.mixxx_deleted = 0") { s in
                guard let loc = text(s, 0) else { return }
                add(loc, sqlite3_column_double(s, 1), "Mixxx")
                addKey(loc, text(s, 2).flatMap(CamelotKey.parse), "Mixxx")
            }
        }
    }

    // MARK: Engine DJ (paths are relative to the Engine Library folder)

    static func engine(_ add: (String, Double, String) -> Void, _ addKey: (String, CamelotKey?, String) -> Void = { _, _, _ in }) {
        let root = "\(home)/Music/Engine Library"
        query("\(root)/Database2/m.db", "SELECT path, COALESCE(NULLIF(bpmAnalyzed, 0), bpm), key FROM Track WHERE path IS NOT NULL") { s in
            guard let rel = text(s, 0) else { return }
            let full = ((rel.hasPrefix("/") ? rel : "\(root)/\(rel)") as NSString).standardizingPath
            add(full, sqlite3_column_double(s, 1), "Engine DJ")
            // Engine numbers keys 0–23 around the circle of fifths: C, Am, G, Em, D, Bm…
            if sqlite3_column_type(s, 2) != SQLITE_NULL {
                let i = Int(sqlite3_column_int(s, 2))
                if (0...23).contains(i) { addKey(full, CamelotKey(number: ((i / 2 + 7) % 12) + 1, minor: i % 2 == 1), "Engine DJ") }
            }
        }
    }

    // MARK: Traktor (collection.nml)

    static func traktor(_ add: (String, Double, String) -> Void, _ addKey: (String, CamelotKey?, String) -> Void = { _, _, _ in }) {
        let base = URL(fileURLWithPath: "\(home)/Documents/Native Instruments")
        let dirs = ((try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Traktor") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }   // newest first
        for d in dirs {
            let f = d.appendingPathComponent("collection.nml")
            guard let parser = XMLParser(contentsOf: f) else { continue }
            let h = NMLHandler()
            parser.delegate = h
            parser.parse()
            for (p, b) in h.found { add(p, b, "Traktor") }
            for (p, k) in h.keys { addKey(p, k, "Traktor") }
        }
    }

    final class NMLHandler: NSObject, XMLParserDelegate {
        var found: [(String, Double)] = []
        var keys: [(String, CamelotKey)] = []
        private var path: String?, bpm: Double?, key: CamelotKey?, keyValue: Int?
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            switch e {
            case "ENTRY": path = nil; bpm = nil; key = nil; keyValue = nil
            case "INFO": key = a["KEY"].flatMap(CamelotKey.parse)
            case "MUSICAL_KEY": keyValue = a["VALUE"].flatMap(Int.init)
            case "LOCATION":
                // DIR="/:Users/:kb/:Music/:"  FILE="x.mp3"  VOLUME="Macintosh HD"
                let dir = (a["DIR"] ?? "").replacingOccurrences(of: "/:", with: "/")
                let vol = a["VOLUME"] ?? ""
                let root = (vol.isEmpty || vol == "Macintosh HD" || FileManager.default.fileExists(atPath: dir)) ? "" : "/Volumes/\(vol)"
                if let file = a["FILE"] { path = root + dir + file }
            case "TEMPO": bpm = a["BPM"].flatMap(Double.init)
            default: break
            }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            guard e == "ENTRY", let path else { return }
            if let bpm { found.append((path, bpm)) }
            // INFO KEY is text ("Gm", "1m"); MUSICAL_KEY is 0–11 major from C, 12–23 minor from C.
            if let k = key ?? keyValue.flatMap({ (0...23).contains($0) ? CamelotKey(pitchClass: $0 % 12, minor: $0 >= 12) : nil }) {
                keys.append((path, k))
            }
        }
    }

    // MARK: Serato (database V2: nested tag–length–value records, UTF-16 strings)

    static func serato(_ add: (String, Double, String) -> Void, _ addKey: (String, CamelotKey?, String) -> Void = { _, _, _ in }) {
        let candidates = ["\(home)/Music/_Serato_/database V2"] +
            ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []).map { "/Volumes/\($0)/_Serato_/database V2" }
        for db in candidates {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: db)) else { continue }
            // Paths in a drive's database are relative to that drive; in ~/Music they're relative to /.
            let volumeRoot = db.hasPrefix("/Volumes/") ? (db as NSString).deletingLastPathComponent.replacingOccurrences(of: "/_Serato_", with: "") : ""
            var i = 0
            func u32(_ at: Int) -> Int { Int(d[at]) << 24 | Int(d[at + 1]) << 16 | Int(d[at + 2]) << 8 | Int(d[at + 3]) }
            func utf16(_ r: Range<Int>) -> String { String(data: d.subdata(in: r), encoding: .utf16BigEndian) ?? "" }
            while i + 8 <= d.count {
                let tag = String(decoding: d[i..<i + 4], as: UTF8.self), len = u32(i + 4)
                let start = i + 8, end = min(d.count, start + len)
                if tag == "otrk" {
                    var j = start, file: String?, bpm: Double?, key: CamelotKey?
                    while j + 8 <= end {
                        let t = String(decoding: d[j..<j + 4], as: UTF8.self), l = u32(j + 4)
                        let r = (j + 8)..<min(end, j + 8 + l)
                        if t == "pfil" { file = utf16(r) }
                        if t == "tbpm" { bpm = Double(utf16(r).trimmingCharacters(in: .controlCharacters)) }
                        if t == "tkey" { key = CamelotKey.parse(utf16(r).trimmingCharacters(in: .controlCharacters)) }
                        j += 8 + l
                    }
                    if let file {
                        let full = volumeRoot + "/" + file.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        if let bpm { add(full, bpm, "Serato") }
                        addKey(full, key, "Serato")
                    }
                }
                i = end
            }
        }
    }

    // MARK: Rekordbox XML export (File → Export Collection in xml format)

    static func rekordboxXML(_ add: (String, Double, String) -> Void) {
        let fm = FileManager.default
        for dir in ["Documents", "Desktop", "Music"].map({ "\(home)/\($0)" }) {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for f in items where f.lowercased().hasSuffix(".xml") && f.lowercased().contains("rekordbox") {
                guard let p = XMLParser(contentsOf: URL(fileURLWithPath: "\(dir)/\(f)")) else { continue }
                let h = RekordboxXMLHandler(); p.delegate = h; p.parse()
                for (path, bpm) in h.found { add(path, bpm, "Rekordbox") }
            }
        }
    }

    final class RekordboxXMLHandler: NSObject, XMLParserDelegate {
        var found: [(String, Double)] = []
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            guard e == "TRACK", let loc = a["Location"], let bpm = a["AverageBpm"].flatMap(Double.init), bpm > 0,
                  let url = URL(string: loc) else { return }
            found.append((url.path, bpm))
        }
    }

    // MARK: Rekordbox analysis files (PMAI: PPTH = path, PQTZ = beat grid with tempo × 100 per beat)

    static func rekordboxAnalysis() -> [(String, Double)] {
        let root = URL(fileURLWithPath: "\(home)/Library/Pioneer/rekordbox/share/PIONEER/USBANLZ")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [(String, Double)] = []
        for case let u as URL in e where u.lastPathComponent == "ANLZ0000.DAT" {
            guard let d = try? Data(contentsOf: u), d.count > 28, d.prefix(4) == Data("PMAI".utf8) else { continue }
            func u32(_ at: Int) -> Int { Int(d[at]) << 24 | Int(d[at + 1]) << 16 | Int(d[at + 2]) << 8 | Int(d[at + 3]) }
            func u16(_ at: Int) -> Int { Int(d[at]) << 8 | Int(d[at + 1]) }
            var i = u32(4), path: String?, tempos: [Int] = []
            while i + 12 <= d.count {
                let tag = String(decoding: d[i..<i + 4], as: UTF8.self), lh = u32(i + 4), lt = u32(i + 8)
                if tag == "PPTH", i + 16 <= d.count {
                    let n = u32(i + 12)
                    if i + 16 + n <= d.count {
                        path = String(data: d.subdata(in: (i + 16)..<(i + 16 + n)), encoding: .utf16BigEndian)?
                            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    }
                }
                if tag == "PQTZ", i + 24 <= d.count {
                    let beats = u32(i + 20)
                    for k in 0..<beats where i + lh + k * 8 + 4 <= d.count { tempos.append(u16(i + lh + k * 8 + 2)) }
                }
                guard lt > 0 else { break }
                i += lt
            }
            guard let path, !tempos.isEmpty else { continue }
            let mid = tempos.sorted()[tempos.count / 2]
            let name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            out.append((name, Double(mid) / 100))
        }
        return out
    }
}
