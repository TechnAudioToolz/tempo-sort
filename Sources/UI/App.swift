import SwiftUI
import AppKit

@main
struct TempoSortApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @State private var showDisclaimer = false
    @AppStorage(MiniMode.key) private var mini = false

    var body: some Scene {
        WindowGroup("Tempo Sort") {
            ContentView()
                .environmentObject(model)
                .sheet(isPresented: $showDisclaimer) { DisclaimerSheet(required: false) { showDisclaimer = false } }
                .task { await Snapshot.runIfAsked(model) }
        }
        .defaultSize(width: 1400, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Music Folder…") { model.chooseFolder() }.keyboardShortcut("o")
            }
            CommandGroup(after: .toolbar) {
                Button(mini ? "Full Window" : "Mini Mode") { mini.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                Button("Find BPMs Again (Ignore Saved)") { model.scan(rescanAll: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.folder == nil || model.busy)
            }
            CommandGroup(replacing: .help) {
                Button("Donate to Support Tempo Sort…") { Donate.open() }
                Divider()
                Button("Disclaimer") { showDisclaimer = true }
                Button("Show Logs Folder") {
                    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("Tempo Sort/Logs", isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }
            }
        }

        Settings {
            SettingsView().environmentObject(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Key.useTags) var useTags = true
    @AppStorage(Key.window) var windowSetting = 0
    @AppStorage(Key.libraries) var useLibraries = true
    @AppStorage(Key.minKbps) var minKbps = 320
    @AppStorage(Key.flagSampleRate) var flagSampleRate = true
    @AppStorage(Key.findKeys) var findKeys = true
    @AppStorage(Key.exportFormat) var exportFormat = ExportFormat.csv.rawValue
    @State private var cleared = false
    @State private var libSummary = "looking…"

    var body: some View {
        Form {
            Section("Finding the BPM") {
                Text("Order: 1. the file's BPM tag  2. a DJ app's library  3. detection from the audio  4. online, only when you click Verify.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Use the BPM in the file's tag when there is one", isOn: $useTags)
                Text("ID3v2.2–2.4 (MP3, WAV, AIFF, FLAC), MP4/M4A, FLAC comments and Serato's tag. Usually right and instant.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Use BPMs from DJ apps on this Mac", isOn: $useLibraries)
                Text("Rekordbox, Traktor, Serato, Engine DJ and Mixxx: read only, nothing is changed. Found: \(libSummary)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Detected tempos fall between", selection: $windowSetting) {
                    Text("Automatic (\(Analyzer.automaticWindow(for: model.ranges))–\(Analyzer.automaticWindow(for: model.ranges) * 2), from your ranges)").tag(0)
                    ForEach([60, 70, 80, 85, 90, 100], id: \.self) { Text("\($0)–\($0 * 2) BPM").tag($0) }
                }
                Text("Detection can't always tell 85 from 170 (double time). It always answers inside this window. Automatic starts it at your lowest range.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Keys") {
                Toggle("Find each track's key (Camelot) when finding BPMs", isOn: $findKeys)
                Text("From the file name (Mixed In Key's “8A - …”), the key tag, your DJ apps, then detection from the audio. Detection is an estimate: on a tested library it matched Mixed In Key about 30% of the time (Traktor 37%, Mixxx 45%), and half the time it gave a key that mixes with the right one.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Quality check") {
                Picker("Flag tracks below", selection: $minKbps) {
                    ForEach([128, 160, 192, 224, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) }
                }
                Toggle("Also flag sample rates below 44.1 kHz", isOn: $flagSampleRate)
                Picker("Export lists as", selection: $exportFormat) {
                    ForEach(ExportFormat.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Text("Click “Below \(minKbps) kbps” above the track list to see them, then Export… to save the list. The bitrate check only applies to lossy files (MP3, AAC, OGG, WMA): a lossless file's bitrate depends on the music, not its quality.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Saved BPMs") {
                HStack {
                    Text("BPMs are remembered, so scanning the same files again is instant.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(cleared ? "Forgotten" : "Forget saved BPMs") { BPMCache.shared.clear(); cleared = true; model.phase = .idle }
                        .disabled(cleared)
                    Button("Forget waveforms") { WaveformStore.clear() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onChange(of: windowSetting) { _, _ in model.phase = .idle }
        .onChange(of: useLibraries) { _, _ in model.phase = .idle }
        .task {
            libSummary = await Task.detached { DJLibraries.shared.load(); return DJLibraries.shared.summary }.value
        }
    }
}

// MARK: - Disclaimer

enum Disclaimer {
    static let version = 2
    static let text = """
    Tempo Sort copies or moves your files. Please read this before you use it.

    Back up first. Moving changes where your files live. Keep a backup of your music before sorting, especially before using Move.

    BPMs can be wrong. Detected tempos are an estimate. A track can land in the wrong folder, often at half or double its real tempo. BPM tags in your files can also be wrong. Check the list before you sort.

    Your files, your choice. You choose the folder, the ranges and whether files are copied or moved. Tempo Sort doesn't change the contents of your audio files, and it never overwrites a file: a name that's already taken gets a number. Copies use extra disk space.

    Other apps and online data. Tempo Sort can read BPMs that DJ apps on your Mac (Rekordbox, Traktor, Serato, Engine DJ, Mixxx) have saved; it only reads them and never changes those apps' files. Those apps are made by other companies and their BPMs can be wrong. Tempo Sort works offline. Only if you click Verify BPMs online does it send each chosen track's artist and title (never the audio, file names or anything about you) to Deezer and MusicBrainz/AcousticBrainz, which are run by others under their own terms. Online BPMs can be wrong, or half or double the real tempo.

    No warranty. Tempo Sort is provided "as is", without warranty of any kind, express or implied, including merchantability, fitness for a particular purpose and non-infringement.

    Limitation of liability. To the fullest extent the law allows, the author is not liable for any loss of data, files, time, income or any other damage, direct or indirect, arising from using or not being able to use Tempo Sort, even if told such damage was possible. If your law doesn't allow some of these limits, they apply as far as it does.

    By clicking I Agree you accept these terms.
    """
}

struct DisclaimerSheet: View {
    var required: Bool
    var onAgree: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Before you start", systemImage: "exclamationmark.shield.fill")
                .font(.title2.bold()).foregroundStyle(.orange)
            ScrollView {
                Text(Disclaimer.text).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 320)
            HStack {
                if required { Button("Quit") { NSApp.terminate(nil) } }
                Spacer()
                Button(required ? "I Agree" : "Close", action: onAgree).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 500)
        .interactiveDismissDisabled(required)
    }
}

// MARK: - Donate

enum Donate {
    /// The donation page ships inside the app and opens in the default browser (Venmo, Cash App, or a Gumroad tip).
    static func open() {
        if let page = Bundle.main.url(forResource: "donate", withExtension: "html") { NSWorkspace.shared.open(page) }
        else if let u = URL(string: "https://kevburns.gumroad.com/l/temposort") { NSWorkspace.shared.open(u) }
    }
}
