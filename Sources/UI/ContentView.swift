import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(Key.mode) var modeRaw = SortMode.copy.rawValue
    @AppStorage(Key.other) var useOther = false
    @AppStorage(Key.useTags) var useTags = true
    @AppStorage(Key.window) var windowSetting = 0
    @AppStorage(Key.disclaimer) var accepted = 0
    @State private var confirmSort = false
    @State private var dropTargeted = false
    @State private var showLookup = false
    @ObservedObject var bank = WaveformBank.shared

    @AppStorage(MiniMode.key) var mini = false
    @AppStorage(Key.findKeys) var findKeys = true

    var body: some View {
        Group {
            if mini {
                MiniView()
            } else {
                full
            }
        }
        .onAppear { if mini { MiniMode.apply(true) } }
        .onChange(of: mini) { _, m in MiniMode.apply(m) }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { mini.toggle() } label: {
                    Image(systemName: mini ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                }
                .help(mini ? "Full window (⌘⇧M)" : "Mini mode (⌘⇧M)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { Donate.open() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "heart.fill").foregroundStyle(.pink)
                        Text("Donate")
                    }
                }
                .help("Tempo Sort is free. If it saves you time, a donation keeps it going.")
            }
        }
    }

    var full: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 360)
                .layoutPriority(1)
                .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            TrackList()
        }
        .frame(minWidth: 1240, minHeight: 680)
        .sheet(isPresented: Binding(get: { accepted < Disclaimer.version }, set: { _ in })) {
            DisclaimerSheet(required: true) { accepted = Disclaimer.version }
        }
        .sheet(isPresented: $showLookup) { LookupSheet { showLookup = false } }
        .confirmationDialog(confirmTitle, isPresented: $confirmSort) {
            Button(model.mode == .move ? "Move \(model.plan.count) Tracks" : "Copy \(model.plan.count) Tracks") { model.sort() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(confirmMessage) }
        .onChange(of: windowSetting) { _, _ in if model.phase != .idle { model.phase = .idle } }
        .onChange(of: useTags) { _, _ in if model.phase != .idle { model.phase = .idle } }
        .onChange(of: sortByRaw) { _, v in
            if v == SortBy.key.rawValue, model.tracks.contains(where: \.needsKey) { model.phase = .idle }
        }
    }

    // MARK: Left column: the three steps and the button

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    folderStep
                    sortStep
                    modeStep
                }
                .padding(20)
            }
            Divider()
            actionArea.padding(20)
        }
    }

    func stepTitle(_ n: Int, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text("\(n)").font(.caption.bold()).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Circle().fill(Color.accentColor))
            Text(title).font(.headline)
        }
    }

    var folderStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepTitle(1, "Music folder")
            Button(action: model.chooseFolder) {
                HStack(spacing: 10) {
                    Image(systemName: model.folder == nil ? "folder.badge.plus" : "folder.fill")
                        .font(.title2).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.folder?.lastPathComponent ?? "Choose a folder…").font(.body.weight(.medium))
                        Text(model.folder.map { shortPath($0.path) } ?? "or drop one here")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(dropTargeted ? 0.12 : 0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropTargeted ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
            .dropDestination(for: URL.self) { urls, _ in
                guard let u = urls.first, (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return false }
                model.folder = u; return true
            } isTargeted: { dropTargeted = $0 }
            if model.folder != nil {
                HStack {
                    Text("\(model.tracks.count) audio file\(model.tracks.count == 1 ? "" : "s"), subfolders included")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .controlSize(.small)
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(model.busy)
                        .help("Look for new, changed or removed files (⌘R)")
                }
            }
        }
    }

    @AppStorage(Key.sortBy) var sortByRaw = SortBy.bpm.rawValue
    @AppStorage(Key.keyGrouping) var keyGroupingRaw = KeyGrouping.each.rawValue

    /// Step 2: sort by BPM ranges or by key.
    var sortStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $sortByRaw) {
                Text("BPM ranges").tag(SortBy.bpm.rawValue)
                Text("Key (Camelot)").tag(SortBy.key.rawValue)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(model.busy)
            if sortByRaw == SortBy.key.rawValue { keyStep } else { rangesStep }
        }
    }

    var keyStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepTitle(2, "Key folders")
            Picker("", selection: $keyGroupingRaw) {
                ForEach(KeyGrouping.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup).labelsHidden().disabled(model.busy)
            let folders = model.keyFolders
            if folders.isEmpty {
                Text(model.phase == .idle ? "Find keys first: each track goes into a folder for its Camelot key, like \(model.folder?.lastPathComponent ?? "Music")/8A."
                                          : "No keys found yet.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(folders, id: \.0) { f in
                        HStack(spacing: 4) {
                            Text(f.0).font(.caption.monospaced().bold())
                            Text("\(f.1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(model.color(for: f.0).opacity(0.25)))
                    }
                }
            }
            Text("Keys come from the file name (8A - …), then the key tag, then your DJ apps, then detection from the audio. Detected keys are estimates: hover one to see how sure it is.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var rangesStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                stepTitle(2, "BPM ranges")
                Spacer()
                Menu("Presets") {
                    Button("Hip-hop and R&B: 60–80, 80–95, 95–110") { model.usePreset([(60, 80), (80, 95), (95, 110)]) }
                    Button("House and techno: 115–122, 122–126, 126–130, 130–140") { model.usePreset([(115, 122), (122, 126), (126, 130), (130, 140)]) }
                    Button("Open format: 70–90, 90–110, 110–125, 125–140, 140–180") { model.usePreset([(70, 90), (90, 110), (110, 125), (125, 140), (140, 180)]) }
                    Button("Workout: 100–120, 120–140, 140–160") { model.usePreset([(100, 120), (120, 140), (140, 160)]) }
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(model.busy)
            }
            ForEach($model.ranges) { $r in
                RangeRow(range: $r, color: model.color(for: r.folderName),
                         count: model.phase == .idle ? nil : model.count(in: r),
                         canRemove: model.ranges.count > TempoRange.minCount,
                         folder: model.folder?.lastPathComponent) { model.removeRange(r) }
                    .disabled(model.busy)
            }
            if model.ranges.count < TempoRange.maxCount {
                Button { model.addRange() } label: { Label("Add range", systemImage: "plus") }
                    .buttonStyle(.borderless).disabled(model.busy)
            }
            if let p = model.rangeProblem {
                Label(p, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            } else {
                Text("A track right on a border (like 100) goes to the first range that has it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var modeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            stepTitle(3, "Copy or move")
            Picker("", selection: $modeRaw) {
                Text("Copy").tag(SortMode.copy.rawValue)
                Text("Move").tag(SortMode.move.rawValue)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(model.busy)
            if modeRaw == SortMode.move.rawValue {
                Label("Tracks leave their current folders. You can undo right after.", systemImage: "arrow.right.doc.on.clipboard")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Label("Originals stay where they are. Copies use extra disk space.", systemImage: "doc.on.doc")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(sortByRaw == SortBy.key.rawValue ? "Put tracks with no key in “\(TempoRange.noKeyFolderName)”"
                                                    : "Put tracks outside every range in “\(TempoRange.otherFolderName)”", isOn: $useOther)
                .font(.callout).disabled(model.busy)
        }
    }

    // MARK: The big button

    @ViewBuilder
    var actionArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.phase {
            case .scanning(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Finding BPMs… \(done) of \(total)").font(.callout)
                }
                Button("Stop", action: model.stop).frame(maxWidth: .infinity)
            case .lookingUp(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Looking up BPMs online… \(done) of \(total)").font(.callout)
                }
                Button("Stop", action: model.stop).frame(maxWidth: .infinity)
            case .sorting(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("\(model.lastMode == .move ? "Moving" : "Copying")… \(done) of \(total)").font(.callout)
                }
                Button("Stop", action: model.stop).frame(maxWidth: .infinity)
            case .idle:
                big(model.folder == nil ? "Choose a folder first" : (sortByRaw == SortBy.key.rawValue || findKeys ? "Find BPMs and keys of \(model.tracks.count)" : "Find BPMs of \(model.tracks.count) tracks"),
                    icon: "waveform.badge.magnifyingglass", enabled: model.folder != nil && !model.tracks.isEmpty) { model.scan() }
            case .ready, .finished:
                let n = model.plan.count
                big(n == 0 ? "Nothing to \(model.mode.rawValue)" : "\(model.mode == .move ? "Move" : "Copy") \(n) track\(n == 1 ? "" : "s")",
                    icon: model.mode == .move ? "arrow.right.doc.on.clipboard" : "doc.on.doc",
                    enabled: n > 0 && model.rangeProblem == nil) { confirmSort = true }
                let missing = model.lookupNoBPM.count + model.lookupUnsure.count
                if missing > 0 {
                    Button { showLookup = true } label: {
                        Label("Verify \(missing) BPM\(missing == 1 ? "" : "s") online…", systemImage: "globe")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .help("Look up tracks with no BPM, or an unsure one, on Deezer and AcousticBrainz")
                }
                HStack {
                    Button("Scan again") { model.scan() }.buttonStyle(.borderless).font(.caption)
                    Spacer()
                    if !model.lastOps.isEmpty {
                        Button("Undo \(model.lastMode == .move ? "move" : "copy")") { model.undo() }.font(.caption)
                    }
                }
            }
            waveformControl
            if let m = model.message {
                Text(m).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.phase == .finished, model.message?.contains("Not enough") == false {
                    Button("Show in Finder", action: model.revealFolder).font(.caption)
                }
            }
        }
    }

    /// Bottom-left: make waveform overviews (decodes whole tracks, so only when asked; each is saved).
    @ViewBuilder
    var waveformControl: some View {
        if model.folder != nil, !model.tracks.isEmpty {
            if let p = bank.progress {
                HStack(spacing: 8) {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                    Text("Waveforms \(p.done)/\(p.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Stop") { bank.stop() }.controlSize(.small)
                }
            } else {
                let missing = bank.missing(in: model.tracks.map(\.url)).count
                if missing > 0 {
                    Button { bank.analyze(model.tracks.map(\.url)) } label: {
                        Label("Analyze waveforms (\(missing))", systemImage: "waveform.path")
                            .frame(maxWidth: .infinity)
                    }
                    .help("Draws each track's waveform in the list and the player. Reads every track in full, so it takes a while on big folders; each one is saved and only done once.")
                }
            }
        }
    }

    func big(_ title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.title3.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!enabled)
        .keyboardShortcut(.defaultAction)
    }

    var confirmTitle: String {
        "\(model.mode == .move ? "Move" : "Copy") \(model.plan.count) tracks into BPM folders?"
    }

    var confirmMessage: String {
        let folders = Set(model.plan.compactMap { model.target(for: $0) }).sorted().joined(separator: ", ")
        let place = model.folder?.lastPathComponent ?? "your folder"
        if model.mode == .move {
            return "They'll be moved into \(folders) inside “\(place)”. Nothing is overwritten: a name that's taken gets a number. You can undo this right after. Make sure you have a backup."
        }
        return "Copies go into \(folders) inside “\(place)” and take about \(bytes(model.copyBytes)). Your originals aren't changed."
    }

    func shortPath(_ p: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }
}

// MARK: - One range: low – high, the folder it makes, how many tracks

struct RangeRow: View {
    @Binding var range: TempoRange
    var color: Color
    var count: Int?
    var canRemove: Bool
    var folder: String?
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 6, height: 22)
                field($range.low)
                Text("–").foregroundStyle(.secondary)
                field($range.high)
                Text("BPM").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                if let count {
                    Text("\(count)").font(.callout.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(color.opacity(0.18)))
                        .help("\(count) track\(count == 1 ? "" : "s") go here")
                }
                Button(action: onRemove) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).disabled(!canRemove).help("Remove this range")
            }
            Text("→ \(folder.map { "\($0)/" } ?? "")\(range.folderName)")
                .font(.caption.monospaced()).foregroundStyle(.secondary).padding(.leading, 12)
        }
    }

    func field(_ v: Binding<Int>) -> some View {
        TextField("", value: v, format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder).frame(width: 52).multilineTextAlignment(.trailing)
    }
}


