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
            if item.wasInterrupted { job.interruptedNote = "Will restart from the beginning." }
            return job
        }
        queueResumePending = queueHasPendingExport && (saved.resumePending || saved.jobs.contains(where: \.wasInterrupted))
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
            fail("Another queued export already uses this output path.")
            return nil
        }
        // Said now, while the project is still open, rather than by a failed job after its track choices are gone.
        if FileManager.default.fileExists(atPath: target.path) {
            fail("\"\(output.lastPathComponent)\" already exists, and Muxie never replaces files. Export again with a different name.")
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
        guard jobsAtQuit == nil else { return }
        persistQueueTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            QueuePersistence.save(jobs: queueJobs, hold: queueHoldFlag, resumePending: queueResumePending)
        }
    }
    /// Saves the queue and stops the running exports, which start again from the beginning after the next launch.
    /// Returns true while exports are still stopping; `onReadyToQuit` is called once they have.
    func prepareForQuit() -> Bool {
        persistQueueTask?.cancel()
        jobsAtQuit = queueJobs
        saveQueueForQuit()
        queueRunning.values.forEach { $0.cancel() }
        WMVImport.removeImports(sources)
        detachAllISO()
        return activeQueueTasks > 0
    }
    /// Jobs that quitting stopped are saved as they were before it, not as cancelled.
    private func saveQueueForQuit() {
        let before = jobsAtQuit ?? []
        let jobs = queueJobs.map { job in job.state == .cancelled ? before.first { $0.id == job.id } ?? job : job }
        QueuePersistence.save(jobs: jobs, hold: queueHoldFlag, resumePending: queueResumePending)
    }
    /// One job runs at a time. A paused job does not count as running, so another job can run meanwhile.
    func scheduleNextQueueJob() {
        if jobsAtQuit != nil {
            if activeQueueTasks == 0 { saveQueueForQuit(); onReadyToQuit?() }
            return
        }
        if queueJobs.contains(where: { $0.isRunning }) { return }
        if queueHeld { endQueueSleep(); return }
        if let next = queueJobs.first(where: { $0.state == .queued }) { startQueueJob(next.id); return }
        // Nothing else is waiting: carry on with a paused job instead of leaving it forgotten.
        if let paused = queueJobs.first(where: { $0.isPaused }) { resumeQueueJob(paused.id); return }
        guard activeQueueTasks == 0 else { return }
        reportFinishedJobs()
        schedulePersistedSave()
        endQueueSleep()
    }
    /// One alert and one summary for the jobs that finished since the last report. Older rows still listed do not count.
    private func reportFinishedJobs() {
        let done = finishedStates.filter { $0 == .done }.count
        let failed = finishedStates.count - done
        finishedStates = []
        if failed > 0 { fail(String(format: "Queued exports failed: %lld. The export queue shows the details.", failed)) }
        ExportNotifications.notifyQueueSummary(done: done, failed: failed)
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
        queueResumePending = false
        beginQueueSleep()
        queueJobs[index].state = .running(progress: 0)
        let running = RunningJob()
        queueRunning[id] = running
        activeQueueTasks += 1
        schedulePersistedSave()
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
        schedulePersistedSave()
    }
    /// Resume a paused job. Only while no other job is running.
    func resumeQueueJob(_ id: UUID) {
        guard !queueJobs.contains(where: { $0.isRunning }),
              let index = queueJobs.firstIndex(where: { $0.id == id }), case .paused(let value) = queueJobs[index].state else { return }
        queueHoldFlag = false
        beginQueueSleep()
        queueJobs[index].state = .running(progress: value)
        queueRunning[id]?.resume()
        schedulePersistedSave()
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
        schedulePersistedSave()
    }
    private func runQueueJob(_ jobID: UUID, running: RunningJob) async {
        do {
            let warning = try await performQueueJob(jobID, running: running)
            self[job: jobID].warning = warning
            self[job: jobID].state = .done
        } catch is CancellationError {
            self[job: jobID].state = .cancelled
        } catch {
            self[job: jobID].state = .failed(error.localizedDescription)
        }
        detachQueueISO(jobID: jobID)
        queueRunning[jobID] = nil
        let job = self[job: jobID]
        if job.state != .cancelled {
            finishedStates.append(job.state)
            notifyQueueJob(job)
        }
        schedulePersistedSave()
    }
    /// Runs one export and returns its warnings.
    private func performQueueJob(_ jobID: UUID, running: RunningJob) async throws -> String? {
        let job = self[job: jobID]
        if let missing = missingQueueSources(job: job) { throw MuxError.message(missing) }
        guard let engine = Engine.executable else { throw MuxError.message("The bundled mkvmerge is missing. Reinstall Muxie.") }
        // The second tool of the mode: HandBrakeCLI for Compress, FFmpeg for MP4 (Mux needs only mkvmerge).
        let helper: URL
        switch job.mode {
        case .mux:
            helper = engine
        case .compress:
            guard let handbrake = Engine.handbrakeExecutable else { throw MuxError.message("The bundled HandBrakeCLI is missing. Reinstall Muxie.") }
            helper = handbrake
        case .mp4:
            guard let ffmpeg = Engine.ffmpegExecutable else { throw MuxError.message("The bundled FFmpeg is missing. Reinstall Muxie.") }
            helper = ffmpeg
        }
        let mode = job.mode, output = job.output
        // The encoder and quality chosen when the job was queued; the toolbar may have changed since.
        let encoder = job.encoder ?? CompressEncoder.current
        let quality = job.quality ?? CompressQuality()
        let compressTarget = mode == .compress && quality.mode == .targetSize ? quality.targetBytes : nil
        var workingSources = job.sources
        var stagedWMV: [URL] = []
        defer { for url in stagedWMV { WMVImport.remove(url) } }
        let originalWMV = workingSources.compactMap { source -> URL? in
            guard let original = source.originURL, WMVImport.isWMV(original) else { return nil }
            return original
        }
        if !originalWMV.isEmpty {
            let preliminary = ExportPlan(sources: workingSources, tracks: job.tracks)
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
        let plan = ExportPlan(sources: workingSources, tracks: job.tracks)
        // Each export checks the output path and free space itself before writing anything (Engine.checkOutput).
        return try await Task.detached(priority: .userInitiated) {
            let report: @Sendable (JobProgress) -> Void = { update in
                Task { @MainActor in self.updateQueueProgress(jobID: jobID, update: update) }
            }
            switch mode {
            case .compress:
                return try Engine.exportCompressed(plan: plan, output: output, mkvmerge: engine, handbrake: helper, job: running, encoder: encoder, quality: quality, progress: report)
            case .mp4:
                return try Engine.exportMP4(plan: plan, output: output, mkvmerge: engine, ffmpeg: helper, job: running, progress: report)
            case .mux:
                return try Engine.export(plan: plan, output: output, engine: engine, job: running, progress: report)
            }
        }.value
    }
    private func missingQueueSources(job: QueueJob) -> String? {
        let fm = FileManager.default
        for source in job.sources {
            let path = (source.originURL ?? source.url).path
            if !fm.fileExists(atPath: path) { return String(format: "Source file is missing: %@", URL(fileURLWithPath: path).lastPathComponent) }
        }
        return nil
    }
    private func notifyQueueJob(_ job: QueueJob) {
        switch job.state {
        case .done:
            ExportNotifications.notify(title: "Export finished", body: job.output.lastPathComponent, output: job.output)
        case .failed(let text):
            ExportNotifications.notify(title: "Export failed", body: text.components(separatedBy: .newlines).first ?? job.output.lastPathComponent, output: nil)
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
    }
    func cancelQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .running, .paused: queueRunning[id]?.cancel()
        case .queued: queueJobs[index].state = .cancelled
        default: break
        }
        schedulePersistedSave()
    }
    func removeQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .running, .paused: queueRunning[id]?.cancel()
        case .queued, .done, .failed, .cancelled: queueJobs.remove(at: index)
        }
        schedulePersistedSave()
    }
    func clearFinishedQueueJob(_ id: UUID) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        switch queueJobs[index].state {
        case .done, .failed, .cancelled: queueJobs.remove(at: index)
        default: break
        }
        schedulePersistedSave()
    }
    /// At most `limit` jobs for the short list in the window, in queue order: jobs in progress first, then waiting ones,
    /// then the most recently finished, so finished rows never hide a running export.
    static func shortList(_ jobs: [QueueJob], limit: Int = 3) -> [QueueJob] {
        let active = jobs.filter { $0.isRunning || $0.isPaused }
        let waiting = jobs.filter { $0.state == .queued }
        let finished = jobs.filter { !$0.isPending }.reversed()
        let shown = Set((active + waiting + finished).prefix(limit).map(\.id))
        return jobs.filter { shown.contains($0.id) }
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
