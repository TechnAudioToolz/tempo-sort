import Foundation
import AVFoundation

// Looks up a track's BPM online by artist and title, only when the user asks (never automatically).
// Sends the artist and title only: no audio, no file names or paths, no account.
//   1. Deezer (api.deezer.com): current catalogue, BPM for some tracks.
//   2. MusicBrainz → AcousticBrainz: measured BPMs for millions of tracks released before 2022.
// Neither needs a key. MusicBrainz allows 1 request per second, so requests are spaced out.

struct OnlineMatch: Sendable {
    let bpm: Double
    let source: String          // "Deezer" or "AcousticBrainz"
    let matched: String         // "Artist – Title" as the service has it
}

enum OnlineBPM {
    static let userAgent = "TempoSort/1.1 ( https://github.com/TechnAudioToolz/tempo-sort )"

    /// Artist, title and length of a file: from its tags, else from "Artist - Title.ext".
    static func identify(_ url: URL) async -> (artist: String, title: String, seconds: Double?)? {
        let asset = AVURLAsset(url: url)
        var artist = "", title = ""
        if let items = try? await asset.load(.commonMetadata) {
            for i in items {
                if i.commonKey == .commonKeyArtist, let s = try? await i.load(.stringValue) { artist = s }
                if i.commonKey == .commonKeyTitle, let s = try? await i.load(.stringValue) { title = s }
            }
        }
        let secs = (try? await asset.load(.duration)).map(\.seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if artist.isEmpty || title.isEmpty {
            var name = url.deletingPathExtension().lastPathComponent
            // "01 - ", "18. ", "- 20 " track numbers in front
            name = name.replacingOccurrences(of: #"^[\s\-–]*\d{1,3}[\s.\-–]+"#, with: "", options: .regularExpression)
            let parts = name.components(separatedBy: " - ")
            guard parts.count >= 2 else { return nil }
            if artist.isEmpty { artist = parts[0] }
            if title.isEmpty { title = parts.dropFirst().joined(separator: " - ") }
        }
        artist = artist.trimmingCharacters(in: .whitespaces); title = title.trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        return (artist, title, secs)
    }

    /// Words only, lower case, no accents: "Beyoncé (Live)!" → "beyonce live"
    static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The title without the mix names that don't change the tempo (Original/Extended Mix, Radio Edit…).
    static func baseTitle(_ t: String) -> String {
        t.replacingOccurrences(of: #"\s*[\(\[](original|extended|radio|club|album|single)( mix| edit| version)?[\)\]]"#,
                               with: "", options: [.regularExpression, .caseInsensitive])
         .replacingOccurrences(of: #"\s*-\s*(off|feat|ft)\d*.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// The first artist name: "A & B", "A, B", "A feat. B", "A x B" → "A"
    static func mainArtist(_ a: String) -> String {
        a.components(separatedBy: CharacterSet(charactersIn: ",&")).first!
            .components(separatedBy: " feat").first!.components(separatedBy: " ft.").first!
            .components(separatedBy: " x ").first!.trimmingCharacters(in: .whitespaces)
    }

    static func lookup(artist: String, title: String, seconds: Double?) async -> OnlineMatch? {
        if let m = await deezer(artist: artist, title: title, seconds: seconds) { return m }
        return await acousticBrainz(artist: artist, title: title, seconds: seconds)
    }

    // MARK: Deezer

    static func deezer(artist: String, title: String, seconds: Double?) async -> OnlineMatch? {
        let a = mainArtist(artist), t = baseTitle(title)
        let q = "artist:\"\(a)\" track:\"\(t)\""
        guard var c = URLComponents(string: "https://api.deezer.com/search") else { return nil }
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: "10")]
        guard let data = await get(c.url!, minGap: 0.15, lane: .deezer),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["data"] as? [[String: Any]] else { return nil }
        let wantA = norm(a), wantT = norm(t)
        // Same artist and title; closest length first (picks the right mix when there are several).
        let candidates = results.compactMap { r -> (Int, String, Double)? in
            guard let id = r["id"] as? Int, let rt = r["title"] as? String,
                  let ra = (r["artist"] as? [String: Any])?["name"] as? String else { return nil }
            let na = norm(ra), nt = norm(baseTitle(rt))
            guard na.contains(wantA) || wantA.contains(na), nt.contains(wantT) || wantT.contains(nt) else { return nil }
            let dur = Double(r["duration"] as? Int ?? 0)
            return (id, "\(ra) – \(rt)", seconds.map { abs($0 - dur) } ?? 0)
        }.sorted { $0.2 < $1.2 }
        for (id, name, _) in candidates.prefix(3) {
            guard let d = await get(URL(string: "https://api.deezer.com/track/\(id)")!, minGap: 0.15, lane: .deezer),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let bpm = (j["bpm"] as? NSNumber)?.doubleValue, bpm > 40, bpm < 250 else { continue }
            return OnlineMatch(bpm: (bpm * 10).rounded() / 10, source: "Deezer", matched: name)
        }
        return nil
    }

    // MARK: MusicBrainz → AcousticBrainz

    static func acousticBrainz(artist: String, title: String, seconds: Double?) async -> OnlineMatch? {
        let a = mainArtist(artist), t = baseTitle(title)
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "") }
        guard var c = URLComponents(string: "https://musicbrainz.org/ws/2/recording/") else { return nil }
        c.queryItems = [URLQueryItem(name: "query", value: "recording:\"\(esc(t))\" AND artist:\"\(esc(a))\""),
                        URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "15")]
        guard let data = await get(c.url!, minGap: 1.1, lane: .musicBrainz),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recs = json["recordings"] as? [[String: Any]] else { return nil }
        let wantT = norm(t)
        var ids: [String: (String, Double?)] = [:]
        for r in recs {
            guard let id = r["id"] as? String, let rt = r["title"] as? String, (r["score"] as? Int ?? 0) >= 80 else { continue }
            let nt = norm(baseTitle(rt))
            guard nt.contains(wantT) || wantT.contains(nt) else { continue }
            let credit = ((r["artist-credit"] as? [[String: Any]])?.first?["name"] as? String) ?? a
            ids[id] = ("\(credit) – \(rt)", (r["length"] as? Int).map { Double($0) / 1000 })
        }
        guard !ids.isEmpty else { return nil }
        guard var b = URLComponents(string: "https://acousticbrainz.org/api/v1/low-level") else { return nil }
        b.queryItems = [URLQueryItem(name: "recording_ids", value: ids.keys.prefix(25).joined(separator: ";")),
                        URLQueryItem(name: "features", value: "rhythm.bpm")]
        guard let d = await get(b.url!, minGap: 0.3, lane: .acousticBrainz),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        // Every analysed copy of a matching recording; prefer ones whose length matches the file.
        var found: [(bpm: Double, name: String, off: Double)] = []
        for (id, v) in j {
            guard let byIndex = v as? [String: Any], let info = ids[id] else { continue }
            for case let sub as [String: Any] in byIndex.values {
                if let bpm = ((sub["rhythm"] as? [String: Any])?["bpm"] as? NSNumber)?.doubleValue, bpm > 40, bpm < 250 {
                    let off = (seconds != nil && info.1 != nil) ? abs(seconds! - info.1!) : 30
                    found.append((bpm, info.0, off))
                }
            }
        }
        guard !found.isEmpty else { return nil }
        let close = found.filter { $0.off < 8 }
        let pool = (close.isEmpty ? found : close).sorted { $0.bpm < $1.bpm }
        let mid = pool[pool.count / 2]                       // median: one odd analysis doesn't decide it
        let bpm = abs(mid.bpm - mid.bpm.rounded()) < 0.35 ? mid.bpm.rounded() : (mid.bpm * 10).rounded() / 10
        return OnlineMatch(bpm: bpm, source: "AcousticBrainz", matched: mid.name)
    }

    // MARK: Polite HTTP: one request at a time per service, spaced out

    enum Lane: Hashable { case deezer, musicBrainz, acousticBrainz }
    actor Spacer {
        var next: [Lane: Date] = [:]
        func wait(_ lane: Lane, gap: Double) async {
            let now = Date()
            let at = max(now, next[lane] ?? now)
            next[lane] = at.addingTimeInterval(gap)
            let delay = at.timeIntervalSince(now)
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        }
    }
    static let spacer = Spacer()

    static func get(_ url: URL, minGap: Double, lane: Lane) async -> Data? {
        await spacer.wait(lane, gap: minGap)
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
