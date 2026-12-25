// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

private let accent = Color("AccentColor")
/// Native Liquid Glass button (system `.glass` style, capsule shape). `compact: false` is the large variant.
struct NeutralGlassButtonStyle: ButtonStyle {
    var compact = true
    var padded = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        // Own glass capsule instead of `.glass`: the system style picks up the app accent as a coloured fill.
        configuration.label.foregroundStyle(.primary)
            .padding(.horizontal, padded ? (compact ? 14 : 26) : 0)
            .padding(.vertical, padded ? (compact ? 6 : 10) : 0)
            .glassEffect(.regular.interactive(), in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}
/// A faint graphite backdrop with a muted gray-green glow, so glass has something to refract instead of a flat fill.
/// Used as the fallback when the system asks for reduced transparency.
private struct GlassBackdrop: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [accent.opacity(0.30), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [accent.opacity(0.20), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 480)
        }.ignoresSafeArea()
    }
}
/// Behind-window blur: the desktop shows through, heavily blurred, under a smoky graphite tint.
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .hudWindow
        view.state = .active  // stay frosted when the window is not key
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
/// Makes the hosting window transparent so the behind-window blur reaches the title bar.
private struct TransparentWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
private struct FrostedBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        Group {
            if reduceTransparency { GlassBackdrop() }
            else {
                ZStack {
                    BehindWindowBlur()
                    // Smoky graphite in dark mode; a milky veil in light mode.
                    (colorScheme == .dark ? Color.black.opacity(0.38) : Color.white.opacity(0.30))
                }.ignoresSafeArea()
            }
        }.background(TransparentWindow())
    }
}
/// The one high-contrast control on screen: solid white with dark text (inverted in light mode).
struct PrimarySolidButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme
    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = colorScheme == .dark ? .white : .black
        let text: Color = colorScheme == .dark ? .black : .white
        let fillOpacity: Double = enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35
        return configuration.label.foregroundStyle(text.opacity(enabled ? 0.9 : 0.5))
            .background(Capsule().fill(fill.opacity(fillOpacity)))
            .shadow(color: .black.opacity(enabled ? 0.25 : 0), radius: 8, y: 3)
    }
}
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var targeted = false
    @State private var showCompactInspector = false
    @State private var showQuality = false
    @AppStorage(CompressEncoder.defaultsKey) private var encoderRaw = CompressEncoder.software.rawValue
    /// Separate from `body` so the type checker handles the toolbar on its own (the combined expression timed out).
    private var usesFastEncoder: Bool { encoderRaw == CompressEncoder.hardware.rawValue }
    private var fastEncoderTint: Color { usesFastEncoder ? Color.yellow : Color.secondary }
    private var qualityTint: Color { model.compressQuality.mode == .standard ? Color.secondary : Color.yellow }
    private var showsCompressTools: Bool { !model.sources.isEmpty && model.exportMode == .compress }
    private func toggleFastEncoder() {
        encoderRaw = (usesFastEncoder ? CompressEncoder.software : CompressEncoder.hardware).rawValue
    }
    @ToolbarContentBuilder private var mainToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if showsCompressTools {
                Button { toggleFastEncoder() } label: {
                    Image(systemName: "bolt.fill").foregroundStyle(fastEncoderTint)
                }
                .help("Fast mode: hardware encoding, quicker but larger files").disabled(model.importing)
                Button { showQuality.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(qualityTint)
                }
                .help("Compress quality").disabled(model.importing)
                .popover(isPresented: $showQuality, arrowEdge: .bottom) {
                    CompressQualityPanel(encoder: CompressEncoder(rawValue: encoderRaw) ?? .software).environment(model)
                }
            }
            if !model.sources.isEmpty {
                Button { model.reset() } label: { Image(systemName: "doc.badge.plus") }.help("New Project").disabled(model.importing)
                Button { model.openFiles(additional: true) } label: { Label("Add Tracks", systemImage: "plus") }.disabled(model.importing)
            }
        }
    }
    /// The inspector is a full-height side panel (first track row down to the window bottom).
    /// Only a narrow window, or one too short for this track's fields, falls back to the sheet.
    private func usesCompactInspector(_ size: CGSize) -> Bool {
        let sidePanelHeight: CGFloat = size.height - WorkspaceLayout.inspectorTopInset - CGFloat(14)
        let tooNarrow: Bool = size.width < CGFloat(720)
        let tooShort: Bool = sidePanelHeight < WorkspaceLayout.inspectorHeight(kind: model.active?.kind)
        return tooNarrow || tooShort
    }
    private var exportControls: some View {
        VStack(spacing: 0) {
            modeSwitch.disabled(model.importing)
            containerChoice.disabled(model.importing).padding(.top, 12).padding(.bottom, 16)
            Button { model.exportPanel() } label: {
                Text("Export").font(.system(size: 16, weight: .semibold))
                    .frame(width: 150, height: 42)
            }
                .buttonStyle(PrimarySolidButtonStyle())
                .disabled(!model.canExport)
        }
        .frame(height: WorkspaceLayout.exportHeight)
    }
    @ViewBuilder private var activityArea: some View {
        if model.importing { importingBar }
        else { Color.clear }
    }
    private func workspace(compact: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                trackList(compact: compact)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .frame(minHeight: model.minimumTrackSectionHeight, maxHeight: .infinity, alignment: .top)
                exportControls
                activityArea.frame(height: WorkspaceLayout.activityHeight)
            }
            if model.active != nil && !compact {
                inspector.frame(width: 238)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
                    .padding(.trailing, 14).padding(.top, WorkspaceLayout.inspectorTopInset).padding(.bottom, 14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
    private var queueBanner: some View {
        VStack(spacing: 0) {
            if model.queueResumePending && model.queueHasPendingExport {
                HStack(spacing: 10) {
                    Text("Saved export queue is ready.").font(.system(size: 11))
                    Spacer()
                    Button("Continue Queue") { model.continuePersistedQueue() }.buttonStyle(NeutralGlassButtonStyle())
                }.padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 12).padding(.top, 6)
            }
            QueueStripView()
        }
    }
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.importing else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let url { urls.append(url) }
            }
            await model.importFiles(urls)
        }
        return true
    }
    var body: some View {
        GeometryReader { geometry in
            if model.sources.isEmpty {
                emptyState
            } else {
                workspace(compact: usesCompactInspector(geometry.size))
            }
        }
        .background(FrostedBackdrop())
        .safeAreaInset(edge: .top, spacing: 0) { queueBanner }
        .navigationTitle(model.sources.first?.displayURL.lastPathComponent ?? "Muxie")
        .toolbar { mainToolbar }
        .sheet(isPresented: $showCompactInspector) {
            VStack(spacing: 0) {
                HStack { Spacer(); Button("Done") { showCompactInspector = false }.buttonStyle(NeutralGlassButtonStyle()).keyboardShortcut(.defaultAction) }
                    .padding(.horizontal, 18).padding(.top, 16)
                inspector
            }.frame(width: 320, height: 420)
        }
        .onAppear { model.workspaceScreenHeight = NSScreen.main?.visibleFrame.height ?? 900 }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in
            model.workspaceScreenHeight = NSScreen.main?.visibleFrame.height ?? 900
        }
        .onChange(of: model.filter) { _, _ in model.trackPage = 0 }
        .onChange(of: model.sources.isEmpty) { _, empty in if empty { showCompactInspector = false } }
        .overlay {
            if targeted { RoundedRectangle(cornerRadius: 15).strokeBorder(accent, lineWidth: 2).padding(4).allowsHitTesting(false) }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in handleDrop(providers) }
    }
    /// One glass capsule holding Mux and Compress; a glass indicator slides between them.
    private var modeSwitch: some View {
        let selection = Binding(get: { model.exportMode.primary }, set: { model.choosePrimaryMode($0) })
        return GlassSegmented(options: model.primaryModes, label: \.label, selection: selection, segmentWidth: 104)
            .help("Mux: tracks copied without re-encoding, into an MKV or an MP4. Compress: re-encode to a smaller HEVC MP4.")
    }
    /// Under Mux: MKV or MP4, picked for every file (nothing is selected until the user picks).
    /// The row keeps its height in Compress so the Export button does not move.
    @ViewBuilder private var containerChoice: some View {
        if model.exportMode.isRemux && !model.muxContainers.isEmpty {
            let selection = Binding<ExportMode?>(get: { model.muxContainerChosen ? model.exportMode : nil }, set: { if let mode = $0 { model.chooseMuxContainer(mode) } })
            GlassSegmented(options: model.muxContainers.map { Optional($0) }, labelText: { $0?.containerLabel ?? "" }, selection: selection, segmentWidth: 64, segmentHeight: 20, fontSize: 11)
                .help(model.needsMuxContainer ? "Choose MKV or MP4 to export." : "MKV keeps every track. MP4 plays on Apple devices and browsers but cannot carry DTS, TrueHD or picture subtitles.")
        } else {
            Color.clear.frame(height: 28)
        }
    }
    private var emptyState: some View {
        VStack(spacing: 24) {
            KnotMark().frame(width: 132, height: 132)
            Button { model.openFiles() } label: {
                Label("Open Video…", systemImage: "plus").font(.system(size: 13, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 5)
            }.buttonStyle(NeutralGlassButtonStyle(compact: false)).disabled(model.importing)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func trackList(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceLayout.filterGap) {
            HStack(spacing: 3) {
                ForEach(TrackFilter.allCases, id: \.self) { filter in
                    Button { model.filter = filter } label: {
                        HStack(spacing: 5) {
                            Text(filter.label)
                            Text("\(model.tracks.filter { filter.includes($0) }.count)")
                                .font(.system(size: 10, weight: .medium, design: .rounded)).opacity(0.55)
                        }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 8)
                            .foregroundStyle(model.filter == filter ? Color.primary : Color.secondary)
                            .glassEffect(model.filter == filter ? .regular.interactive() : .identity, in: Capsule())
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }.frame(height: WorkspaceLayout.filterHeight).disabled(model.importing)
            GlassEffectContainer(spacing: WorkspaceLayout.rowSpacing) {
                VStack(spacing: WorkspaceLayout.rowSpacing) {
                    ForEach(model.pagedTracks) { track in trackRow(track, compact: compact) }
                    if model.filtered.isEmpty {
                        Text("No tracks").font(.callout).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity).frame(height: WorkspaceLayout.rowHeight)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            if model.reservesPagination {
                HStack(spacing: 16) {
                    Spacer()
                    if model.pageCount > 1 {
                        Button { model.trackPage = max(0, model.currentTrackPage - 1); model.selected = nil } label: { Image(systemName: "chevron.left") }
                            .disabled(model.currentTrackPage == 0).help("Previous Page")
                        Text("\(model.currentTrackPage + 1) / \(model.pageCount)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        Button { model.trackPage = min(model.pageCount - 1, model.currentTrackPage + 1); model.selected = nil } label: { Image(systemName: "chevron.right") }
                            .disabled(model.currentTrackPage + 1 >= model.pageCount).help("Next Page")
                    }
                    Spacer()
                }.buttonStyle(.plain).frame(height: WorkspaceLayout.paginationHeight - WorkspaceLayout.filterGap)
            }
        }.padding(18)
    }
    private func trackRow(_ track: MediaTrack, compact: Bool) -> some View {
        let selected = track.id == model.selected
        let leftOutOfMP4 = model.mp4LeftOutIDs.contains(track.id)
        return HStack(spacing: 11) {
            Toggle("Include \(model.displayName(for: track))", isOn: model.boolBinding(track.id, \.enabled)).labelsHidden().toggleStyle(.checkbox)
            Image(systemName: track.symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 38, height: 39)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(model.displayName(for: track)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(track.codec + (track.detail.isEmpty ? "" : " · " + track.detail)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    if let badge = track.hdrBadge { Text(badge.rawValue).font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2).glassEffect(.identity, in: Capsule()) }
                    if track.delayMs != 0 { Text("\(track.delayMs > 0 ? "+" : "")\(track.delayMs) ms").font(.system(size: 9)).foregroundStyle(.secondary) }
                    if leftOutOfMP4 { Text("Not in MP4").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 2).glassEffect(.identity, in: Capsule()).help("MP4 cannot carry this track, so it is left out. Choose MKV to keep it.") }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 5) {
                Text(track.language.uppercased()).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                if track.isDefault { Text("Default").font(.system(size: 9)).foregroundStyle(.secondary) }
            }
        }.padding(.horizontal, 12).frame(height: WorkspaceLayout.rowHeight).contentShape(RoundedRectangle(cornerRadius: 13))
            .glassEffect(selected ? .regular.tint(accent.opacity(0.22)).interactive() : .regular.interactive(), in: RoundedRectangle(cornerRadius: 13))
            .opacity((track.enabled && !leftOutOfMP4) || selected ? 1 : 0.72)
            .onTapGesture {
                model.selected = track.id
                if compact { showCompactInspector = true }
            }
            .disabled(model.importing)
    }
    private var inspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let track = model.active {
                HStack(spacing: 10) {
                    Image(systemName: track.symbol).font(.system(size: 21)).foregroundStyle(.secondary)
                        .frame(width: 41, height: 41).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
                    Text(track.kindName).font(.system(size: 16, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Name").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    TextField("Track name", text: model.binding(track.id, \.name)).textFieldStyle(.roundedBorder).controlSize(.regular)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Language").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Picker("Language", selection: model.binding(track.id, \.language)) {
                        let languages = [("und", "Unspecified"), ("en", "English"), ("zh", "Chinese"), ("zh-Hans", "Chinese (Simplified)"), ("zh-Hant", "Chinese (Traditional)"), ("yue", "Cantonese"), ("ja", "Japanese"), ("ko", "Korean"), ("fr", "French"), ("de", "German"), ("es", "Spanish"), ("it", "Italian"), ("pt", "Portuguese"), ("ru", "Russian")]
                        ForEach(languages, id: \.0) { item in Text(item.1).tag(item.0) }
                        if !languages.contains(where: { $0.0 == track.language }) { Text(track.language).tag(track.language) }
                    }.labelsHidden().pickerStyle(.menu).controlSize(.regular).frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                Toggle("Default", isOn: model.boolBinding(track.id, \.isDefault)).font(.system(size: 12)).toggleStyle(.switch).controlSize(.small)
                if track.kind == .subtitles {
                    Toggle("Forced", isOn: model.boolBinding(track.id, \.isForced)).font(.system(size: 12)).toggleStyle(.switch).controlSize(.small)
                }
                if track.kind == .audio || track.kind == .subtitles {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Delay (ms)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Stepper(value: model.intBinding(track.id, \.delayMs), in: -12_000...12_000, step: 50) { Text("\(track.delayMs)").font(.system(size: 12, design: .monospaced)).frame(width: 64, alignment: .trailing) }
                        }
                        Text("Drift fix (e.g. 25/23.976)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        SyncDriftField(track: track).id(track.id)
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(18).frame(maxHeight: .infinity, alignment: .topLeading).disabled(model.importing)
    }
    private var importingBar: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text("Importing…").font(.system(size: 11))
            Spacer()
        }.padding(.horizontal, 16).frame(height: 40)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 15)).padding(.horizontal, 12)
    }
}
/// Keeps the text as typed ("25/23." on the way to "25/23.976") and stores the drift whenever it reads as a ratio.
/// Text that is not a ratio shows in red and is not used.
private struct SyncDriftField: View {
    @Environment(AppModel.self) private var model
    let track: MediaTrack
    @State private var text: String
    init(track: MediaTrack) {
        self.track = track
        let stored = track.syncDriftNumerator.flatMap { top in track.syncDriftDenominator.map { "\(top)/\($0)" } }
        _text = State(initialValue: stored ?? "")
    }
    var body: some View {
        TextField("Optional", text: $text).textFieldStyle(.roundedBorder)
            .foregroundStyle(text.isEmpty || SyncDrift(text) != nil ? Color.primary : Color.red)
            .onChange(of: text) { _, typed in model.setSyncDrift(track.id, SyncDrift(typed)) }
    }
}
/// Liquid Glass segmented control: a glass track with a clear, interactive glass thumb that slides to the selection.
struct GlassSegmented<Option: Hashable>: View {
    let options: [Option]
    let label: (Option) -> String
    @Binding var selection: Option
    var segmentWidth: CGFloat = 104
    var segmentHeight: CGFloat = 32
    var fontSize: CGFloat = 13
    init(options: [Option], label: KeyPath<Option, String>, selection: Binding<Option>, segmentWidth: CGFloat = 104, segmentHeight: CGFloat = 32) {
        self.options = options; self.label = { $0[keyPath: label] }; self._selection = selection
        self.segmentWidth = segmentWidth; self.segmentHeight = segmentHeight
    }
    init(options: [Option], labelText: @escaping (Option) -> String, selection: Binding<Option>, segmentWidth: CGFloat = 104, segmentHeight: CGFloat = 32, fontSize: CGFloat = 13) {
        self.options = options; self.label = labelText; self._selection = selection
        self.segmentWidth = segmentWidth; self.segmentHeight = segmentHeight; self.fontSize = fontSize
    }
    private let inset: CGFloat = 4
    var body: some View {
        // No indicator when the selection is none of the options (a choice not made yet).
        let found = options.firstIndex(of: selection)
        let index = CGFloat(found ?? 0)
        GlassEffectContainer(spacing: 0) {
            ZStack(alignment: .leading) {
                Capsule().fill(.clear)
                    .frame(width: segmentWidth * CGFloat(options.count) + inset * 2, height: segmentHeight + inset * 2)
                    .glassEffect(.regular, in: Capsule())
                Capsule().fill(.clear)
                    .frame(width: segmentWidth, height: segmentHeight)
                    .glassEffect(.clear.interactive(), in: Capsule())
                    .offset(x: inset + index * segmentWidth)
                    .opacity(found == nil ? 0 : 1)
            }
        }
        // Labels sit outside the glass container so the lens never refracts or fades them.
        .overlay(alignment: .leading) {
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    Button { withAnimation(.spring(duration: 0.4, bounce: 0.28)) { selection = option } } label: {
                        Text(label(option))
                            .font(.system(size: fontSize, weight: selection == option ? .semibold : .regular))
                            .foregroundStyle(selection == option ? Color.primary : Color.secondary)
                            .frame(width: segmentWidth, height: segmentHeight)
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(.leading, inset)
        }
    }
}
struct CompressQualityPanel: View {
    @Environment(AppModel.self) private var model
    let encoder: CompressEncoder
    var body: some View {
        @Bindable var model = model
        let profile = model.compressProfile
        VStack(alignment: .leading, spacing: 14) {
            GlassSegmented(options: CompressRateMode.allCases, label: \.label, selection: $model.compressQuality.mode, segmentWidth: 88, segmentHeight: 30)
            switch model.compressQuality.mode {
            case .standard:
                Text(encoder == .software ? "x265 RF \(profile.rf), tuned for this resolution." : "VideoToolbox quality \(profile.quality), tuned for this resolution.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            case .quality:
                if encoder == .software {
                    let range = CompressQuality.x265RFRange
                    let value = model.compressQuality.x265RF ?? profile.rf
                    Text("RF \(value)").font(.system(size: 12, weight: .medium, design: .monospaced))
                    Slider(value: Binding(get: { Double(value) }, set: { model.compressQuality.x265RF = Int($0.rounded()) }), in: Double(range.lowerBound)...Double(range.upperBound), step: 1).tint(Color.primary.opacity(0.75))
                    Text("Lower RF: better picture, bigger file. Default \(profile.rf).").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    let range = CompressQuality.vtQualityRange
                    let value = model.compressQuality.vtQuality ?? profile.quality
                    Text("Quality \(value)").font(.system(size: 12, weight: .medium, design: .monospaced))
                    Slider(value: Binding(get: { Double(value) }, set: { model.compressQuality.vtQuality = Int($0.rounded()) }), in: Double(range.lowerBound)...Double(range.upperBound), step: 1).tint(Color.primary.opacity(0.75))
                    Text("Higher quality: better picture, bigger file. Default \(profile.quality).").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            case .targetSize:
                HStack(spacing: 8) {
                    TextField("GB", value: $model.compressQuality.targetGB, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 13, design: .monospaced))
                        .frame(width: 64).padding(.vertical, 6).glassEffect(.regular, in: Capsule())
                    Text("GB").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { model.compressQuality.targetGB = max(CompressQuality.targetGBRange.lowerBound, model.compressQuality.targetGB - 0.5) } label: {
                        Image(systemName: "minus").frame(width: 14, height: 14)
                    }.buttonStyle(NeutralGlassButtonStyle()).help("Decrease by 0.5 GB")
                    Button { model.compressQuality.targetGB = min(CompressQuality.targetGBRange.upperBound, model.compressQuality.targetGB + 0.5) } label: {
                        Image(systemName: "plus").frame(width: 14, height: 14)
                    }.buttonStyle(NeutralGlassButtonStyle()).help("Increase by 0.5 GB")
                }
                Text(encoder == .software ? "Two-pass x265 at the bitrate that fills this size. Audio is included." : "VideoToolbox at the bitrate that fills this size. Audio is included.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(16).frame(width: 300)
        .onChange(of: model.compressQuality.targetGB) { _, value in
            let clamped = min(max(value, CompressQuality.targetGBRange.lowerBound), CompressQuality.targetGBRange.upperBound)
            if clamped != value { model.compressQuality.targetGB = clamped }
        }
    }
}
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 15) {
            KnotMark().frame(width: 92, height: 92)
            Text("Muxie").font(.title.weight(.semibold))
            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0").font(.callout).foregroundStyle(.secondary)
            Text("© 2026 Yunyi Tang").font(.system(size: 11)).foregroundStyle(.secondary)
            Text("GPL-2.0-only").font(.system(size: 11)).foregroundStyle(.secondary)
            Link("MKVToolNix", destination: URL(string: "https://mkvtoolnix.download/")!).font(.system(size: 11))
            Text("© Moritz Bunkus and contributors").font(.system(size: 10)).foregroundStyle(.tertiary)
            Link("FFmpeg", destination: URL(string: "https://ffmpeg.org/")!).font(.system(size: 11))
            Text("LGPL-2.1-or-later · © the FFmpeg developers").font(.system(size: 10)).foregroundStyle(.tertiary)
            Button("Done") { dismiss() }.buttonStyle(NeutralGlassButtonStyle()).keyboardShortcut(.defaultAction).padding(.top, 8)
        }.padding(30).frame(width: 320)
    }
}

/// The knot artwork on a transparent background, shown directly on the window instead of inside the Dock tile.
struct KnotMark: View {
    private static let image: NSImage? = Bundle.main.url(forResource: "Knot", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    var body: some View {
        if let image = Self.image {
            let base = Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            base.overlay {
                TimelineView(.animation) { context in
                    let cycle = 5.0, sweep = 1.6
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                    let p = min(t / sweep, 1)
                    let eased = p * p * (3 - 2 * p)
                    let c = -0.3 + eased * 1.6
                    LinearGradient(stops: [
                        .init(color: .white.opacity(0), location: c - 0.16),
                        .init(color: .white.opacity(0.55), location: c),
                        .init(color: .white.opacity(0), location: c + 0.16)
                    ], startPoint: .bottomLeading, endPoint: .topTrailing)
                    .opacity(p < 1 ? 1 : 0)
                    .blendMode(.plusLighter)
                }
                .mask(base)
                .allowsHitTesting(false)
            }
        } else {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().aspectRatio(contentMode: .fit)
        }
    }
}
