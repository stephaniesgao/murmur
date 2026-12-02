import AppKit
import AVFoundation
import Combine
import MurmurCore

@MainActor final class MeetingController: ObservableObject {
    lazy var calendar = MeetingCalendar()
    var openTranscriber: ((UUID) -> Void)?
    enum State { case idle, preparing, recording, paused, finishing }
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var state: State = .idle
    @Published private(set) var activeID: UUID?
    @Published var selectedID: UUID?
    @Published var error = ""
    @Published var aiStatus = ""
    @Published var localModels: [String] = []
    @Published var model: String = UserDefaults.standard.string(forKey: "meeting.model") ?? "" { didSet { UserDefaults.standard.set(model, forKey: "meeting.model") } }
    @Published private(set) var aiBusy = false
    @Published private(set) var level: Float = 0
    @Published private(set) var elapsed: Double = 0
    private unowned let dictation: DictationController
    private let archive: MeetingArchive
    private let microphone = AudioRecorder()
    private var systemAudio = SystemAudio()
    private let ai = MeetingAI()
    private var includeSystem = false
    private var systemSamples: [Float] = []
    private var systemOffset: Double = 0
    private var microphoneOffset: Double = 0
    private var previousDuration: Double = 0
    private var began: Date?
    private var ending: Task<Void, Never>?
    private var pipeline: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var token = UUID()
    private var queuedSeconds: Double = 0
    private var languageSession = MeetingLanguageSession()
    var busy: Bool { state != .idle }
    var selected: Meeting? { meetings.first { $0.id == selectedID } }
    init(dictation: DictationController, directoryOverride: URL? = nil) {
        self.dictation = dictation
        let directory = directoryOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Murmur")
        archive = MeetingArchive(directory: directory)
        do { meetings = try archive.load() } catch { self.error = "Could not load meetings: \(error.localizedDescription)" }
        selectedID = meetings.first?.id
        microphone.onChunkAvailable = { [weak self] in Task { @MainActor in self?.drainMicrophone() } }
        microphone.onLevel = { [weak self] value in Task { @MainActor in self?.level = value } }

    }
    func create() {
        guard !busy else { selectedID = activeID; return }
        let meeting = Meeting(); save(meeting); selectedID = meeting.id
    }
    func newTranscriber(event: ScheduledMeeting? = nil, startRecording: Bool = false) {
        guard !dictation.busy else { error = "Finish dictation before opening a meeting transcriber."; return }
        if busy, let id = activeID { openTranscriber?(id); return }
        let event = event ?? calendar.suggested
        if let event, let existing = meetings.first(where: { $0.calendarEventID == event.id }) {
            selectedID = existing.id
        } else {
            create()
            if let event, let id = selectedID {
                edit(id) { $0.title = event.title; $0.calendarEventID = event.id; $0.meetingURL = event.joinURL }
            }
        }
        guard let id = selectedID else { return }
        openTranscriber?(id)
        if startRecording { Task { await self.start(includeSystem: true) } }
    }
    func edit(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard var meeting = meetings.first(where: { $0.id == id }) else { return }
        change(&meeting); save(meeting)
    }
    private func save(_ meeting: Meeting) {
        // Keep the in-memory draft even if the disk is unavailable; show a persistent error.
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) { meetings[i] = meeting }
        else { meetings.insert(meeting, at: 0) }
        do { _ = try archive.save(meeting) } catch { self.error = "Meeting could not be saved: \(error.localizedDescription). Keep this window open and copy your notes." }
    }
    func delete(_ id: UUID) {
        guard activeID != id, !aiBusy else { return }
        do { meetings = try archive.delete(id); if selectedID == id { selectedID = meetings.first?.id } }
        catch { self.error = "Could not delete meeting: \(error.localizedDescription)" }
    }
    func start(includeSystem: Bool) async {
        guard !dictation.busy, !aiBusy, state == .idle || state == .paused else { error = "Finish the current recording first."; return }
        guard dictation.models.isReady else { error = "Wait for the speech model to finish loading in Setup."; return }
        if state == .idle {
            if selectedID == nil { create() }
            activeID = selectedID
            previousDuration = selected?.duration ?? 0
            languageSession = MeetingLanguageSession(language: selected?.language ?? "en")
        }
        guard let id = activeID else { return }
        selectedID = id; self.includeSystem = includeSystem
        state = .preparing; error = ""; token = UUID(); let current = token
        let capture = SystemAudio(); systemAudio = capture
        capture.onAvailable = { [weak self, weak capture] in Task { @MainActor in
            guard let self, let capture, self.token == current else { return }
            self.receiveSystem(capture.takeSamples())
        } }
        capture.onFailure = { [weak self] message in Task { @MainActor in
            guard let self, self.token == current, self.state == .recording else { return }
            self.error = message; await self.stop()
        } }
        do {
            var granted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: .audio) }
            guard granted else { throw DictationError.message("Enable Microphone access for Murmur in System Settings.") }
            guard token == current, state == .preparing else { return }
            if includeSystem { try await capture.start() }
            guard token == current, state == .preparing else { await capture.stop(); return }
            systemSamples = []; systemOffset = previousDuration; microphoneOffset = previousDuration
            try microphone.start(device: dictation.store.settings.microphoneID)
            began = Date(); elapsed = previousDuration; state = .recording
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled, let self, self.state == .recording else { return }
                    self.elapsed = self.previousDuration + Date().timeIntervalSince(self.began ?? Date())
                    if self.elapsed >= 4 * 3600 { self.error = "The four-hour recording limit was reached. Start another session to continue."; await self.stop(); return }
                }
            }
        } catch {
            await capture.stop()
            guard token == current else { return }
            microphone.cancel(); state = .idle; activeID = nil
            self.error = includeSystem ? "Could not start meeting capture: \(error.localizedDescription). Allow Murmur in System Settings → Privacy & Security → Screen & System Audio Recording, then restart Murmur. You can also choose In person for microphone-only capture." : error.localizedDescription
        }
    }
    private func drainMicrophone() {
        guard state == .recording || state == .finishing else { return }
        let chunks = microphone.takePendingChunks()
        let duration = Double(chunks.reduce(0) { $0 + $1.count }) / 16000
        microphoneOffset = max(previousDuration, previousDuration + Date().timeIntervalSince(began ?? Date()) - duration)
        for chunk in chunks { enqueue(chunk, source: .microphone, offset: microphoneOffset); microphoneOffset += Double(chunk.count) / 16000 }
    }
    private func receiveSystem(_ samples: [Float]) {
        guard state == .recording || state == .finishing else { return }
        systemSamples.append(contentsOf: samples)
        while systemSamples.count >= 160_000 {
            let chunk = Array(systemSamples.prefix(160_000)); systemSamples.removeFirst(160_000)
            enqueue(chunk, source: .system, offset: systemOffset); systemOffset += 10
        }
    }
    private func enqueue(_ samples: [Float], source: MeetingSource, offset: Double) {
        guard !samples.isEmpty, AudioSampleUtils.peakRMS(samples) > 0.003, let id = activeID else { return }
        let seconds = Double(samples.count) / 16000
        queuedSeconds += seconds
        let previous = pipeline, current = token
        var options = dictation.store.settings
        // Meeting language is independent of the dictation auto-detect preference.
        options.language = ""
        pipeline = Task { [weak self] in
            await previous?.value
            guard let self, self.token == current else { return }
            defer { self.queuedSeconds = max(0, self.queuedSeconds - seconds) }
            do {
                let output = try await self.dictation.models.transcribe(samples: AudioSampleUtils.trimSilence(samples), settings: options, languageHint: self.languageSession.languageHint, allowEmpty: true, meetingAudio: true)
                guard self.token == current, !output.text.isEmpty else { return }
                self.languageSession.accept(text: output.text, detectedLanguage: output.detectedLanguage)
                self.edit(id) { meeting in
                    meeting.segments.append(MeetingSegment(start: offset, source: source, text: output.text))
                    meeting.duration = max(meeting.duration, offset + seconds)
                }
            } catch { self.error = "Part of the transcript could not be recognized: \(error.localizedDescription). Earlier transcript text is saved." }
        }
        if queuedSeconds > 120, state == .recording {
            error = "Transcription is falling behind. Recording has stopped to finish the queued audio; use the Quick speech model for faster processing."
            Task { await self.stop() }
        }
    }
    func resume() async { await start(includeSystem: includeSystem) }
    func pause() async {
        guard ending == nil else { return }
        let task = Task { await self.end(pausing: true) }; ending = task
        await task.value; ending = nil
    }
    func stop() async {
        if let task = ending { await task.value }
        let task = Task { await self.end(pausing: false) }; ending = task
        await task.value; ending = nil
    }
    private func end(pausing: Bool) async {
        if state == .paused {
            if !pausing { state = .idle; activeID = nil }
            return
        }
        guard state == .recording || state == .preparing else { return }
        if state == .preparing { token = UUID(); state = .idle; activeID = nil; microphone.cancel(); await systemAudio.stop(); return }
        state = .finishing; timer?.cancel()
        elapsed = previousDuration + Date().timeIntervalSince(began ?? Date())
        do {
            let audio = try microphone.finish()
            let remainingSeconds = Double(audio.samples.count + audio.undrainedChunks.reduce(0) { $0 + $1.count }) / 16000
            microphoneOffset = max(previousDuration, elapsed - remainingSeconds)
            for chunk in audio.undrainedChunks { enqueue(chunk, source: .microphone, offset: microphoneOffset); microphoneOffset += Double(chunk.count) / 16000 }
            enqueue(audio.samples, source: .microphone, offset: microphoneOffset)
        } catch { /* Silent microphone is valid when only the remote party spoke. */ }
        await systemAudio.stop()
        receiveSystem(systemAudio.takeSamples())
        enqueue(systemSamples, source: .system, offset: systemOffset); systemSamples = []
        await pipeline?.value; pipeline = nil; queuedSeconds = 0
        if let id = activeID { edit(id) { $0.duration = elapsed } }
        previousDuration = elapsed; level = 0
        state = pausing ? .paused : .idle
        if !pausing {
            let completed = activeID; activeID = nil
            if let id = completed, let meeting = meetings.first(where: { $0.id == id }), meeting.summary.isEmpty,
               !meeting.segments.isEmpty, !model.isEmpty { generate(id) }
        }
    }
    /// Offline diagnostic: feed PCM through the real queue and lifecycle, with no devices opened.
    /// The command-line caller supplies an isolated temporary archive.
    func checkFixtureWorkflow(samples: [Float]) async throws -> String {
        guard !samples.isEmpty, dictation.models.isReady else { throw DictationError.message("Whisper fixture/model unavailable") }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw DictationError.message(message) }
        }
        create()
        guard let id = selectedID else { throw DictationError.message("Could not create test note") }
        edit(id) { $0.title = "Synthetic meeting test"; $0.notes = "Ask about the budget."; $0.language = "en" }
        activeID = id; token = UUID(); languageSession = MeetingLanguageSession(language: "en")
        state = .recording; began = Date(); systemSamples = []; systemOffset = 10
        enqueue(samples, source: .microphone, offset: 0)
        receiveSystem(samples)
        enqueue([Float](repeating: 0, count: 160_000), source: .microphone, offset: 30)
        await pause()
        try require(state == .paused && activeID == id, "Pause did not preserve the active note")
        try require(error.isEmpty, error)
        try require(selected?.segments.contains(where: { $0.source == .microphone }) == true, "Microphone fixture missing")
        try require(selected?.segments.contains(where: { $0.source == .system }) == true, "Call-audio fixture missing")
        print("PASS: create, both audio sources, silence rejection, queued drain, pause")
        // Simulate resuming the input stream, without requesting any capture permissions.
        state = .recording; began = Date(); previousDuration = 20
        enqueue(samples, source: .microphone, offset: 20)
        await stop()
        try require(state == .idle && activeID == nil, "Stop did not finish the test note")
        try require(error.isEmpty, error)
        let reloaded = try archive.load().first { $0.id == id }
        try require(reloaded?.notes == "Ask about the budget.", "Typed notes were not preserved")
        try require(reloaded?.segments.count == 3, "Expected three speech chunks and no silent chunk")
        try require(reloaded?.segments.allSatisfy { $0.text.lowercased().contains("friday") && $0.text.lowercased().contains("alex") } == true, "Speech content/language changed between chunks")
        try require(reloaded?.transcript.contains("[00:20]") == true, "Transcript ordering/timestamps missing")
        print("PASS: resumed input, stop, transcript ordering, archive reload, typed notes")
        await refreshModels()
        try require(!model.isEmpty, aiStatus)
        var rejectedEmpty = false
        do { _ = try await ai.generate(meeting: Meeting(), model: model) }
        catch { rejectedEmpty = error.localizedDescription == "Record a transcript or write notes first." }
        try require(rejectedEmpty, "Empty meeting was allowed to generate a summary")
        print("PASS: empty note summary rejected before contacting the model")
        if aiBusy { await aiTask?.value }
        if selected?.summary.isEmpty != false { generate(id); await aiTask?.value }
        try require(error.isEmpty, error)
        try require(selected?.summary.lowercased().contains("friday") == true, "Summary lost the launch date")
        generate(id, question: "Who sends the checklist?"); await aiTask?.value
        try require(error.isEmpty, error)
        try require(selected?.messages.last?.answer.lowercased().contains("alex") == true, "Meeting question missed the owner")
        let saved = try archive.load().first { $0.id == id }
        try require(saved?.summary.isEmpty == false && saved?.messages.count == 1, "Summary/question were not saved")
        return "PASS: local summary, question answer and persisted results using " + model
    }
    func refreshModels() async {
        do {
            localModels = try await ai.models()
            if !localModels.contains(model) { model = localModels.first ?? "" }
            aiStatus = localModels.isEmpty ? "No local model found. Download one in Ollama, then Refresh." : "Local AI ready · no cloud requests"
        } catch { localModels = []; aiStatus = "Open Ollama to enable local summaries and questions, then Refresh." }
    }
    func generate(_ id: UUID, question: String? = nil) {
        guard !aiBusy, !busy, let meeting = meetings.first(where: { $0.id == id }), !model.isEmpty else { return }
        aiBusy = true; error = ""
        let selectedModel = model
        aiTask = Task { [weak self] in
            guard let self else { return }
            defer { self.aiBusy = false }
            do {
                let output = try await self.ai.generate(meeting: meeting, model: selectedModel, question: question)
                try Task.checkCancellation()
                self.edit(id) { record in
                    if let question { record.messages.append(MeetingMessage(question: question, answer: output)) }
                    else { record.summary = output }
                }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
    func cancelAI() { aiTask?.cancel(); aiTask = nil }
}
