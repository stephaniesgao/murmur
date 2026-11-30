import AppKit
import SwiftUI
import MurmurCore
import UniformTypeIdentifiers

struct NotesView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var store: Store
    @ObservedObject private var meetings: MeetingController
    @State private var voiceNotes = false
    @State private var search = ""
    @State private var showsLibrary = false
    @State private var showsAISetup = false
    init(controller: DictationController, store: Store) {
        self.controller = controller; self.store = store
        _meetings = ObservedObject(wrappedValue: controller.meetings)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if !showsLibrary, !voiceNotes, meetings.selected != nil {
                    Button { showsLibrary = true } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("All notes")
                }
                Text(voiceNotes ? "Voice notes" : "Notes").font(.system(size: 15, weight: .semibold))
                Spacer()
                if !showsLibrary, meetings.selected != nil, !voiceNotes {
                    Button {
                        meetings.create(); showsLibrary = false
                    } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.plain).disabled(meetings.busy).accessibilityLabel("New note")
                } else if !voiceNotes {
                    Button("New note") { meetings.create(); showsLibrary = false }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(meetings.busy)
                }
                if showsLibrary || voiceNotes || meetings.selected == nil {
                Menu {
                    Button("All notes") { showsLibrary = true; voiceNotes = false }
                    Button("Voice notes") { voiceNotes = true }
                    Button("Import transcript…", action: importTranscript).disabled(meetings.busy)
                    Divider()
                    Button("AI settings…") { showsAISetup = true }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Notes options")
                }
            }.foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 18)
            if voiceNotes { VoiceNotesView(controller: controller, store: store) }
            else if !showsLibrary, let id = meetings.selectedID, meetings.selected != nil {
                MeetingDetail(meetings: meetings, dictation: controller, id: id, openAISettings: { showsAISetup = true })
            } else { library }
            if !meetings.error.isEmpty {
                HStack(alignment: .top) {
                    Text(meetings.error).font(.system(size: 11)).foregroundStyle(Theme.warm).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { meetings.error = "" }
                }.padding(10).background(Theme.warmSoft)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .sheet(isPresented: $showsAISetup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("AI that stays on this Mac").font(.title2.bold())
                Text("Murmur uses Ollama with a downloaded local model for summaries and questions. Meeting content stays on your Mac. No account or API key is needed.")
                Text("1. Install and open Ollama.\n2. Download a local model such as llama3.2:3b.\n3. Disable cloud features in Ollama, then refresh here.")
                Link("Get Ollama", destination: URL(string: "https://ollama.com/download/mac")!)
                Text(meetings.aiStatus).foregroundStyle(.secondary)
                if !meetings.localModels.isEmpty {
                    Picker("Local model", selection: $meetings.model) { ForEach(meetings.localModels, id: \.self) { Text($0).tag($0) } }
                }
                HStack {
                    Button("Open Ollama") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Ollama.app")) }
                    Button("Refresh") { Task { await meetings.refreshModels() } }
                    Spacer()
                    Button("Done") { showsAISetup = false }
                }
            }.padding(24).frame(width: 440)
            .task { await meetings.refreshModels() }
        }
        .task { await meetings.refreshModels() }
    }
    private func importTranscript() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.plainText]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 5_000_000, let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                meetings.error = "Choose a nonempty UTF-8 transcript smaller than 5 MB."; return
            }
            meetings.create()
            if let id = meetings.selectedID { meetings.edit(id) {
                $0.title = url.deletingPathExtension().lastPathComponent
                $0.segments = [MeetingSegment(start: 0, source: .imported, text: text)]
            } }
        } catch { meetings.error = "Could not import transcript: \(error.localizedDescription)" }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 20) {
            TextField("Search", text: $search).textFieldStyle(.roundedBorder).accessibilityLabel("Search notes")
            if meetings.busy {
                Button("Return to recording") { meetings.selectedID = meetings.activeID; showsLibrary = false }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(meetings.meetings.filter { $0.matches(search) }) { meeting in
                        Button { meetings.selectedID = meeting.id; showsLibrary = false } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(meeting.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
                                    Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if meeting.id == meetings.activeID { Circle().fill(Theme.warm).frame(width: 7, height: 7) }
                                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
                            }.padding(.vertical, 16).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider().opacity(0.5)
                    }
                    if meetings.meetings.filter({ $0.matches(search) }).isEmpty {
                        Text(search.isEmpty ? "A little space for your next conversation." : "No notes found")
                            .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 60)
                    }
                }
            }
        }.padding(.horizontal, 28).padding(.bottom, 20)
    }

}