// MARK: - Asking before anything goes online

struct LookupSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var includeNoBPM = true
    @State private var includeUnsure = true
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Verify BPMs online", systemImage: "globe").font(.title2.bold())
            Text("Tempo Sort can look up tracks it couldn't find a BPM for, or wasn't sure about, in two free online music databases.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Toggle("\(model.lookupNoBPM.count) track\(model.lookupNoBPM.count == 1 ? "" : "s") with no BPM", isOn: $includeNoBPM)
                    .disabled(model.lookupNoBPM.isEmpty)
                Toggle("\(model.lookupUnsure.count) unsure detection\(model.lookupUnsure.count == 1 ? "" : "s") (marked ?)", isOn: $includeUnsure)
                    .disabled(model.lookupUnsure.isEmpty)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Sends only each track's artist and title, from its tags or file name.", systemImage: "paperplane")
                    Label("Never sends the audio, file names, folders or anything about you.", systemImage: "lock")
                    Label("Asks Deezer first, then MusicBrainz and AcousticBrainz. No account needed.", systemImage: "server.rack")
                    Label("Online BPMs are catalog data and can be wrong, or half or double the tempo.", systemImage: "exclamationmark.triangle")
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            Text("Broken files and clips under 8 seconds are skipped. Found BPMs show a globe icon; hover to see the match.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button("Look Up \(count) Track\(count == 1 ? "" : "s")") {
                    onClose()
                    if includeNoBPM { model.lookupOnline(includeUnsure: includeUnsure) }
                    else { model.lookupOnlineUnsureOnly() }
                }
                .keyboardShortcut(.defaultAction).disabled(count == 0)
            }
        }
        .padding(22).frame(width: 500)
    }

    var count: Int { (includeNoBPM ? model.lookupNoBPM.count : 0) + (includeUnsure ? model.lookupUnsure.count : 0) }
}
