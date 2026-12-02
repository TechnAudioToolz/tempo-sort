#!/bin/zsh
# Packages the app for download: Apple Silicon + Intel build, an Applications shortcut,
# the license and a short "How to open" note.   ./make_dmg.sh -> dist/Tempo-Sort-<version>.dmg
set -euo pipefail
cd "${0:A:h}"
UNIVERSAL=1 ./build.sh
APP="Tempo Sort.app"
VERSION="$(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleShortVersionString)"
mkdir -p dist
DMG="dist/Tempo-Sort-$VERSION.dmg"
STAGE="$(mktemp -d)/Tempo Sort"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP"
ln -s /Applications "$STAGE/Applications"
cp LICENSE "$STAGE/License.txt"
cat > "$STAGE/How to open.txt" <<TXT
Tempo Sort $VERSION

1. Drag "Tempo Sort" onto the Applications folder.
2. Open it from Applications.

The first time, macOS may say it can't check the app for malicious software. That's because
this free app isn't registered with Apple. To open it anyway:

   System Settings > Privacy and Security > scroll down > "Open Anyway"

You only need to do this once.

What it does: pick a music folder. Tempo Sort finds the BPM and key of every track in it and
its subfolders, shows each file's type, size, bitrate, sample rate and bit depth, and copies
or moves tracks into folders by BPM range (like 80bpm-100bpm) or Camelot key (like 8A).

It reads BPMs and keys your DJ apps already found (Traktor, Serato, Rekordbox, Engine DJ, Mixxx),
read-only. It never changes your tags or your DJ apps' files.

Works offline. It only goes online if you click "Verify BPMs online", and then sends only
each chosen track's artist and title. Needs macOS 14 Sonoma or newer. Apple Silicon and Intel.

USE AT YOUR OWN RISK. Tempo Sort copies, moves and (if you ask) deletes your files. Deleted
tracks go to the macOS Trash. Keep a backup of your music, especially before using Move.
Detected BPMs and keys can be wrong. The software is provided "as is",
without warranty of any kind; the authors are not liable for any lost or moved files or other
damage from its use. See License.txt and Help > Disclaimer in the app.

github.com/TechnAudioToolz/tempo-sort  |  kevin-burns.com  |  kevburns.gumroad.com
TXT
rm -f "$DMG"
hdiutil create -volname "Tempo Sort" -srcfolder "$STAGE" -ov -format UDZO "$DMG" > /dev/null
rm -rf "$(dirname "$STAGE")"
hdiutil verify "$DMG" > /dev/null && echo "verified"
ls -l "$DMG"