private struct MeetingDetail: View {
    @ObservedObject var meetings: MeetingController
    @ObservedObject var dictation: DictationController
    let id: UUID
    var openAISettings: () -> Void
    @State private var tab = "Notes"
    @State private var showsChat = false
    @State private var callAudio = true
    @State private var question = ""
    @State private var transcriptQuery = ""
    @State private var confirmsDelete = false
    @State private var confirmsRegenerate = false
    private let tabs = ["Notes", "Summary", "Transcript"]
    private var meeting: Meeting { meetings.meetings.first { $0.id == id } ?? Meeting() }
    private var active: Bool { meetings.activeID == id }
    private func binding(_ key: WritableKeyPath<Meeting, String>) -> Binding<String> {
        Binding(get: { meeting[keyPath: key] }, set: { value in meetings.edit(id) { $0[keyPath: key] = value } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Untitled note", text: binding(\.title))
                        .font(.system(size: 26, weight: .semibold)).textFieldStyle(.plain).accessibilityLabel("Meeting title")
                    Text(meeting.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Menu {
                    Picker("Record audio", selection: $callAudio) {
                        Text("Call + microphone").tag(true)
                        Text("Microphone only").tag(false)
                    }.disabled(active)
                    Button("AI settings…", action: openAISettings)
                    Divider()
                    Button("Copy notes") { copy(meeting.notes) }
                    Button("Copy summary") { copy(meeting.summary) }
                    Button("Copy transcript") { copy(meeting.transcript) }
                    Button("Export Markdown…", action: export)
                    Divider()
                    Button("Delete note", role: .destructive) { confirmsDelete = true }
                        .disabled(active || meetings.aiBusy)
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)).foregroundStyle(.secondary) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Note options")
            }
            HStack(spacing: 22) {
                ForEach(tabs, id: \.self) { item in
                    Button { tab = item } label: {
                        VStack(spacing: 10) {
                            Text(item).font(.system(size: 13, weight: tab == item ? .semibold : .regular))
                                .foregroundStyle(tab == item ? Color.primary : Color.secondary)
                            Rectangle().fill(tab == item ? Color.primary : .clear).frame(height: 2)
                        }.fixedSize(horizontal: true, vertical: false)
                    }.buttonStyle(.plain)
                }
                Spacer()
            }
            Group {
                switch tab {
                case "Notes":
                    TextEditor(text: binding(\.notes)).font(.system(size: 15))
                        .accessibilityLabel("My meeting notes").scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if meeting.notes.isEmpty {
                                Text("Write a few thoughts…").font(.system(size: 15)).foregroundStyle(.tertiary)
                                    .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                case "Transcript": transcript
                default: summary
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                recordingControls
                Spacer()
                Button { showsChat = true } label: { Label("Ask", systemImage: "sparkle") }
                    .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(.secondary)
            }.padding(.top, 6)
        }
        .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 22)
        .foregroundStyle(.primary)
        .id(id)
        .sheet(isPresented: $showsChat) {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("Ask this note").font(.headline); Spacer(); Button("Done") { showsChat = false } }
                chat
            }.padding(24).frame(width: 460, height: 400)
        }
        .alert("Delete this meeting permanently?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) { meetings.delete(id) }; Button("Cancel", role: .cancel) {}
        } message: { Text("The notes, transcript and summary will be removed from this Mac.") }
        .alert("Replace the edited summary?", isPresented: $confirmsRegenerate) {
            Button("Regenerate") { meetings.generate(id) }; Button("Cancel", role: .cancel) {}
        } message: { Text("Your existing summary stays available if generation fails.") }
    }
    @ViewBuilder private var recordingControls: some View {
        if active {
            HStack(spacing: 12) {
                Circle().fill(meetings.state == .recording ? Theme.warm : Color.secondary).frame(width: 6, height: 6)
                Text(meetings.state == .recording ? duration(meetings.elapsed) : meetings.state == .paused ? "Paused" : "Finishing…")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                if meetings.state == .recording {
                    Button("Pause") { Task { await meetings.pause() } }.buttonStyle(.plain).font(.system(size: 12))
                    Button("Stop") { Task { await meetings.stop() } }.buttonStyle(.borderedProminent).controlSize(.small)
                } else if meetings.state == .paused {
                    Button("Resume") { Task { await meetings.resume() } }.buttonStyle(.borderedProminent).controlSize(.small)
                    Button("Finish") { Task { await meetings.stop() } }.buttonStyle(.plain).font(.system(size: 12))
                }
            }
        } else {
            Button { Task { await meetings.start(includeSystem: callAudio) } } label: {
                Label(meeting.segments.isEmpty ? "Start recording" : "Record more", systemImage: "record.circle")
                    .font(.system(size: 13, weight: .medium)).padding(.horizontal, 4).padding(.vertical, 4)
            }.buttonStyle(.borderedProminent).clipShape(Capsule())
                .disabled(meetings.busy || meetings.aiBusy || dictation.busy)
                .help(callAudio ? "Records your microphone and call audio. Let everyone know before recording." : "Records your microphone. Let everyone know before recording.")
        }
    }
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find in transcript", text: $transcriptQuery).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(meeting.segments.sorted { $0.start < $1.start }.filter { transcriptQuery.isEmpty || $0.text.localizedStandardContains(transcriptQuery) }) { segment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(segment.timestamp) · \(segment.source.label)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                            Text(segment.text).font(.system(size: 12)).textSelection(.enabled)
                        }
                    }
                    if meeting.segments.isEmpty { Text(active ? "Listening… Transcript chunks appear as speech is recognized." : "Record a meeting to see its transcript.").foregroundStyle(.secondary).font(.caption) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Template", selection: Binding(get: { meeting.template }, set: { value in meetings.edit(id) { $0.template = value } })) {
                    ForEach(MeetingTemplate.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().disabled(meetings.aiBusy)
                Spacer()
                Button(meeting.summary.isEmpty ? "Generate" : "Regenerate") {
                    if meeting.summary.isEmpty { meetings.generate(id) } else { confirmsRegenerate = true }
                }.disabled(meetings.aiBusy || meetings.busy || meetings.model.isEmpty)
            }
            if meetings.aiBusy { aiProgress }
            if meetings.model.isEmpty { Text("Open Local AI to set up a model for summaries.").font(.caption).foregroundStyle(.secondary) }
            TextEditor(text: binding(\.summary)).scrollContentBackground(.hidden).accessibilityLabel("Meeting summary").disabled(meetings.aiBusy)
            Text("Check important details against the transcript.").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if meeting.messages.isEmpty {
                        Text("Ask about decisions, next steps or something you missed. Answers use this meeting’s transcript and your notes.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(meeting.messages) { message in
                        Text(message.question).font(.system(size: 12, weight: .semibold))
                        Text(message.answer).font(.system(size: 12)).textSelection(.enabled)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if meetings.aiBusy { aiProgress }
            HStack {
                TextField("Ask this meeting…", text: $question).textFieldStyle(.roundedBorder).onSubmit(ask)
                Button("Ask", action: ask).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || meetings.aiBusy || meetings.busy || meetings.model.isEmpty)
            }
            if meetings.model.isEmpty { Text("Open Local AI to set up meeting questions.").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var aiProgress: some View {
        HStack { ProgressView().controlSize(.small); Text("Thinking on this Mac…").font(.caption); Spacer(); Button("Cancel") { meetings.cancelAI() } }
    }
    private func ask() {
        let value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !meetings.aiBusy, !meetings.busy, !meetings.model.isEmpty else { return }
        meetings.generate(id, question: value); question = ""
    }
    private func duration(_ seconds: Double) -> String { String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
    private func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    private func export() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = meeting.title.replacingOccurrences(of: "/", with: "-") + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try meeting.markdown.write(to: url, atomically: true, encoding: .utf8) }
        catch { meetings.error = "Could not export meeting: \(error.localizedDescription)" }
    }
}
