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
    @State private var showsLibrary = true
    @State private var showsAISetup = false
    @State private var showsCalendarSetup = false
    @ObservedObject private var calendar: MeetingCalendar
    init(controller: DictationController, store: Store) {
        self.controller = controller; self.store = store
        _meetings = ObservedObject(wrappedValue: controller.meetings)
        _calendar = ObservedObject(wrappedValue: controller.meetings.calendar)
    }
    var body: some View {
        VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                if !showsLibrary, !voiceNotes, meetings.selected != nil {
                    Button { showsLibrary = true } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain).accessibilityLabel("All notes")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(voiceNotes ? "Voice notes" : "Notes").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(voiceNotes ? "Quick thoughts, saved on this Mac." : "A little space for every conversation.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if !showsLibrary, meetings.selected != nil, !voiceNotes {
                    Button {
                        meetings.newTranscriber(); showsLibrary = true
                    } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.plain).disabled(meetings.busy).accessibilityLabel("New note")
                } else if !voiceNotes {
                    Button("New note") { meetings.newTranscriber(); showsLibrary = true }
                        .buttonStyle(PillButtonStyle()).disabled(meetings.busy)
                }
                if showsLibrary || voiceNotes || meetings.selected == nil {
                Menu {
                    Button("All notes") { showsLibrary = true; voiceNotes = false }
                    Button("Voice notes") { voiceNotes = true }
                    Button("Import transcript…", action: importTranscript).disabled(meetings.busy)
                    Divider()
                    Button("Google Calendar…") { showsCalendarSetup = true }
                    Button("AI settings…") { showsAISetup = true }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Notes options")
                }
            }.foregroundStyle(Theme.muted).padding(.horizontal, 30).padding(.top, 40)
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
        .background(Theme.background).foregroundStyle(Theme.ink).tint(Theme.accent)
        .sheet(isPresented: $showsCalendarSetup) { GoogleCalendarSettings(calendar: calendar) }
        .sheet(isPresented: $showsAISetup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("AI that stays on this Mac").font(.title2.bold())
                Text("Murmur uses Ollama with a downloaded local model for summaries and questions. Meeting content stays on your Mac. No account or API key is needed.")
                Text("1. Install and open Ollama.\n2. Download a local model such as llama3.2:3b.\n3. Disable cloud features in Ollama, then refresh here.")
                Link("Get Ollama", destination: URL(string: "https://ollama.com/download/mac")!)
                Text(meetings.aiStatus).foregroundStyle(Theme.muted)
                if !meetings.localModels.isEmpty {
                    Picker("Local model", selection: $meetings.model) { ForEach(meetings.localModels, id: \.self) { Text($0).tag($0) } }
                }
                HStack {
                    Button("Open Ollama") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Ollama.app")) }
                    Button("Refresh") { Task { await meetings.refreshModels() } }
                    Spacer()
                    Button("Done") { showsAISetup = false }
                }
            }.padding(24).frame(width: 440).foregroundStyle(Theme.ink).background(Theme.background).buttonStyle(PillButtonStyle(prominent: false, compact: true))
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
    private var calendarSection: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "calendar").foregroundStyle(Theme.accent)
                Text("Upcoming meetings").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { showsCalendarSetup = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Google Calendar settings")
            }.padding(.vertical, 10)
            CardDivider()
            if !calendar.connected {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Connect your calendar to find your next conversation.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Button("Connect Google Calendar") { showsCalendarSetup = true }.buttonStyle(PillButtonStyle(prominent: false, compact: true))
                }.padding(.vertical, 12)
            } else {
                if calendar.refreshing {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Updating meetings…").font(.system(size: 11)).foregroundStyle(Theme.muted) }.padding(.vertical, 8)
                }
                if !calendar.message.isEmpty { Text(calendar.message).font(.system(size: 11)).foregroundStyle(Theme.warm).padding(.vertical, 8) }
                if calendar.events.isEmpty && !calendar.refreshing && calendar.message.isEmpty {
                    Text("No meetings in the next 24 hours.").font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.vertical, 12)
                }
                if !calendar.events.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(calendar.events) { event in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(event.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                        Text(event.isCurrent(at: Date()) ? "Happening now" : event.start.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                                    }
                                    Spacer(minLength: 8)
                                    if let url = event.joinURL {
                                        Button("Join") { NSWorkspace.shared.open(url) }.buttonStyle(PillButtonStyle(prominent: false, compact: true))
                                    }
                                    Button("Start") { meetings.newTranscriber(event: event, startRecording: true) }
                                        .buttonStyle(PillButtonStyle(compact: true)).disabled(controller.busy || meetings.busy || meetings.aiBusy)
                                }.padding(.vertical, 10)
                                if event.id != calendar.events.last?.id { CardDivider() }
                            }
                        }
                    }.frame(height: min(CGFloat(calendar.events.count) * 58, 160))
                }
            }
        }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 16) {
            calendarSection
            HStack {
                Text("Your notes").font(.system(size: 13, weight: .semibold))
                Spacer()
                if meetings.busy {
                    Button("Return to recording") { meetings.selectedID = meetings.activeID; showsLibrary = false }
                        .buttonStyle(PillButtonStyle(prominent: false, compact: true))
                }
            }
            NoteSearchField(placeholder: "Search notes", text: $search)
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(meetings.meetings.filter { $0.matches(search) }) { meeting in
                        Button { meetings.selectedID = meeting.id; showsLibrary = false } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "note.text").font(.system(size: 15)).foregroundStyle(Theme.accent)
                                    .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 8).fill(Theme.chip))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(meeting.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                                    Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                if meeting.id == meetings.activeID { Circle().fill(Theme.warm).frame(width: 7, height: 7) }
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.muted)
                            }.padding(14).contentShape(RoundedRectangle(cornerRadius: 10))
                                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                    if meetings.meetings.filter({ $0.matches(search) }).isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "note.text").font(.system(size: 24)).foregroundStyle(Theme.accent)
                            Text(search.isEmpty ? "Your next conversation starts here." : "No notes found")
                                .font(.system(size: 13, weight: .medium))
                            if search.isEmpty { Text("Choose New note to open the transcriber.").font(.system(size: 12)).foregroundStyle(Theme.muted) }
                        }.frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                }.padding(1)
            }
        }.padding(.horizontal, 30).padding(.bottom, 30)
    }

}

