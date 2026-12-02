import AppKit
import SwiftUI
import Combine
import MurmurCore
import os

private let launchLog = Logger(subsystem: "com.steph.murmur", category: "launch")

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var controller: DictationController!
    private var store: Store!
    private var updater: UpdateManager!
    private var updateSettingSubscription: AnyCancellable?
    private var meetingStateSubscription: AnyCancellable?
    private var overlay: Overlay!
    private var settingsWindow: NSWindow?
    private var notesWindow: NSWindow?
    private var transcriberWindow: NSWindow?
    private var calendarSubscription: AnyCancellable?
    private var calendarPrompt: NSPanel?
    private var shownMeetingPrompts = Set<String>()
    private static let reopenNotification = Notification.Name("com.steph.murmur.showSettings")
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "com.steph.murmur").first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            launchLog.notice("Another copy is already running; asking it to show Settings")
            // This copy was opened by the user, so it holds focus. Hand that focus to the
            // running copy before asking it to show Settings; otherwise macOS refuses its
            // activation and the window opens behind the user's current app.
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: existing) }
            DistributedNotificationCenter.default().postNotificationName(Self.reopenNotification, object: nil, userInfo: nil, deliverImmediately: true)
            existing.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }
        // Menu-bar apps are usually inactive, and AppKit suspends distributed notifications
        // for inactive apps, so this observer must ask for immediate delivery.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(handleReopenNotification(_:)), name: Self.reopenNotification, object: nil, suspensionBehavior: .deliverImmediately)
        store = Store(); let models = SpeechModelManager(); controller = DictationController(store: store, models: models); models.prepare(); overlay = Overlay(controller: controller)
        controller.meetings.openTranscriber = { [weak self] id in self?.showTranscriber(id) }
        updater = UpdateManager()
        updater.setAutoCheck(store.settings.autoCheckUpdates)
        updateSettingSubscription = store.$settings.map(\.autoCheckUpdates).removeDuplicates().sink { [weak self] enabled in
            self?.updater.setAutoCheck(enabled)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Murmur dictation")
        statusItem.button?.toolTip = "Murmur · voice dictation"
        let menu = NSMenu(); let item = NSMenuItem()
        let menuHost = NSHostingView(rootView: MenuView(
            controller: controller, store: store, updater: updater, meetings: controller.meetings,
            openSettings: { [weak self] in menu.cancelTracking(); self?.showSettings() },
            openNotes: { [weak self] in menu.cancelTracking(); self?.showNotes() },
            closeMenu: { menu.cancelTracking() }
        ))
        menuHost.frame = NSRect(x: 0, y: 0, width: 310, height: 470)
        item.view = menuHost; menu.addItem(item); statusItem.menu = menu
        updater.onAvailabilityChange = { [weak self] in
            guard let self else { return }
            let hasUpdate = self.updater.state.availableUpdate != nil
            self.statusItem.button?.toolTip = hasUpdate ? "Murmur · update available" : "Murmur · voice dictation"
            menuHost.frame = NSRect(x: 0, y: 0, width: 310, height: hasUpdate ? 530 : 470)
        }
        controller.onStatusChange = { [weak self] in
            guard let self else { return }; self.overlay.update(phase: self.controller.phase)
            self.statusItem.button?.image = NSImage(systemSymbolName: self.controller.meetings.state == .recording ? "record.circle.fill" : self.controller.phase == .recording ? "mic.fill" : "waveform", accessibilityDescription: "Murmur \(self.controller.phase.rawValue)")
        }
        meetingStateSubscription = controller.meetings.$state.sink { [weak self] state in
            guard let self else { return }
            let recording = state == .recording
            self.statusItem.button?.image = NSImage(systemSymbolName: recording ? "record.circle.fill" : "waveform", accessibilityDescription: recording ? "Murmur meeting recording" : "Murmur")
            self.statusItem.button?.toolTip = recording ? "Murmur · meeting recording" : "Murmur"
        }
        calendarSubscription = controller.meetings.calendar.$events.dropFirst().sink { [weak self] _ in
            // Read after @Published has committed the new event array.
            Task { @MainActor in self?.suggestMeeting() }
        }
        // A deliberate launch must have a visible result, including after setup.
        showSettings()
    }
    @objc private func handleReopenNotification(_ notification: Notification) {
        launchLog.notice("Received request from another copy to show Settings")
        Task { @MainActor in self.showSettings() }
    }
    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 600), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Murmur"; window.isReleasedWhenClosed = false
            // Let the custom sidebar run under a transparent title bar.
            applyMurmurWindowStyle(window)
            // Open on the Space the user is looking at, not the one it was last on, including
            // over a full-screen app; otherwise it stays hidden on the desktop Space.
            window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
            window.contentView = NSHostingView(rootView: SettingsView(controller: controller, store: store, updater: updater, page: SpeechModelManager.isDownloaded(WhisperModelChoice.saved) ? .notes : .setup)); window.center(); settingsWindow = window
        }
        guard let window = settingsWindow else { return }
        present(window)
        launchLog.notice("Showed Settings (app active: \(NSApp.isActive, privacy: .public))")
    }
    private func showNotes() {
        if notesWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 500), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Murmur Notes"
            applyMurmurWindowStyle(window)
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 580, height: 380)
            window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
            window.contentView = NSHostingView(rootView: NotesView(controller: controller, store: store))
            window.center()
            notesWindow = window
        }
        if let window = notesWindow { present(window) }
    }
    private func showTranscriber(_ id: UUID) {
        // A meeting uses the actual app shell, including its sidebar and navigation.
        // Keeping one shared view prevents popup and main-window styling from drifting.
        let window: NSWindow
        if let existing = transcriberWindow { window = existing }
        else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Murmur"; window.isReleasedWhenClosed = false
            applyMurmurWindowStyle(window)
            window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
            window.center(); transcriberWindow = window
        }
        controller.meetings.selectedID = id
        window.contentView = NSHostingView(rootView: SettingsView(controller: controller, store: store,
            updater: updater, page: .notes, opensMeeting: true))
        present(window)
    }
    private func suggestMeeting() {
        guard !controller.meetings.busy, let event = controller.meetings.calendar.suggested else {
            calendarPrompt?.orderOut(nil); return
        }
        guard !shownMeetingPrompts.contains(event.id) else { return }
        shownMeetingPrompts.insert(event.id)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Murmur"; panel.isReleasedWhenClosed = false; panel.level = .floating
        applyMurmurWindowStyle(panel)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: CalendarMeetingPrompt(event: event, start: { [weak self] in
            self?.calendarPrompt?.orderOut(nil)
            self?.controller.meetings.newTranscriber(event: event, startRecording: true)
        }, dismiss: { [weak self] in self?.calendarPrompt?.orderOut(nil) }))
        if let frame = NSScreen.main?.visibleFrame { panel.setFrameOrigin(NSPoint(x: frame.maxX - 380, y: frame.minY + 24)) }
        calendarPrompt?.orderOut(nil); calendarPrompt = panel; panel.orderFrontRegardless()
    }
    /// Keep meeting windows on the same edge-to-edge surface as the main app.
    private func applyMurmurWindowStyle(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(Theme.background)
    }
    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        // Activation can still be refused for a background menu-bar app; make sure the
        // window is at least in front of other apps' windows so it is never hidden behind them.
        window.orderFrontRegardless()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launchLog.notice("Reopened from Finder or Dock")
        showSettings()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller?.meetings.busy == true else { return .terminateNow }
        Task { @MainActor in
            await controller.meetings.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { controller?.cancel(); controller?.keyboard.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct MurmurMain {
    @MainActor static func main() {
        if let index = CommandLine.arguments.firstIndex(of: "--check-notetaker"), CommandLine.arguments.count > index + 1 {
            let path = CommandLine.arguments[index + 1]
            Task { @MainActor in
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-check-" + UUID().uuidString)
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    guard !data.isEmpty, data.count % 2 == 0 else { throw DictationError.message("Invalid PCM fixture") }
                    let pcm: [Int16] = data.withUnsafeBytes { bytes in
                        stride(from: 0, to: bytes.count, by: 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)) }
                    }
                    let models = SpeechModelManager(); models.prepare()
                    print("Loading local Whisper for the full notetaker check…")
                    for _ in 0..<2400 {
                        if models.isReady { break }
                        if case .failed(let message) = models.state { throw DictationError.message(message) }
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                    let store = Store(directoryOverride: directory)
                    let dictation = DictationController(store: store, models: models, monitorKeyboard: false)
                    let meetings = MeetingController(dictation: dictation, directoryOverride: directory)
                    print(try await meetings.checkFixtureWorkflow(samples: AudioSampleUtils.pcm16ToFloat(pcm)))
                    print("Notetaker pipeline check passed. No microphone or system capture was opened.")
                    try? FileManager.default.removeItem(at: directory); exit(0)
                } catch {
                    print("Notetaker check failed: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: directory); exit(1)
                }
            }
            RunLoop.main.run(); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--check-meeting-speech"), CommandLine.arguments.count > index + 1 {
            let path = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    // Diagnostic input is raw 16 kHz mono signed 16-bit PCM; no microphone capture.
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    guard !data.isEmpty, data.count % 2 == 0 else { throw DictationError.message("Invalid PCM fixture") }
                    let pcm: [Int16] = data.withUnsafeBytes { bytes in
                        stride(from: 0, to: bytes.count, by: 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)) }
                    }
                    let models = SpeechModelManager(); models.prepare()
                    print("Loading local Whisper for the audio check…")
                    for _ in 0..<2400 {
                        if models.isReady { break }
                        if case .failed(let message) = models.state { throw DictationError.message(message) }
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                    var settings = DictationSettings(); settings.language = ""
                    var session = MeetingLanguageSession(language: "en")
                    for _ in 0..<2 {
                        let result = try await models.transcribe(samples: AudioSampleUtils.pcm16ToFloat(pcm), settings: settings,
                            languageHint: session.languageHint, allowEmpty: true, meetingAudio: true)
                        session.accept(text: result.text, detectedLanguage: result.detectedLanguage)
                        guard result.text.lowercased().contains("friday"), result.text.lowercased().contains("alex"), result.detectedLanguage == "en" else {
                            throw DictationError.message("English fixture was not transcribed correctly: \(result.text)")
                        }
                        print("English chunk passed: \(result.text)")
                    }
                    let silent = try await models.transcribe(samples: [Float](repeating: 0, count: 160_000), settings: settings,
                        languageHint: session.languageHint, allowEmpty: true, meetingAudio: true)
                    guard silent.text.isEmpty else { throw DictationError.message("Silence produced text") }
                    print("Meeting speech check passed: two English chunks and silence, using \(models.choice.rawValue)"); exit(0)
                } catch { print("Meeting speech check failed: \(error.localizedDescription)"); exit(1) }
            }
            RunLoop.main.run(); return
        }
        if CommandLine.arguments.contains("--check-meeting-ai") {
            Task { @MainActor in
                do {
                    let ai = MeetingAI(); let models = try await ai.models()
                    guard let model = models.first else { print("No local AI model installed"); exit(1) }
                    var sample = Meeting()
                    sample.segments = [MeetingSegment(start: 0, source: .microphone, text: "We decided to launch on Friday. Alex will send the checklist tomorrow. The budget is still undecided.")]
                    let summary = try await ai.generate(meeting: sample, model: model)
                    let answer = try await ai.generate(meeting: sample, model: model, question: "Who sends the checklist?")
                    guard summary.lowercased().contains("friday"), answer.lowercased().contains("alex") else { print("Local AI check failed"); exit(1) }
                    print("Local summary and question checks passed using \(model)"); exit(0)
                } catch { print("Local AI check failed: \(error.localizedDescription)"); exit(1) }
            }
            CFRunLoopRun(); return
        }
        if CommandLine.arguments.contains("--check-speech-support") {
            let choice = WhisperModelChoice.saved; print("Whisper model \(choice.rawValue): \(SpeechModelManager.isDownloaded(choice) ? "downloaded" : "not downloaded") at \(SpeechModelManager.modelFolder(for: choice).path)"); print("Automatic microphone: \(AudioRecorder.automaticDescription)")
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
