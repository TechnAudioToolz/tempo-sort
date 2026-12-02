<p align="center"><img src="Resources/icon-1024.png" width="128" alt="Tempo Sort icon"></p>

# Tempo Sort

A free Mac app that sorts your music into folders by BPM or key, and shows you what's really in your files.

Pick a music folder. Tempo Sort finds the BPM and key of every track in it and all its subfolders, shows each file's type, size, bitrate, sample rate and bit depth, and copies or moves tracks into folders like `Tracks/120bpm-126bpm` or `Tracks/8A`.

![Tempo Sort after finding BPMs and keys](docs/screenshot-scanned.png)

## Download

**[Download the latest DMG](https://github.com/TechnAudioToolz/tempo-sort/releases/latest)**: open it and drag Tempo Sort onto Applications.

Also on **[Gumroad](https://kevburns.gumroad.com/l/temposort)**: pay what you want, $0 is fine. Tips keep new tools coming: the **♥ Donate** button in the app (or Help → Donate) opens Venmo, Cash App and Gumroad tip links.

Needs macOS 14 Sonoma or newer, on Apple Silicon or Intel. Works offline; it only goes online if you click **Verify BPMs online**.

The app isn't registered with Apple yet, so the first time macOS may refuse to open it. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only need to do this once.

## How it works

1. **Choose a music folder**, or drop one on the window. Subfolders are always included.
2. **Sort by BPM or by key.** For BPM, set 2 to 5 ranges or pick a preset; each becomes a folder like `120bpm-126bpm`. For key, choose one folder per Camelot key (`8A`, `8B`…) or minor and major together (`8A-8B`).
3. **Choose Copy or Move**, click **Find BPMs and keys**, check the list, then click **Copy** or **Move**.

![Tracks moved into BPM folders](docs/screenshot-moved.png)

## What it shows you

Finder can't show bitrate, sample rate or bit depth as columns, so you can't sort a folder by quality. Tempo Sort can:

- **Sortable columns:** track, folder, type, size, bitrate, sample rate, bit depth, BPM, key and where it goes. Click a header to sort.
- **Quality check:** one click shows every lossy file under your bitrate threshold (320 kbps by default) and every file under 44.1 kHz, like 32 kHz MP3s or MP3s converted to WAV. Export the list as a CSV spreadsheet, a text list or an M3U playlist.
- **Waveforms:** click **Analyze waveforms** (bottom left) and every track gets a colour waveform (blue bass, orange mids, white highs), so drops and breakdowns stand out. Click a waveform to play from that spot. Each track is analysed once and saved.
- **Play any track** from the list; the waveform is the progress bar. **Mini mode** (⌘⇧M) is a small floating player that steps through the list.
- **Refresh** (⌘R) picks up new, changed and removed files. **Delete** moves selected tracks to the Trash.

![Sorting by Camelot key](docs/screenshot-keys.png)

## Where BPMs and keys come from

It uses what you already have before guessing:

1. **The file's own tags:** ID3v2.2–2.4 (MP3, WAV, AIFF, FLAC), MP4, FLAC comments and Serato's tag. For keys, a Mixed In Key style file name (`8A - …`) comes first.
2. **Your DJ apps, read-only:** Traktor, Serato, Rekordbox, Engine DJ and Mixxx. Rekordbox, Engine DJ and Mixxx keep BPMs in their own databases and never write them to your files ([details](docs/DJ-APPS-BPM.md)).
3. **Detection from the audio.** BPM was right 95% of the time on full tracks with known tempos. Key detection is an estimate: it matched Mixed In Key about 30% of the time on 528 tracks (Traktor 37%, Mixxx 45% on the same tracks), and half the time it gave a key that mixes with the right one. Unsure results are marked `?`.
4. **Online, only if you ask:** Verify BPMs online looks up tracks with no BPM or an unsure one on Deezer and MusicBrainz/AcousticBrainz. It sends only artist and title.

Results are remembered, so scanning the same folder again is instant. A log of how each track was analysed is in Help → Show Logs Folder.

### Safe with your files

- **Never overwrites.** If a name is taken, the file gets " (2)". Copy checks for free disk space first and skips files it already copied.
- **Undo** right after a sort: moves go back where they were, copies go to the Trash.
- **Never changes your tags or your DJ apps' files.**
- A track exactly on a shared border (100 with 80–100 and 100–120) goes to the first range. Tracks outside every range, or with no key, stay put unless you turn on the `other-bpm` / `no-key` folder.

### About detected BPMs

A beat detector can't always tell 85 BPM from 170 (double time). Tempo Sort answers within 85–170 BPM by default, or lower if all your ranges are slow; you can change it in Settings.

![Mini mode](docs/screenshot-mini.png)

## Try it with the demo tracks

`Demo Tracks/` has 16 short, royalty-free loops with known tempos (86 to 150 BPM) and keys, in subfolders, as FLAC, WAV, AIFF and two low-bitrate M4As, plus one clip too short to have a BPM. Copy the folder somewhere and point Tempo Sort at the copy. They were made with `Tools/make_demo.swift`.

## Build it yourself

```bash
./build.sh          # Tempo Sort.app for this Mac
./make_dmg.sh       # dist/Tempo-Sort-<version>.dmg, Apple Silicon + Intel
```

Swift and SwiftUI, no dependencies. Needs the Xcode command line tools.

## Windows and Linux

Mac only for now. `Sources/Core` (scanning, ranges, sorting, DJ app readers, caches) has no SwiftUI or AppKit; the audio decoding uses Apple's frameworks. A Windows version would share a rewritten core and get its own native window.

## Disclaimer

Tempo Sort copies, moves and (if you ask) deletes your files. Keep a backup of your music, especially before using Move. Detected BPMs and keys can be wrong. It's provided "as is", without warranty of any kind; see [LICENSE](LICENSE) and Help → Disclaimer in the app.

## License

[MIT](LICENSE) © 2026 TechnAudioToolz

More from KB: [kevin-burns.com](https://kevin-burns.com) · [Gumroad](https://kevburns.gumroad.com) · [GitHub](https://github.com/TechnAudioToolz)
