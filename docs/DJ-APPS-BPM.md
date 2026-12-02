# Where DJ apps keep your BPMs

Researched November 2026 from published sources and checked against a real library of about 6,000 MP3s.
"Checked here" means we found the app's own fingerprint in real files or settings on a Mac that runs it.

## The table

| App | Saves BPM in its own database | Writes BPM into the music file | How you can tell it wrote the file | Where the database is (macOS) | WAV files | Checked here |
|---|---|---|---|---|---|---|
| **Traktor** | Yes: `collection.nml` | **Yes**, standard BPM tag (`TBPM`) plus its own block | `PRIV` frame named `TRAKTOR4` in the ID3 tag | `~/Documents/Native Instruments/Traktor x.y/collection.nml` | Adds an ID3 block to WAVs | 2,062 MP3s carry Traktor's frame; 2,103 of 3,000 MP3s with a BPM tag came from Traktor |
| **Serato DJ** | Yes: `_Serato_` folder | **Yes**, standard BPM tag plus its own frames | `GEOB` frames named `Serato Autotags`, `Serato Markers_`… (Autotags holds BPM and gain) | `~/Music/_Serato_/database V2` (and `_Serato_` on each external drive) | Writes into WAVs too | 279 MP3s carry Serato frames, 184 also have a BPM tag |
| **Rekordbox** | Yes: encrypted `master.db`, plus analysis files | **No.** Never writes analysed BPM to files | Nothing: BPM stays in Rekordbox | `~/Library/Pioneer/rekordbox/master.db` (encrypted); beat grids in `share/PIONEER/USBANLZ/…/ANLZ0000.DAT` (readable, file name only) | Same as other formats: nothing written | 3,493 analysis files; none of it in the music files |
| **Engine DJ** | Yes: SQLite `m.db` | **No.** Analysed BPM, key, cues and loops stay in the database (artist, title, comments can be saved to MP3/FLAC) | Nothing | `~/Music/Engine Library/Database2/m.db` (and an Engine Library on each exported drive) | Never touched | 2,568 tracks in the database |
| **Mixxx** | Yes: SQLite `mixxxdb.sqlite` | **Only if you turn it on**: Preferences → Library → write modified track metadata into file tags (off by default) | No marker of its own | `~/Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx/mixxxdb.sqlite` | Follows the same setting | Setting is off here (`SyncTrackMetadataExport 0`); 2,506 BPMs in its database only |
| *VirtualDJ* (not asked, for reference) | Yes: XML database per drive | Optional, a preference controls it | | `database.xml` per drive | | not installed |
| *djay Pro* (not asked) | Yes: app container or iCloud | Only BPM and key, when you edit them | | sandboxed app container | | not installed |

## What it means

- **Only Traktor and Serato put BPMs into your files.** Rekordbox and Engine DJ never do, and Mixxx doesn't unless you switch it on.
- So a library analysed in Rekordbox, Engine DJ or Mixxx has **BPMs that no other app can see**. Move the files, change apps or lose the database, and the BPMs are gone.
- Even Traktor and Serato only write the files they've analysed, and both also add their own private data that other apps ignore.
- On the Mac we checked, the DJ apps agreed with the BPM tags in the files 99% of the time (2,161 agreed, 26 didn't; most of the 26 were Mixxx reading 140 as 93).

## What Tempo Sort does with this

It looks in this order and stops at the first answer:

1. **The file's own BPM tag**: ID3v2.2, 2.3 and 2.4 (`TBPM`) in MP3, WAV, AIFF and FLAC; MP4/M4A tags; FLAC comments; and Serato's `Serato Autotags` frame. This catches everything Traktor and Serato wrote.
2. **DJ app libraries on the Mac**, read-only: Traktor's `collection.nml`, Serato's `database V2`, Engine DJ's `m.db`, Mixxx's `mixxxdb.sqlite`, Rekordbox's analysis files (matched by file name) and any Rekordbox XML export. This finds the BPMs Rekordbox, Engine DJ and Mixxx keep to themselves.
3. **Its own detection** from the audio (three slices of each track; 95% right on full tracks we tested).
4. **Online**, only when you click Verify: Deezer, then MusicBrainz/AcousticBrainz, artist and title only.

It never writes to another app's files, and it never changes your music files' tags.

Notes and limits: Rekordbox's main database is encrypted, so only its analysis files (file names) and XML exports are read. Serato's database reader follows the published format but hasn't been tested against a real Serato library yet.

## Sources

- Digital DJ Tips, "DJ Software Secrets: Where Your Info Really Lives" (updated May 2025): https://www.digitaldjtips.com/dj-software-secrets/
- Serato GEOB frames reverse-engineered: https://homepages.rub.de/jan.holthuis/reversing-seratos-geob-tags.html
- Traktor tag writing mode (community): https://community.native-instruments.com/discussion/45433/traktor-id3-tagging-bpm-key-energy-level-and-third-party-softwares
- Mixxx library manual: https://github.com/mixxxdj/manual/blob/2.4/source/chapters/library.rst
- Mixxx metadata export bug discussion: https://bugs.launchpad.net/bugs/1752697
- Rekordbox 6 database format (encrypted master.db): https://pyrekordbox.readthedocs.io/en/latest/formats/db6.html
- Engine DJ community, writing tags to file: https://community.enginedj.com/t/writing-tags-to-file/58329