private struct MeetingDetail: View {
    @ObservedObject var meetings: MeetingController
    @ObservedObject var dictation: DictationController
    let id: UUID
    var openAISettings: () -> Void
    var initialTab = "Notes"
    @State private var tab = "Notes"
    @State private var showsChat = false
    @State private var callAudio = true
    @State private var question = ""
    @State private var transcriptQuery = ""
    @State private var confirmsDelete = false
    @State private var confirmsRegenerate = false
    @State private var copiedTranscript = false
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
                        .font(.system(size: 22, weight: .semibold)).textFieldStyle(.plain).accessibilityLabel("Meeting title")
                    Text(meeting.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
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
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)).foregroundStyle(Theme.muted) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Note options")
            }
            ChipPicker(options: tabs.map { (value: $0, label: $0) }, selection: $tab)
            Group {
                switch tab {
                case "Notes":
                    TextEditor(text: binding(\.notes)).font(.system(size: 14)).foregroundStyle(Theme.ink)
                        .accessibilityLabel("My meeting notes").scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if meeting.notes.isEmpty {
                                Text("Write a few thoughts…").font(.system(size: 15)).foregroundStyle(Theme.muted.opacity(0.7))
                                    .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                case "Transcript": transcript
                default: summary
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
            if !meetings.error.isEmpty {
                Text(meetings.error).font(.system(size: 11)).foregroundStyle(Theme.warm).textSelection(.enabled)
            }
            HStack {
                recordingControls
                Spacer()
                Button { showsChat = true } label: { Label("Ask", systemImage: "sparkle") }
                    .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }.padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
        }
        .padding(.horizontal, 30).padding(.bottom, 30)
        .foregroundStyle(Theme.ink)
        .id(id)
        .onAppear { tab = initialTab }
        .sheet(isPresented: $showsChat) {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Text("Ask this note").font(.headline); Spacer(); Button("Done") { showsChat = false } }
                chat
            }.padding(24).frame(width: 460, height: 400).foregroundStyle(Theme.ink).background(Theme.background).buttonStyle(PillButtonStyle(prominent: false, compact: true))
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
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                if meetings.state == .recording {
                    Button("Pause") { Task { await meetings.pause() } }.buttonStyle(.plain).font(.system(size: 12))
                    Button("Stop") { Task { await meetings.stop() } }.buttonStyle(PillButtonStyle(compact: true))
                } else if meetings.state == .paused {
                    Button("Resume") { Task { await meetings.resume() } }.buttonStyle(PillButtonStyle(compact: true))
                    Button("Finish") { Task { await meetings.stop() } }.buttonStyle(.plain).font(.system(size: 12))
                }
            }
        } else {
            Button { Task { await meetings.start(includeSystem: callAudio) } } label: {
                Label(meeting.segments.isEmpty ? "Start recording" : "Record more", systemImage: "record.circle")
                    .font(.system(size: 13, weight: .medium)).padding(.horizontal, 4).padding(.vertical, 4)
            }.buttonStyle(PillButtonStyle())
                .disabled(meetings.busy || meetings.aiBusy || dictation.busy)
                .help(callAudio ? "Records your microphone and call audio. Let everyone know before recording." : "Records your microphone. Let everyone know before recording.")
        }
    }
    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("Language", selection: Binding(get: { meeting.language ?? "en" }, set: { value in meetings.edit(id) { $0.language = value } })) {
                    Text("English").tag("en")
                    Text("Spanish").tag("es")
                    Text("Chinese").tag("zh")
                    Text("French").tag("fr")
                    Text("German").tag("de")
                    Text("Japanese").tag("ja")
                    Text("Portuguese").tag("pt")
                    Text("Korean").tag("ko")
                    Text("Hindi").tag("hi")
                    Text("Auto · detect once").tag("")
                }.font(.system(size: 12)).frame(maxWidth: 200).disabled(active)
                Spacer(minLength: 4)
                Button {
                    copy(meeting.transcript); copiedTranscript = true
                } label: { Label(copiedTranscript ? "Copied" : "Copy transcript", systemImage: copiedTranscript ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(PillButtonStyle(prominent: false, compact: true)).disabled(meeting.transcript.isEmpty)
                    .onChange(of: meeting.transcript) { _ in copiedTranscript = false }
            }
            Text("OpenAI Whisper · on this Mac").font(.system(size: 10)).foregroundStyle(Theme.muted)
            if !meeting.segments.isEmpty { NoteSearchField(placeholder: "Find in transcript", text: $transcriptQuery) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(meeting.segments.sorted { $0.start < $1.start }.filter { transcriptQuery.isEmpty || $0.text.localizedStandardContains(transcriptQuery) }) { segment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(segment.timestamp) · \(segment.source.label)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                            Text(segment.text).font(.system(size: 14)).textSelection(.enabled)
                        }
                    }
                    if meeting.segments.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "waveform").font(.system(size: 24, weight: .medium)).foregroundStyle(Theme.accent)
                                .frame(width: 54, height: 54).background(RoundedRectangle(cornerRadius: 14).fill(Theme.chip))
                            Text(active ? "Listening to your meeting…" : "Ready when you are").font(.system(size: 17, weight: .semibold))
                            Text(active ? "Your transcript will appear here as people speak." : "Start recording and let Murmur take the notes.")
                                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            Label("Only on this Mac", systemImage: "lock").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, 48)

                    }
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
                }.buttonStyle(PillButtonStyle(compact: true)).disabled(meetings.aiBusy || meetings.busy || meetings.model.isEmpty)
            }
            if meetings.aiBusy { aiProgress }
            if meetings.model.isEmpty { Text("Open Local AI to set up a model for summaries.").font(.caption).foregroundStyle(Theme.muted) }
            TextEditor(text: binding(\.summary)).font(.system(size: 14)).foregroundStyle(Theme.ink).scrollContentBackground(.hidden).accessibilityLabel("Meeting summary").disabled(meetings.aiBusy)
            Text("Check important details against the transcript.").font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
    }
    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if meeting.messages.isEmpty {
                        Text("Ask about decisions, next steps or something you missed. Answers use this meeting’s transcript and your notes.").font(.caption).foregroundStyle(Theme.muted)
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
            if meetings.model.isEmpty { Text("Open Local AI to set up meeting questions.").font(.caption).foregroundStyle(Theme.muted) }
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

struct MeetingTranscriberView: View {
    @ObservedObject var controller: DictationController
    let id: UUID
    @State private var showsAI = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Mascot(size: 30, listening: controller.meetings.activeID == id && controller.meetings.state == .recording)
                Text("murmur").font(Theme.wordmark(17)).foregroundStyle(Theme.ink)
                Text("/ Meeting note").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
                Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Theme.muted).accessibilityLabel("Saved on this Mac")
            }.padding(.horizontal, 30).padding(.top, 40)
            MeetingDetail(meetings: controller.meetings, dictation: controller, id: id, openAISettings: { showsAI = true }, initialTab: "Transcript")
        }.background(Theme.background).foregroundStyle(Theme.ink).tint(Theme.accent)
        .sheet(isPresented: $showsAI) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Local AI").font(.headline)
                Text("Summaries and answers use the downloaded model in Ollama on this Mac.")
                Button("Open Ollama") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Ollama.app")) }
                Button("Refresh models") { Task { await controller.meetings.refreshModels() } }
                Button("Done") { showsAI = false }
            }.padding(24).frame(width: 360).foregroundStyle(Theme.ink).background(Theme.background).buttonStyle(PillButtonStyle(prominent: false, compact: true))
        }
    }
}

