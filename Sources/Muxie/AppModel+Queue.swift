// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import SwiftUI
import AppKit

extension AppModel {
    var queueHeld: Bool { queueHoldFlag && queueJobs.contains { $0.isPaused } }
    func restorePersistedQueue() {
        guard queueJobs.isEmpty, let saved = QueuePersistence.load() else { return }
        queueJobs = saved.jobs.map { item in
            var job = item.job
            if item.wasInterrupted { job.interruptedNote = L10n.string("Will restart from the beginning.") }
            return job
        }
        queueHoldFlag = saved.hold
        queueResumePending = saved.resumePending || saved.jobs.contains(where: \.wasInterrupted)
        if !queueResumePending { scheduleNextQueueJob() }
    }
    func continuePersistedQueue() {
        queueResumePending = false
        queueHoldFlag = false
        schedulePersistedSave()
        scheduleNextQueueJob()
    }
    /// Queues the open project for export and starts a new project.
    func enqueueExport(to output: URL) {
        guard addQueueJob(to: output) != nil else { return }
        reset()
    }
    /// Adds a snapshot of the open project to the queue (later edits do not change it) and starts it when it is its turn.
    @discardableResult func addQueueJob(to output: URL) -> UUID? {
        let target = output.standardizedFileURL.resolvingSymlinksInPath()
        let taken = queueJobs.filter(\.isPending).map { $0.output.standardizedFileURL.resolvingSymlinksInPath() }
        if taken.contains(target) {
            fail(L10n.string("Another queued export already uses this output path."))
            return nil
        }
        let job = QueueJob.snapshot(sources: sources, tracks: tracks, mode: exportMode, output: output, quality: exportMode == .compress ? compressQuality : nil)
        queueJobs.append(job)
        ExportNotifications.requestAuthorizationIfNeeded()
        schedulePersistedSave()
        scheduleNextQueueJob()
        return job.id
    }
    func schedulePersistedSave() {
        persistQueueTask?.cancel()
        let jobs = queueJobs
        let hold = queueHoldFlag
        let resume = queueResumePending
        persistQueueTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            QueuePersistence.save(jobs: jobs, hold: hold, resumePending: resume)
        }
    }
    /// One job runs at a time. A paused job does not count as running, so another job can run meanwhile.
    func scheduleNextQueueJob() {
        if queueJobs.contains(where: { $0.isRunning }) { return }
        if queueHeld { endQueueSleep(); return }
        if let next = queueJobs.first(where: { $0.state == .queued }) { startQueueJob(next.id); return }
        // Nothing else is waiting: carry on with a paused job instead of leaving it forgotten.
        if let paused = queueJobs.first(where: { $0.isPaused }) { resumeQueueJob(paused.id); return }
        guard activeQueueTasks == 0 else { return }
        let failedCount = queueJobs.filter { if case .failed = $0.state { return true }; return false }.count
        if failedCount > 0 { fail(L10n.format("Queued exports failed: %lld. The export queue shows the details.", failedCount)) }
        if !queueJobs.contains(where: \.isPending) {
            let doneCount = queueJobs.filter { $0.state == .done }.count
            if doneCount > 0 || failedCount > 0 { ExportNotifications.notifyQueueSummary(done: doneCount, failed: failedCount) }
            QueuePersistence.clear()
        }
        schedulePersistedSave()
        endQueueSleep()
        ExportActivity.shared.active = false
        ExportActivity.shared.cancel = nil
        if ExportActivity.shared.terminating { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    private func beginQueueSleep() {
        if !queueSleeping { IdleSleepActivity.begin(); queueSleeping = true }
    }
    private func endQueueSleep() {
        if queueSleeping { IdleSleepActivity.end(); queueSleeping = false }
    }
    private func startQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }), queueJobs[index].state == .queued else { return }
        queueHoldFlag = false
        beginQueueSleep()
        queueJobs[index].state = .running(progress: 0)
        let running = RunningJob()
        queueRunning[id] = running
        ExportActivity.shared.active = true
        ExportActivity.shared.cancel = { [weak self] in MainActor.assumeIsolated { self?.queueRunning.values.forEach { $0.cancel() } } }
        activeQueueTasks += 1
        Task { @MainActor in
            await runQueueJob(id, running: running)
            activeQueueTasks -= 1
            scheduleNextQueueJob()
        }
    }
    func pauseQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }), case .running(let value) = queueJobs[index].state else { return }
        queueRunning[id]?.pause()
        queueJobs[index].state = .paused(progress: value)
        queueHoldFlag = true
        endQueueSleep()
    }
    /// Resume a paused job. Only while no other job is running.
    func resumeQueueJob(_ id: UUID) {
        guard !queueJobs.contains(where: { $0.isRunning }),
              let index = queueJobs.firstIndex(where: { $0.id == id }), case .paused(let value) = queueJobs[index].state else { return }
        queueHoldFlag = false
        beginQueueSleep()
        queueJobs[index].state = .running(progress: value)
        queueRunning[id]?.resume()
    }
    /// Start a waiting job now. Only while no other job is running (for example while one is paused); the paused job stays paused.
    func runQueueJobNow(_ id: UUID) {
        guard !queueJobs.contains(where: { $0.isRunning }),
              let index = queueJobs.firstIndex(where: { $0.id == id }), queueJobs[index].state == .queued else { return }
        moveQueueJobToFront(id)
        startQueueJob(id)
    }
    /// Put a waiting job first among the waiting jobs, so it runs next.
    func moveQueueJobToFront(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }), queueJobs[index].state == .queued,
              let firstWaiting = queueJobs.firstIndex(where: { $0.state == .queued }), firstWaiting < index else { return }
        let moved = queueJobs.remove(at: index)
        queueJobs.insert(moved, at: firstWaiting)
    }
    private func runQueueJob(_ jobID: UUID, running: RunningJob) async {
        progress = 0
        var workingSources = self[job: jobID].sources
        var stagedWMV: [URL] = []
        defer { for url in stagedWMV { WMVImport.remove(url) } }
        let mode = self[job: jobID].mode
        let output = self[job: jobID].output
        let planTracks = self[job: jobID].tracks
        defer {
            detachQueueISO(jobID: jobID)
            queueRunning[jobID] = nil
        }
        if let missing = missingQueueSources(job: self[job: jobID]) {
            self[job: jobID].state = .failed(missing)
            progress = 0
            notifyQueueJob(self[job: jobID])
            return
        }
        // The encoder and quality chosen when the job was queued; the toolbar may have changed since.
        let encoder = self[job: jobID].encoder ?? CompressEncoder.current
        let quality = self[job: jobID].quality ?? CompressQuality()
        let compressTarget = mode == .compress && quality.mode == .targetSize ? quality.targetBytes : nil
        do {
            let originalWMV = workingSources.compactMap { source -> URL? in
                guard let original = source.originURL, WMVImport.isWMV(original) else { return nil }
                return original
            }
            if !originalWMV.isEmpty {
                let preliminary = ExportPlan(sources: workingSources, tracks: planTracks)
                let destination = output.deletingLastPathComponent()
                try ExportSpace.verifySpace(mode: mode, plan: preliminary, destination: destination, compressTarget: compressTarget)
                try WMVImport.verifySpace(inputs: originalWMV, outputDirectory: destination, exportBytes: ExportSpace.requiredBytes(mode: mode, plan: preliminary, compressTarget: compressTarget))
            }
            try await ensureQueueISOMounted(jobID: jobID, sources: &workingSources)
            // Copying a WMV into MKV is the "Preparing" phase; with several WMV sources each takes an equal share.
            let wmvIndices = workingSources.indices.filter { workingSources[$0].originURL.map(WMVImport.isWMV) == true }
            for (step, index) in wmvIndices.enumerated() {
                guard let original = workingSources[index].originURL else { continue }
                let staging = try WMVImport.stagingURL()
                stagedWMV.append(staging)
                let count = Double(wmvIndices.count)
                let report: @Sendable (JobProgress) -> Void = { update in
                    var scaled = update
                    scaled.value = (Double(step) + update.value) / count
                    scaled.phase = .prepare
                    Task { @MainActor in self.updateQueueProgress(jobID: jobID, update: scaled) }
                }
                try await Task.detached(priority: .userInitiated) { try WMVImport.remux(original, to: staging, job: running, progress: report) }.value
                workingSources[index].url = staging
            }
        } catch is CancellationError {
            self[job: jobID].state = .cancelled
            progress = 0
            schedulePersistedSave()
            return
        } catch {
            self[job: jobID].state = .failed(error.localizedDescription)
            progress = 0
            return
        }
        let plan = ExportPlan(sources: workingSources, tracks: planTracks)
        guard let engine = Engine.executable else {
            self[job: jobID].state = .failed(L10n.string("The bundled mkvmerge is missing. Reinstall Muxie."))
            return
        }
        if mode == .compress, Engine.handbrakeExecutable == nil {
            self[job: jobID].state = .failed(L10n.string("The bundled HandBrakeCLI is missing. Reinstall Muxie."))
            return
        }
        if mode == .mp4, Engine.ffmpegExecutable == nil {
            self[job: jobID].state = .failed(L10n.string("The bundled FFmpeg is missing. Reinstall Muxie."))
            return
        }
        do {
            try ExportSpace.verifySpace(mode: mode, plan: plan, destination: output.deletingLastPathComponent(), compressTarget: compressTarget)
        } catch {
            self[job: jobID].state = .failed(error.localizedDescription)
            return
        }
        do {
            let handbrake = Engine.handbrakeExecutable
            let ffmpeg = Engine.ffmpegExecutable
            let warnings = try await Task.detached(priority: .userInitiated) { [running] in
                let report: @Sendable (JobProgress) -> Void = { update in
                    Task { @MainActor in self.updateQueueProgress(jobID: jobID, update: update) }
                }
                switch mode {
                case .compress:
                    guard let handbrake else { throw MuxError.message(L10n.string("The bundled HandBrakeCLI is missing. Reinstall Muxie.")) }
                    return try Engine.exportCompressed(plan: plan, output: output, mkvmerge: engine, handbrake: handbrake, job: running, encoder: encoder, quality: quality, progress: report)
                case .mp4:
                    guard let ffmpeg else { throw MuxError.message(L10n.string("The bundled FFmpeg is missing. Reinstall Muxie.")) }
                    return try Engine.exportMP4(plan: plan, output: output, mkvmerge: engine, ffmpeg: ffmpeg, job: running, progress: report)
                case .mux:
                    return try Engine.export(plan: plan, output: output, engine: engine, job: running, progress: report)
                }
            }.value
            self[job: jobID].warning = warnings
            self[job: jobID].state = .done
            progress = 1
            notifyQueueJob(self[job: jobID])
        } catch is CancellationError {
            self[job: jobID].state = .cancelled
            progress = 0
        } catch {
            self[job: jobID].state = .failed(error.localizedDescription)
            progress = 0
            notifyQueueJob(self[job: jobID])
        }
        schedulePersistedSave()
    }
    private func missingQueueSources(job: QueueJob) -> String? {
        let fm = FileManager.default
        for source in job.sources {
            let path = (source.originURL ?? source.url).path
            if !fm.fileExists(atPath: path) { return L10n.format("Source file is missing: %@", URL(fileURLWithPath: path).lastPathComponent) }
        }
        return nil
    }
    private func notifyQueueJob(_ job: QueueJob) {
        guard !sessionNotifications.contains(job.id) else { return }
        sessionNotifications.insert(job.id)
        switch job.state {
        case .done:
            ExportNotifications.notify(title: L10n.string("Export finished"), body: job.output.lastPathComponent, output: job.output)
        case .failed(let text):
            ExportNotifications.notify(title: L10n.string("Export failed"), body: text.components(separatedBy: .newlines).first ?? job.output.lastPathComponent, output: nil)
        default: break
        }
    }
    /// Job lookup by id. Writes to a job that no longer exists are ignored.
    private subscript(job id: UUID) -> QueueJob {
        get { queueJobs.first { $0.id == id } ?? QueueJob(id: id, sources: [], tracks: [], mode: .mux, output: URL(fileURLWithPath: "/"), state: .cancelled, warning: nil) }
        set { if let i = queueJobs.firstIndex(where: { $0.id == id }) { queueJobs[i] = newValue } }
    }
    private func updateQueueProgress(jobID: UUID, update: JobProgress) {
        guard let index = queueJobs.firstIndex(where: { $0.id == jobID }) else { return }
        switch queueJobs[index].state {
        case .running:
            queueJobs[index].state = .running(progress: update.value)
        case .paused:
            queueJobs[index].state = .paused(progress: update.value)
        default: return
        }
        queueJobs[index].progressPhase = update.phase
        queueJobs[index].progressFPS = update.fps
        queueJobs[index].progressETA = update.etaSeconds
        progress = update.value
    }
    func cancelQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .running, .paused: queueRunning[id]?.cancel()
        case .queued: queueJobs[index].state = .cancelled
        default: break
        }
    }
    func removeQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .running, .paused: queueRunning[id]?.cancel()
        case .queued: queueJobs.remove(at: index)
        case .done, .failed, .cancelled: queueJobs.remove(at: index)
        }
        schedulePersistedSave()
    }
    func clearFinishedQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .done, .failed, .cancelled: queueJobs.remove(at: index)
        default: break
        }
    }
    func revealQueueOutput(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func copyQueueFailure(_ id: UUID) {
        guard let job = queueJobs.first(where: { $0.id == id }), case .failed(let text) = job.state else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Waits until the job has finished (done, failed or cancelled) and its task has ended.
    func waitForQueueJob(_ id: UUID) async {
        while queueJobs.contains(where: { $0.id == id && $0.isPending }) || activeQueueTasks > 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func waitForQueueIdle() async {
        while queueHasPendingExport || activeQueueTasks > 0 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
