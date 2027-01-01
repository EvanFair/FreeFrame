import SwiftUI
import UniformTypeIdentifiers

/// Settings: what happens after each take, looks and LUTs, screen tools, video, photo and storage.
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var store: TakeStore
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var importMessage: String?
    /// Bumped after an import or delete so the look list redraws.
    @State private var lookListVersion = 0

    var body: some View {
        NavigationStack {
            Form {
                afterEachTake
                clipNames
                looks
                screenTools
                video
                photo
                storage
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let id = try LookEngine.shared.importCube(from: url)
                        settings.lookID = id
                        lookListVersion += 1
                        importMessage = "Imported \(url.deletingPathExtension().lastPathComponent)"
                    } catch {
                        importMessage = error.localizedDescription
                    }
                case .failure(let error):
                    importMessage = error.localizedDescription
                }
            }
            .alert(importMessage ?? "", isPresented: Binding(get: { importMessage != nil },
                                                             set: { if !$0 { importMessage = nil } })) {
                Button("OK", role: .cancel) {}
            }
        }
        .onAppear { store.reload() }
    }

    // MARK: - Sections

    private var afterEachTake: some View {
        Section {
            Toggle("Keep take in the app library", isOn: $settings.keepInLibrary)
            Toggle("Save full 4:3 to Photos", isOn: $settings.autoSaveOpenGate)
            Toggle("Save the shape I held the phone in", isOn: $settings.autoSaveMatching)
            Toggle("Always save horizontal 16:9", isOn: $settings.autoSaveHorizontal)
            Toggle("Always save vertical 9:16", isOn: $settings.autoSaveVertical)
        } header: {
            Text("After each video or photo")
        } footer: {
            Text("Nothing goes to Photos unless you switch it on here or export from the library. \"The shape I held the phone in\" saves 16:9 when the phone was sideways and 9:16 when it was upright, using the motion sensors. Saved copies use a centred frame and the look you shot with. If nothing goes to Photos, the take always stays in the app.")
        }
    }

    private var clipNames: some View {
        Section {
            Stepper("Reel \(settings.reel)", value: $settings.reel, in: 1...999)
            LabeledContent("Next clip", value: settings.upcomingClipName)
            Button("Start clips again at 1") { settings.nextClip = 1 }
        } header: {
            Text("Clip names")
        } footer: {
            Text("Each video and photo gets a name like A001C007, as on a cinema camera: reel 1, clip 7. Start a new reel for each shoot day.")
        }
    }

    private var looks: some View {
        Section {
            Picker("Look", selection: $settings.lookID) {
                ForEach(LookEngine.shared.allLooks()) { look in
                    VStack(alignment: .leading) {
                        Text(look.name)
                        Text(look.note).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(look.id)
                }
            }
            .pickerStyle(.navigationLink)
            .id(lookListVersion)
            Toggle("Film grain", isOn: $settings.filmGrain)
            Button("Import a .cube LUT…") { showImporter = true }
            ForEach(LookEngine.shared.importedLooks()) { look in
                Text(look.name)
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            LookEngine.shared.deleteImported(look)
                            if settings.lookID == look.id { settings.lookID = LookEngine.naturalID }
                            lookListVersion += 1
                        }
                    }
            }
            .id(lookListVersion)
        } header: {
            Text("Look and LUTs")
        } footer: {
            Text("Each look is our own, modelled on the traits of a well-known film or cinema finish. You see it live while shooting. The take itself is kept clean and the look is added when you export, so you can change it later in the library. Rec.709 Standard is a clean contrast curve, since the iPhone 13 already records standard Rec.709 video. Imported LUTs go at the end of the list; swipe one to delete it.")
        }
    }

    private var screenTools: some View {
        Section {
            Toggle("Level", isOn: $settings.showLevel)
            Toggle("Grid", isOn: $settings.showGrid)
            Toggle("Dim outside the guides", isOn: $settings.dimOutsideGuides)
            Toggle("Histogram", isOn: $settings.showHistogram)
            Toggle("Zebras (bright warning)", isOn: $settings.zebra)
            if settings.zebra {
                Picker("Zebras from", selection: $settings.zebraLevel) {
                    Text("90%").tag(0.90)
                    Text("95%").tag(0.95)
                    Text("100%").tag(1.0)
                }
            }
            Toggle("Focus peaking", isOn: $settings.focusPeaking)
            Toggle("Sound meters", isOn: $settings.showAudioMeters)
            Picker("Extra guide", selection: $settings.extraGuide) {
                ForEach(ExtraGuide.allCases) { guide in
                    Text(guide.label).tag(guide)
                }
            }
        } header: {
            Text("Screen")
        } footer: {
            Text("The 16:9 and 9:16 guides are always on. The one that matches how you hold the phone is drawn stronger.")
        }
    }

    private var video: some View {
        Section {
            Picker("Resolution", selection: $settings.formatID) {
                Text("Automatic").tag("")
                ForEach(camera.formatOptions) { option in
                    Text(option.isSafeForVideo ? option.label : "\(option.label) (may not record)").tag(option.id)
                }
            }
            Picker("Frame rate", selection: $settings.frameRate) {
                ForEach([24, 25, 30, 60], id: \.self) { fps in
                    Text("\(fps) fps").tag(fps)
                }
            }
            Toggle("HEVC (smaller files)", isOn: $settings.useHEVC)
            Picker("Stabilisation", selection: $settings.stabilisation) {
                ForEach(StabilisationSetting.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            LabeledContent("Recording now", value: camera.activeFormatLabel)
        } header: {
            Text("Video")
        } footer: {
            Text("Only the 4:3 sizes this camera reports are listed. Automatic picks the largest size the video encoder can handle. If a size can't do the frame rate you pick, it uses its fastest rate.")
        }
    }

    private var photo: some View {
        Section("Photo") {
            Toggle("HEIF (smaller files)", isOn: $settings.photoHEIF)
            Picker("Self-timer", selection: $settings.photoTimer) {
                Text("Off").tag(0)
                Text("3 seconds").tag(3)
                Text("10 seconds").tag(10)
            }
            Picker("Flash", selection: $settings.flash) {
                Text("Off").tag(FlashSetting.off)
                Text("Auto").tag(FlashSetting.auto)
                Text("On").tag(FlashSetting.on)
            }
        }
    }

    private var storage: some View {
        Section {
            LabeledContent("Videos and photos", value: "\(store.takes.count)")
            LabeledContent("Space used",
                           value: ByteCountFormatter.string(fromByteCount: store.totalBytes(), countStyle: .file))
        } header: {
            Text("Storage")
        } footer: {
            Text("Takes are also in the Files app under On My iPhone > FreeFrame > Takes. Delete one by long-pressing it in the library.")
        }
    }
}