struct GoogleCalendarSettings: View {
    @ObservedObject var calendar: MeetingCalendar
    @Environment(\.dismiss) private var dismiss
    @State private var expandedSetup = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Google Calendar").font(.system(size: 20, weight: .semibold)); Spacer(); Button("Done") { dismiss() } }
            Text("Find your meetings, open the call, and give each transcript the right title. Calendar access is read-only; recording and summaries stay on this Mac.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            if calendar.connected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(calendar.connectedAccounts) { account in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(account.label).font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    Button("Disconnect") { calendar.disconnect(account.id) }.font(.system(size: 11))
                                }
                                ForEach(calendar.calendars.filter { $0.accountID == account.id }) { choice in
                                    Toggle(choice.title, isOn: Binding(get: { calendar.selectedCalendarIDs.contains(choice.id) }, set: { calendar.setSelected(choice.id, enabled: $0) })).disabled(calendar.signingIn)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 230)
                Button("Refresh") { Task { await calendar.refresh() } }
            }
            if calendar.signingIn {
                HStack { ProgressView().controlSize(.small); Text("Waiting for Google…"); Spacer(); Button("Cancel") { calendar.cancelSignIn() } }
            } else {
                Button(calendar.connected ? "Add Google account" : "Sign in with Google") { calendar.connect() }.buttonStyle(PillButtonStyle()).disabled(!calendar.configured)
            }
            if !calendar.message.isEmpty { Text(calendar.message).font(.system(size: 12)).foregroundStyle(Theme.warm).textSelection(.enabled) }
            DisclosureGroup("Google app setup", isExpanded: $expandedSetup) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("One-time setup: enable Google Calendar API, create a Desktop OAuth client, and add your Google account as a test user if the app is in testing.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    TextField("Desktop OAuth client ID", text: $calendar.clientID).textFieldStyle(.roundedBorder)
                    SecureField("Client secret, if supplied by Google", text: $calendar.clientSecret).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Import Google credentials…", action: importCredentials)
                        Link("Google Cloud setup", destination: URL(string: "https://console.cloud.google.com/auth/clients")!)
                    }.font(.system(size: 12))
                    Text("Credentials stay on this Mac. Sign-in tokens are stored in Keychain.").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }.padding(.top, 10)
            }
        }.padding(24).frame(width: 480).foregroundStyle(Theme.ink).background(Theme.background).tint(Theme.accent).buttonStyle(PillButtonStyle(prominent: false, compact: true))
        .onAppear { expandedSetup = !calendar.configured }
    }
    private func importCredentials() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            guard let installed = root?["installed"] as? [String: Any], let clientID = installed["client_id"] as? String else {
                calendar.message = "Choose the credentials JSON for a Desktop app, not a Web app."; return
            }
            calendar.clientID = clientID; calendar.clientSecret = installed["client_secret"] as? String ?? ""
            calendar.message = "Google app configured. Choose Sign in with Google to connect your account."
        } catch { calendar.message = "Could not read Google credentials. Choose the downloaded client JSON file." }
    }
}

struct CalendarMeetingPrompt: View {
    let event: ScheduledMeeting
    var start: () -> Void
    var dismiss: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(event.isCurrent(at: Date()) ? "Meeting happening now" : "Meeting starting soon").font(.system(size: 11)).foregroundStyle(Theme.muted)
            Text(event.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
            HStack {
                Button("Not now", action: dismiss).buttonStyle(.plain).foregroundStyle(Theme.muted)
                Spacer()
                Button("Start notes", action: start).buttonStyle(PillButtonStyle())
            }.font(.system(size: 12))
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).background(Theme.background).tint(Theme.accent)
    }
}

private struct NoteSearchField: View {
    let placeholder: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.muted)
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.ink).accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.chip))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
    }
}
