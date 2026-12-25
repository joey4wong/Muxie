// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import SwiftUI
import AppKit

@main struct MuxieApp: App {
    @State private var model = AppModel()
    @StateObject private var updater = UpdaterModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @AppStorage(Preferences.appearanceKey) private var appearanceRaw = Preferences.Appearance.dark.rawValue
    private var colorScheme: ColorScheme? {
        switch Preferences.Appearance(rawValue: appearanceRaw) ?? .dark {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
    var body: some Scene {
        Window("Muxie", id: "main") {
            mainWindow
        }
        .defaultSize(width: 760, height: 520)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands { menuCommands }
        Settings {
            SettingsView().preferredColorScheme(colorScheme)
        }
    }
    private var mainWindow: some View {
        @Bindable var model = model
        return ContentView().environment(model)
            .preferredColorScheme(colorScheme)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .containerBackground(.clear, for: .window)
            .frame(minWidth: model.sources.isEmpty && model.queueJobs.isEmpty ? 380 : 560, idealWidth: 760, minHeight: model.minimumContentHeight, idealHeight: 520)
            .onAppear { delegate.bind(model) }
            .onOpenURL { url in Task { await model.importFiles([url]) } }
            .alert("Unable to Complete", isPresented: $model.showError) {
                Button("Copy Details") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.error ?? "", forType: .string) }
                Button("OK", role: .cancel) { }
            } message: { Text(model.error ?? "Unknown error") }
            .sheet(isPresented: $model.showAbout) { AboutView() }
    }
    @CommandsBuilder private var menuCommands: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Muxie") { model.showAbout = true }
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheck || model.busy)
        }
        CommandGroup(replacing: .help) {
            Button("Contact Developer") { NSWorkspace.shared.open(URL(string: "https://github.com/joey4wong/Muxie")!) }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Project") { model.reset() }.keyboardShortcut("n").disabled(model.importing || model.sources.isEmpty)
            Button("Open Video…") { model.openFiles() }.keyboardShortcut("o").disabled(model.importing || !model.sources.isEmpty)
            Button("Add Tracks…") { model.openFiles(additional: true) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model.importing || model.sources.isEmpty)
            Divider()
            Button("Export…") { model.exportPanel() }.keyboardShortcut("e").disabled(!model.canExport)
        }
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    /// Called when the window first appears: the saved queue is restored here, once the model is known.
    @MainActor func bind(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        BluRayISO.recoverStaleMounts()
        model.restorePersistedQueue()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) { TempFileRegistry.cleanupStale() }
        Task { @MainActor in
            // Keep the Help menu (it holds Contact Developer) but drop the system search field AppKit adds to it.
            NSApp.helpMenu = nil
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.exportsActive {
            let alert = NSAlert()
            alert.messageText = "Exports in progress"
            alert.informativeText = "If you quit, the exports stop and the queue is saved. Next time, choose Continue Queue to run them; an export that was running starts again from the beginning."
            alert.addButton(withTitle: "Continue Exports")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        model.onReadyToQuit = { sender.reply(toApplicationShouldTerminate: true) }
        return model.prepareForQuit() ? .terminateLater : .terminateNow
    }
}

/// Muxie > Settings…: naming, automatic subtitle choice and appearance.
struct SettingsView: View {
    @AppStorage(Preferences.releaseGroupKey) private var releaseGroup = Preferences.defaultReleaseGroup
    @AppStorage(Preferences.subtitleLanguagesKey) private var subtitleLanguages = Preferences.defaultSubtitleLanguages
    @AppStorage(Preferences.appearanceKey) private var appearance = Preferences.Appearance.dark.rawValue
    /// The tag as file names will show it (spaces and unsafe characters removed), or a placeholder when it is empty.
    private var exampleTag: String {
        let tag = ReleaseName.clean(releaseGroup.filter { !$0.isWhitespace })
        return tag.isEmpty ? "Tag" : tag
    }
    var body: some View {
        Form {
            Section {
                TextField("Release group tag", text: $releaseGroup, prompt: Text("None"))
                Text("Added to the end of the file name Compress suggests, e.g. Title.2024.1080p.BluRay.x265.10bit.AAC.\(exampleTag).mp4. Leave empty to omit it.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                TextField("Subtitle languages", text: $subtitleLanguages, prompt: Text("en, zh"))
                Text("Subtitles checked automatically when a video is opened, in this order. Leave empty to check none.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                let unrecognized = Preferences.unrecognizedLanguages(subtitleLanguages)
                if !unrecognized.isEmpty {
                    Label("Not recognized, so skipped: \(unrecognized.joined(separator: ", ")). Use language codes such as en, zh or ja.", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Preferences.Appearance.allCases) { option in Text(option.label).tag(option.rawValue) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
