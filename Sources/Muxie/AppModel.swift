// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The open project (sources and tracks) and the export queue. Observable: a view redraws only when a property it read
/// changes, so queue progress updates no longer re-evaluate every view that uses the model.
@Observable @MainActor final class AppModel {
    var sources: [MediaSource] = []
    var tracks: [MediaTrack] = []
    var selected: UUID?
    var importing = false
    var progress: Double = 0
    var completed: URL?
    var warning: String?
    var error: String?
    var showError = false
    var showAbout = false
    var showQueue = false
    var filter: TrackFilter = .all
    var trackPage = 0
    var workspaceScreenHeight: CGFloat = 900
    var exportMode: ExportMode = .mux
    /// Whether the user has picked MKV or MP4 for Mux. Not remembered: every file (and every switch back from Compress)
    /// starts with no container, and Export waits for the choice.
    var muxContainerChosen = false
    var compressEligible = true
    var queueJobs: [QueueJob] = []
    var queueResumePending = false
    var compressQuality = CompressQuality()
    @ObservationIgnored var job: RunningJob?
    @ObservationIgnored var persistQueueTask: Task<Void, Never>?
    @ObservationIgnored var sessionNotifications = Set<UUID>()
    @ObservationIgnored var isoMounts: [UUID: BluRayMount] = [:]
    /// Per queue job (a paused job keeps its disc mounted while another job runs), then per source.
    @ObservationIgnored var queueISOMounts: [UUID: [UUID: BluRayMount]] = [:]
    @ObservationIgnored var queueRunning: [UUID: RunningJob] = [:]
    @ObservationIgnored var activeQueueTasks = 0
    /// Set when the user pauses: the queue waits for Resume or Run Now instead of starting the next job.
    @ObservationIgnored var queueHoldFlag = false
    @ObservationIgnored var queueSleeping = false
    /// The first checked video track: it decides which export modes are offered.
    var checkedVideo: MediaTrack? { tracks.first { $0.kind == .video && $0.enabled } }
    /// Compress profile of the checked video, for showing the default quality values.
    var compressProfile: CompressProfile { CompressProfile(height: checkedVideo?.pixelHeight ?? 1080, width: checkedVideo?.pixelWidth) }
    /// MP4 copies the video as it is, so it needs a codec MP4 carries (H.264, HEVC or AV1).
    var mp4Eligible: Bool { checkedVideo.map { MP4Remux.videoSupported(codec: $0.codec) } ?? true }
    /// Every mode the current tracks allow (Mux as MKV or MP4, and Compress).
    var availableModes: [ExportMode] {
        [.mux] + (mp4Eligible ? [.mp4] : []) + (compressEligible ? [.compress] : [])
    }
    /// The switch above the Export button: Mux and, when the video allows it, Compress.
    var primaryModes: [ExportMode] { [.mux] + (compressEligible ? [.compress] : []) }
    /// The container choice under Mux; offered only when the video can go into an MP4 (otherwise Mux is MKV).
    var muxContainers: [ExportMode] { mp4Eligible ? [.mux, .mp4] : [] }
    /// Mux waits for MKV or MP4 to be picked; with MKV as the only container there is nothing to pick.
    var needsMuxContainer: Bool { exportMode.isRemux && !muxContainers.isEmpty && !muxContainerChosen }
    /// Top-level switch: picking Mux again (from Compress) asks for the container afresh.
    func choosePrimaryMode(_ mode: ExportMode) {
        guard mode.primary != exportMode.primary else { return }
        exportMode = mode.primary
        muxContainerChosen = false
    }
    func chooseMuxContainer(_ mode: ExportMode) {
        guard mode.isRemux, availableModes.contains(mode) else { return }
        exportMode = mode
        muxContainerChosen = true
    }
    /// Checked tracks an MP4 export would leave out, marked in the track list before exporting.
    var mp4LeftOutIDs: Set<UUID> {
        guard exportMode == .mp4 else { return [] }
        return Set(ExportPlan(sources: sources, tracks: tracks).mp4LeftOut.map(\.id))
    }
    var active: MediaTrack? { tracks.first { $0.id == selected } }
    var enabled: [MediaTrack] { tracks.filter(\.enabled) }
    var busy: Bool { importing || queueHasPendingExport }
    var queueHasPendingExport: Bool { queueJobs.contains { $0.isPending } }
    var queueBadgeCount: Int { queueJobs.filter { $0.isPending }.count }
    var runningQueueJob: QueueJob? { queueJobs.first { $0.isRunning } }
    var queueActivityActive: Bool { runningQueueJob != nil }
    var canExport: Bool {
        guard !importing, Engine.executable != nil, checkedVideo != nil else { return false }
        if needsMuxContainer { return false }
        switch exportMode {
        case .mux: return true
        case .mp4: return mp4Eligible && Engine.ffmpegExecutable != nil
        case .compress: return compressEligible && Engine.handbrakeExecutable != nil
        }
    }
    var totalBytes: Int64 { sources.reduce(0) { $0 + $1.byteSize } }
    var filtered: [MediaTrack] { tracks.filter(filter.includes) }
    var tracksPerPage: Int {
        let capacity = WorkspaceLayout.pageCapacity(screenHeight: workspaceScreenHeight)
        return tracks.count > capacity ? WorkspaceLayout.pageCapacity(screenHeight: workspaceScreenHeight, pagination: true) : capacity
    }
    var reservesPagination: Bool { tracks.count > tracksPerPage }
    var reservedTrackRows: Int { max(1, min(tracks.count, tracksPerPage)) }
    var pageCount: Int { max(1, Int(ceil(Double(filtered.count) / Double(tracksPerPage)))) }
    var currentTrackPage: Int { min(max(0, trackPage), pageCount - 1) }
    var pagedTracks: [MediaTrack] { Array(filtered.dropFirst(currentTrackPage * tracksPerPage).prefix(tracksPerPage)) }
    var minimumTrackSectionHeight: CGFloat { WorkspaceLayout.trackSectionHeight(rows: reservedTrackRows, pagination: reservesPagination) }
    var minimumContentHeight: CGFloat { sources.isEmpty ? 280 : WorkspaceLayout.minimumContentHeight(rows: reservedTrackRows, pagination: reservesPagination) }
    func displayName(for track: MediaTrack) -> String {
        if !track.name.isEmpty { return track.name }
        let peers = tracks.filter { $0.kind == track.kind }
        guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == track.id }) else { return track.kindName }
        return "\(track.kindName) \(index + 1)"
    }
    func fail(_ text: String) { error = text; showError = true }
    func openFiles(additional: Bool = false) {
        guard !importing else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = additional
        panel.title = L10n.string(additional ? "Add Tracks" : "Open Video")
        panel.prompt = L10n.string(additional ? "Add" : "Open")
        if let source = sources.first { panel.directoryURL = source.displayURL.deletingLastPathComponent() }
        panel.allowedContentTypes = (["iso"] + ["mkv", "mp4", "m4v", "mov", "avi", "wmv", "asf", "webm", "mka", "mks", "srt", "ass", "ssa", "vtt", "sup", "ac3", "eac3", "dts", "aac", "m4a", "mp3", "flac", "wav", "ogg", "opus"]).compactMap { UTType(filenameExtension: $0) }
        panel.begin { [weak self] result in if result == .OK { Task { @MainActor in await self?.importFiles(panel.urls) } } }
    }
    func importFiles(_ urls: [URL]) async {
        guard !importing, !urls.isEmpty else { return }
        guard let engine = Engine.executable else { fail(L10n.string("The bundled mkvmerge is missing. Reinstall Muxie.")); return }
        importing = true; completed = nil; warning = nil
        var failures: [String] = []
        for url in urls {
            guard url.isFileURL else { continue }
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            if sources.contains(where: { $0.displayURL.standardizedFileURL.resolvingSymlinksInPath() == canonical }) { continue }
            if url.pathExtension.lowercased() == "iso" {
                if !isoMounts.isEmpty || sources.contains(where: { $0.originURL?.pathExtension.lowercased() == "iso" }) {
                    failures.append(L10n.string("Only one disc image can be open at a time."))
                    continue
                }
                if !sources.isEmpty { failures.append(L10n.string("Open the disc image before adding other files.")); continue }
            }
            var openedMount: BluRayMount?
            var stagedWMV: URL?
            do {
                let importURL: URL
                let originURL: URL?
                let sourceBytes: Int64
                var appendedParts: [URL] = []
                if url.pathExtension.lowercased() == "iso" {
                    let mount = try await Task.detached(priority: .userInitiated) { try BluRayISO.attach(iso: canonical) }.value
                    openedMount = mount
                    importURL = mount.mediaURL
                    appendedParts = mount.extraParts
                    originURL = canonical
                    sourceBytes = mount.inputBytes
                } else if WMVImport.isWMV(canonical) {
                    let staging = try WMVImport.stagingURL()
                    stagedWMV = staging
                    try await Task.detached(priority: .userInitiated) { try WMVImport.remux(canonical, to: staging, probe: true) }.value
                    importURL = staging
                    originURL = canonical
                    sourceBytes = Int64((try? canonical.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                } else {
                    importURL = canonical
                    originURL = nil
                    sourceBytes = Int64((try? importURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                // Everything that reads the file runs off the main thread: the probe, the Dolby Vision record,
                // an MP4's hvcC box and the subtitle character set.
                let (probe, fileDVProfile, mp4HEVC, subtitleCharset) = try await Task.detached(priority: .userInitiated) { () throws -> (Probe, Int?, String?, String?) in
                    let probe = try Engine.identify(importURL, engine: engine)
                    let container = (probe.container.type ?? "").lowercased()
                    let hasHEVC = probe.tracks.contains { $0.kind == .video && CodecName.isHEVC($0.codec) }
                    let isMP4 = container.contains("mp4") || container.contains("quicktime")
                    let readable = container.contains("matroska") || isMP4
                    // Both records sit near one end of the file: read the ends once for both.
                    let ends = hasHEVC && readable ? Engine.fileEnds(importURL) : Data()
                    let dvProfile = hasHEVC && readable ? VideoHDR.dolbyVisionProfile(containerBytes: ends) : nil
                    let hvcC = hasHEVC && isMP4 ? Engine.mp4HEVCConfigurationHex(in: ends) : nil
                    return (probe, dvProfile, hvcC, SubtitleCharset.detect(fileURL: importURL))
                }.value
                let supported = probe.tracks.filter { $0.kind != nil }
                guard !supported.isEmpty else { throw MuxError.message(L10n.format("%@ contains no supported tracks.", url.lastPathComponent)) }
                let isPrimary = sources.isEmpty
                if isPrimary && !supported.contains(where: { $0.kind == .video }) { throw MuxError.message(L10n.string("Open a video before adding audio or subtitles.")) }
                let sourceID = UUID()
                let dvdPlan = openedMount?.dvd
                let container = dvdPlan != nil ? "DVD-Video" : (originURL.map(WMVImport.isWMV) == true ? "Windows Media" : (probe.container.type ?? importURL.pathExtension.uppercased()))
                sources.append(MediaSource(id: sourceID, url: importURL, originURL: originURL, container: container, byteSize: sourceBytes, appendedParts: appendedParts, dvd: dvdPlan))
                stagedWMV = nil // The source now owns the temporary remux.
                if let m = openedMount { isoMounts[sourceID] = m; openedMount = nil }
                var added = supported.compactMap { t in
                    t.kind.map { MediaTrack(probed: t, kind: $0, sourceID: sourceID, isPrimary: isPrimary, fileDVProfile: fileDVProfile, mp4HEVCConfiguration: { mp4HEVC }, subtitleCharset: subtitleCharset) }
                }
                if let dvdPlan { added = Self.dvdTracks(added, plan: dvdPlan, probe: probe, sourceID: sourceID) }
                if isPrimary { TrackAutoSelect.apply(&added) }
                tracks += added
            } catch {
                if let openedMount { BluRayISO.detach(openedMount) }
                if let stagedWMV { WMVImport.remove(stagedWMV) }
                failures.append(error.localizedDescription)
            }
        }
        importing = false
        exportMode = .mux
        muxContainerChosen = false
        refreshCompressEligibility()
        if !failures.isEmpty { fail(failures.joined(separator: "\n\n")) }
    }
    /// DVD tracks: audio languages and names from the IFO (a VOB carries none), plus the subtitle streams,
    /// which mkvmerge cannot read from a VOB and Muxie extracts itself at export.
    static func dvdTracks(_ probed: [MediaTrack], plan: DVDTitlePlan, probe: Probe, sourceID: UUID) -> [MediaTrack] {
        var tracks = probed
        for index in tracks.indices where tracks[index].kind == .audio {
            guard let raw = probe.tracks.first(where: { $0.id == tracks[index].trackID }),
                  let stream = plan.audio.first(where: { $0.streamID == raw.properties.stream_id && ($0.subStreamID == nil || $0.subStreamID == raw.properties.sub_stream_id) }) else { continue }
            if !stream.language.isEmpty { tracks[index].language = stream.language }
            if tracks[index].name.isEmpty { tracks[index].name = stream.name }
        }
        for stream in plan.subtitles {
            tracks.append(MediaTrack(sourceID: sourceID, trackID: DVDTitlePlan.subtitleTrackID(subStreamID: stream.subStreamID), kind: .subtitles, codec: "VobSub", name: stream.name, language: stream.language.isEmpty ? "und" : stream.language, isDefault: false, isForced: stream.forced, enabled: false, detail: "DVD"))
        }
        return tracks
    }
    /// Compress is hidden when the video is already HEVC 10-bit at 1080p or below; MP4 when its codec cannot go into MP4.
    /// A mode that is no longer offered falls back to Mux.
    func refreshCompressEligibility() {
        if let video = checkedVideo {
            let already = CodecName.isHEVC(video.codec)
                && Engine.hevcBitDepth(fromCodecPrivate: video.codecPrivateHex) == 10
                && (video.pixelHeight ?? 9999) <= 1080
            compressEligible = !already
        } else {
            compressEligible = true
        }
        if !availableModes.contains(exportMode) { exportMode = .mux; muxContainerChosen = false }
    }
    func hdrCompressWarning() -> String? {
        guard exportMode == .compress else { return nil }
        let profiles = tracks.filter { $0.enabled && $0.kind == .video }.compactMap { $0.dolbyVisionProfile ?? VideoHDR.dolbyVisionProfile(codecPrivateHex: $0.codecPrivateHex) }
        return VideoHDR.compressExportWarning(dolbyVisionProfiles: profiles)
    }
    func binding(_ id: UUID, _ keyPath: WritableKeyPath<MediaTrack, String>) -> Binding<String> {
        Binding(get: { self.tracks.first { $0.id == id }?[keyPath: keyPath] ?? "" }, set: { value in
            if let i = self.tracks.firstIndex(where: { $0.id == id }) { self.tracks[i][keyPath: keyPath] = value; self.completed = nil }
        })
    }
    func boolBinding(_ id: UUID, _ keyPath: WritableKeyPath<MediaTrack, Bool>) -> Binding<Bool> {
        Binding(get: { self.tracks.first { $0.id == id }?[keyPath: keyPath] ?? false }, set: { value in
            guard let i = self.tracks.firstIndex(where: { $0.id == id }) else { return }
            if keyPath == \.isDefault && value {
                let kind = self.tracks[i].kind
                for index in self.tracks.indices where self.tracks[index].kind == kind { self.tracks[index].isDefault = false }
            }
            self.tracks[i][keyPath: keyPath] = value; self.completed = nil
            if keyPath == \MediaTrack.enabled { self.refreshCompressEligibility() }
        })
    }
    func intBinding(_ id: UUID, _ keyPath: WritableKeyPath<MediaTrack, Int>) -> Binding<Int> {
        Binding(get: { self.tracks.first { $0.id == id }?[keyPath: keyPath] ?? 0 }, set: { value in
            if let i = self.tracks.firstIndex(where: { $0.id == id }) { self.tracks[i][keyPath: keyPath] = value; self.completed = nil }
        })
    }
    func optionalIntBinding(_ id: UUID, numerator: WritableKeyPath<MediaTrack, Int?>, denominator: WritableKeyPath<MediaTrack, Int?>) -> Binding<String> {
        Binding(get: {
            guard let track = self.tracks.first(where: { $0.id == id }), let num = track[keyPath: numerator], let den = track[keyPath: denominator], den != 0 else { return "" }
            return "\(num)/\(den)"
        }, set: { raw in
            guard let i = self.tracks.firstIndex(where: { $0.id == id }) else { return }
            let cleaned = raw.trimmingCharacters(in: .whitespaces)
            if cleaned.isEmpty {
                self.tracks[i][keyPath: numerator] = nil
                self.tracks[i][keyPath: denominator] = nil
            } else {
                let parts = cleaned.split(separator: "/").map(String.init)
                if parts.count == 2, let num = Int(parts[0]), let den = Int(parts[1]), den != 0 {
                    self.tracks[i][keyPath: numerator] = num
                    self.tracks[i][keyPath: denominator] = den
                }
            }
            self.completed = nil
        })
    }
    func removeSource(_ source: MediaSource) {
        guard !importing, source.id != sources.first?.id else { return }
        tracks.removeAll { $0.sourceID == source.id }; sources.removeAll { $0.id == source.id }
        if let mount = isoMounts.removeValue(forKey: source.id) { BluRayISO.detach(mount) }
        WMVImport.removeImports([source])
        if !tracks.contains(where: { $0.id == selected }) { selected = tracks.first?.id }; completed = nil
    }
    func reset() {
        guard !importing else { return }
        detachAllISO()
        WMVImport.removeImports(sources)
        sources = []; tracks = []; selected = nil; completed = nil; warning = nil; filter = .all; trackPage = 0
        exportMode = .mux; muxContainerChosen = false; compressEligible = true; compressQuality = CompressQuality()
    }
    func prepareForQuit() {
        QueuePersistence.saveForTermination(jobs: queueJobs, hold: queueHoldFlag, resumePending: queueResumePending)
        queueJobs.removeAll()
        WMVImport.removeImports(sources)
        detachAllISO()
        detachAllQueueISO()
    }
    func exportPanel() {
        guard canExport, let source = sources.first else { return }
        if let hdrWarning = hdrCompressWarning() {
            let alert = NSAlert()
            alert.messageText = L10n.string("HDR and Dolby Vision")
            alert.informativeText = hdrWarning
            alert.addButton(withTitle: L10n.string("Continue"))
            alert.addButton(withTitle: L10n.string("Cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return }
        }
        ExportNotifications.requestAuthorizationIfNeeded()
        // Mux writes MKV (mkvmerge); MP4 and Compress write MP4, which Apple devices and browsers play natively.
        let fileExtension = exportMode.fileExtension
        let panel = NSSavePanel(); panel.title = L10n.string(fileExtension == "mp4" ? "Export MP4" : "Export MKV"); panel.prompt = L10n.string("Export"); panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: fileExtension) ?? .data]
        let baseName = source.displayURL.deletingPathExtension().lastPathComponent
        let sameExtension = source.displayURL.pathExtension.lowercased() == fileExtension
        if let scene = sceneName(from: baseName) {
            panel.nameFieldStringValue = scene
        } else if exportMode == .compress {
            panel.nameFieldStringValue = baseName + "-compressed.mp4"
        } else {
            panel.nameFieldStringValue = baseName + (sameExtension ? "-muxie." : ".") + fileExtension
        }
        panel.directoryURL = source.displayURL.deletingLastPathComponent()
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.enqueueExport(to: url) }
        }
    }
    /// Exports now through the export queue and waits for the result, keeping the project open (the window's Export
    /// queues the job and starts a new project instead). Integration tests use this, so they run the real queue path.
    func export(to output: URL) async {
        guard canExport || (!sources.isEmpty && Engine.executable != nil) else { return }
        progress = 0; completed = nil; warning = nil
        guard let id = addQueueJob(to: output) else { return }
        await waitForQueueJob(id)
        // Like the window, leave no disc image mounted after an export (the queue mounted its own copy).
        detachAllISO()
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        let finished = queueJobs.remove(at: index)
        switch finished.state {
        case .done: progress = 1; completed = output; warning = finished.warning
        case .failed(let text): progress = 0; fail(text)
        default: progress = 0
        }
        schedulePersistedSave()
    }
    func reveal() { if let url = completed { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
}

/// Whether exports are running, for the quit confirmation (read from the app delegate, outside SwiftUI).
final class ExportActivity { static let shared = ExportActivity(); var active = false; var terminating = false; var cancel: (() -> Void)? }
