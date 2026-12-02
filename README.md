# Murmur 0.5.0 — local dictation and meeting notes

Native macOS menu-bar dictation using a local Whisper model (via the open-source WhisperKit library) and conservative local text cleanup. No account, API key, paid API or cloud transcription. Version 0.3.0 replaces Apple speech recognition, so Dictation and Siri do not need to be turned on.

<p align="center"><img src="docs/demo.gif" alt="Holding fn in a chat app: Murmur's waveform pill listens, then inserts “Yeah, let's do Wednesday at three.” and sends it" width="800"></p>

▶️ **[Watch the full launch video with sound](https://github.com/stephaniesgao/murmur/raw/main/docs/murmur-launch.mp4)** (42 s)

## Install

1. Quit older Murmur copies from their menu-bar Quit command.
2. Place `Murmur.app` at a stable location, usually Applications, and open it. Opening/reopening the app shows Settings.
3. In Setup, download a speech model (Quick ~150 MB, Balanced ~220 MB, Best ~630 MB). This is the only network use: the model and its tokenizer come from Hugging Face (`argmaxinc/whisperkit-coreml`) and are stored in `~/Library/Application Support/Murmur/Models`. After that Murmur works offline.
4. Enable Microphone, Accessibility and Input Monitoring for this copy of Murmur. If macOS asks to quit and reopen, use Restart Murmur in Setup.
5. Optionally choose a language under Dictation. “Detect automatically” lets Whisper identify the language for each recording.
6. Focus an empty text field in another app, hold Fn, speak, and release.

Requires macOS 13 or later; the included app is for Apple silicon. This is an ad-hoc signed development build, not a notarized release. macOS controls whether it permits you to run local development software. No security protections have been disabled by the build or installer.

## Controls

- Hold Fn / Globe to talk; release to insert. A quick tap is ignored.
- Double-tap Fn for hands-free, or press Space while holding Fn; press Fn again to finish. A third tap within half a second of starting hands-free cancels.
- ⌃⌘V pastes your last dictation again at the current cursor.
- Escape cancels capture or processing.
- Control–Shift–Space is an always-available alternative, configurable under Shortcuts.
- Menu-bar start/stop/cancel and copy-last-result controls are also available.
- Recordings stop on their own after 10 minutes.

Murmur swallows only its own shortcuts (the Space in Fn+Space and ⌃⌘V) so they don't type into your app; every other key passes through untouched.

Fn is monitored as a modifier flag through a passive event tap. Murmur does not swallow system shortcuts. If Globe opens emoji/system dictation, set System Settings → Keyboard → “Press Globe key to” → “Do Nothing”. Some keyboards do not expose this flag; use the alternative. Secure Input, sleep, or lock cancels dictation. Captures stop at 55 seconds.

## Local meeting notetaker

Open **Notes** in the main sidebar. **New note** opens a separate meeting transcriber with the Transcript tab selected. Start recording there; use the note menu for microphone-only conversations. Let participants know before recording. Call mode needs macOS Screen & System Audio Recording permission; headphones prevent the microphone from picking up the call a second time.

- **My notes:** type your own thoughts while listening. Changes save automatically and stay separate from generated text.
- **Transcript:** local Whisper transcribes audio in chunks while the meeting runs. Source labels distinguish **You** from **Call audio**; remote speakers are not individually identified. Timestamps are approximate chunk start times.
- **Pause / Resume / Stop:** pause stops both audio sources. Resuming appends to the same meeting. Closing the window leaves capture running; reopen Notes to stop. Quitting normally waits for transcription to save. A four-hour limit and a two-minute transcription-backlog limit prevent unbounded recording.
- **Summary:** automatically generate a local AI draft when a recording stops, or generate and edit it manually with Meeting, 1:1, Lecture or Interview templates. Regeneration asks before replacing an existing summary and keeps the previous one if generation fails.
- **Ask:** ask questions about a completed meeting. Answers use the transcript and typed notes and request timestamp references. AI output is fallible; check the source.
- Search across meeting titles, notes, summaries and transcripts, import UTF-8 text transcripts, and copy or export Markdown.

### Local AI setup

Install [Ollama](https://ollama.com/download/mac), open it, and download a small local model such as `llama3.2:3b` (about 2 GB). Disable Ollama cloud features (`disable_ollama_cloud: true` in its server configuration), then open **Local AI** in Murmur and click Refresh. Murmur only connects to `127.0.0.1:11434`; it rejects redirects, bypasses proxies and filters cloud model aliases and remote model metadata. There is no cloud API fallback or API key. Long transcripts are processed in chunks; if the combined evidence is too large, generation reports a limit rather than silently discarding text.

Meetings save in `~/Library/Application Support/Murmur/meetings.json`, independently of dictation history. Audio is buffered only for local transcription, with completed transcript chunks saved as they arrive. A crash can lose the current untranscribed chunk; normal Stop and Quit drain queued audio. No screenshots or video are recorded. Permission failure is reported explicitly rather than quietly recording only one side of a call.

The **Voice notes** button keeps the earlier microphone-to-note workflow available. Those notes remain in `notes.json`; this upgrade does not migrate or overwrite them.

### Google Calendar

Choose **Connect Google Calendar** in Notes. Murmur signs in directly through Google's browser OAuth flow and asks only for read-only events and calendar-list scopes. Choose which calendars appear in Upcoming meetings. It refreshes every minute, names a new transcript after the single current/imminent meeting when unambiguous, and shows a small **Start notes** reminder. It does not infer that you joined a call from a calendar entry, and does not begin recording automatically. Start opens the transcriber and records; Join opens a recognized conference link.

Google requires a one-time OAuth registration for this development app:

1. Create or select a dedicated Google Cloud project and enable **Google Calendar API**.
2. In **Google Auth Platform**, configure the app name as Murmur, your support/developer email, and the audience. For a personal testing app, add each Google account under Test users.
3. Create an OAuth client of type **Desktop app**, named **Murmur Desktop**. Download its JSON credentials.
4. In Murmur's Google Calendar settings, expand **Google app setup** and import that JSON. Alternatively enter the public client ID and the client secret locally if Google supplies one. Do not commit credentials or paste secrets into chat.
5. Choose **Sign in with Google** and personally approve Google's consent screen.

Use **Add Google account** to keep personal and work calendars connected together. Calendar choices and Disconnect are separate for each account; upcoming meetings are combined and duplicate invitations appear once.

AppAuth 3.0.0 handles authorization-code flow, PKCE/state validation, the loopback callback and refresh tokens. Credentials and tokens stay in Keychain. Upcoming events are held in memory; a meeting title, occurrence ID and conference link are saved only when linked to a note. Disconnect clears local authorization; revoke access in your Google account to remove the provider grant too. Audio, transcripts, typed notes and summaries are never uploaded to Google Calendar. Google Calendar API access is the only new network use in this feature.

Meeting transcripts have a **Copy transcript** button and selectable text. **Language** defaults to English; choose another language before recording, or choose **Auto · detect once** to keep the first detected language for both microphone and call audio throughout that recording session. Meetings use the same free OpenAI Whisper models locally, with silence filtering enabled.

The meeting workflow was informed by the public [Wispr Notetaker recording documentation](https://docs.wisprflow.ai/articles/9238501024-recording-a-meeting-with-notetaker-beta), [Wispr editor documentation](https://docs.wisprflow.ai/articles/9406970664-meeting-notes-and-the-editor-in-notetaker-beta), and [Granola's meeting-notes guide](https://www.granola.ai/blog/how-to-use-ai-to-take-meeting-notes-a-step-by-step-guide-for-2026). Murmur uses its own interface and a local processing pipeline. Individual remote-speaker identification, automatic detection of call-app activity, cloud sharing, team workspaces and cross-meeting AI chat are not included.

## Recognition and cleanup

Speech recognition is provided by Whisper running on this Mac through WhisperKit (Core ML / Neural Engine). Audio is never uploaded. Whisper adds its own punctuation and capitalization, so Verbatim mode keeps Whisper’s punctuation. Non-speech markers such as [BLANK_AUDIO] are removed.

- **Verbatim:** recognized text is returned unchanged. The recognizer itself may still normalize speech, so this is not a certified verbatim record.
- **Minimal:** trims spacing, adds basic initial capitalization and a final period when appropriate.
- **Balanced:** also removes standalone “um”, “uh” and “erm” and resolves adjacent, finite weekday/month corrections, such as “Tuesday, actually Thursday”. It preserves words like “like” and deliberate repetitions.

There is no AI grammar rewriting, general false-start resolution or Polished mode in this version. Existing Polished settings migrate to Balanced. Complex corrections such as a full change from Python to TypeScript remain intact rather than being guessed. Local cleanup can still make mistakes; review important text.

For a new paragraph, say “insert new paragraph”. The bare phrase “new paragraph” remains literal text. “Insert comma” and “insert question mark” are supported explicit commands. These commands are not applied in Verbatim mode.

Dictionary spellings are passed to Whisper as a prompt, which nudges it toward those spellings without guaranteeing them. Pronunciation notes are kept for reference only. Dictionary entries do not trigger blind text replacement.

Application awareness uses only the bundle identifier locally. In code editors it avoids changing initial case or adding a final period. It does not read browser tabs, document text, screenshots, selected text or window titles. Browser tabs use general formatting. There is no sophisticated email/message restructuring.

## Smart formatting, styles and snippets

All local, rule-based, and skipped in Verbatim cleanup:

- **Spoken punctuation:** “comma”, “period”/“full stop”, “question mark”, “exclamation point”, “colon”, “semicolon”, “em dash”, “new line”, “new paragraph”. After “a/the/this…” the words stay words (“a period of time”).
- **Lists:** “groceries one, milk. two, eggs.” becomes a numbered list. Markers must be followed by punctuation, so ordinary numbers in prose are left alone.
- **Backtrack:** “scratch that” / “never mind” drop the fragment before them; “at 2 actually 3”, “Friday, I mean Saturday” keep only the correction. “I actually enjoyed it” is untouched.
- **Press enter:** ending with “press enter” or “hit return” inserts the text, then presses Return.
- **Styles:** Formal, Casual (no trailing period) or Very casual (also lowercase sentence starts) for personal messages, work messages, email and everything else, detected from the app's bundle identifier. Browsers, AI chat apps and code editors get no style.
- **Snippets:** saying only a cue inserts its saved text exactly; a cue inside a sentence is swapped for its text.
- **Mute audio while dictating** (off by default) mutes the output device while recording and restores it afterwards.
- **Usage:** word count, words per minute and time saved (vs. typing at 40 wpm) appear in Settings. Only counts are stored, never text.

Not included, because they need a cloud language model: AI rewriting (“Command Mode”) and clarity edits.

## Insertion safety

Murmur captures the initial application's PID, focused Accessibility element and cursor range. Before insertion it requires the same app, field and cursor. It refuses password fields and nonempty selections, never replaces an entire field value, and never reactivates another app to paste into it.

Direct insertion uses the selected-text Accessibility attribute at a zero-length selection. An ambiguous failed write is not automatically retried. Optional clipboard fallback snapshots all pasteboard representations, sends one Command–V, waits 800 ms, and restores the clipboard only if no other app changed it. Paste dispatch cannot guarantee that every target consumed the content. Unsupported fields or changed focus leave the result available for manual copy instead.

## Privacy

This build contains no OpenAI API client or API-key access. It makes no transcription or cleanup network requests. For dictation, network access is limited to the one-time speech model download from Hugging Face (started by you in Setup) and checking GitHub Releases for new app versions (which can be disabled in Setup → Updates).

Audio is captured only after explicit activation and permission checks and processed in memory. Meeting summaries and questions send text only to the local Ollama service; no meeting text is sent to a cloud API. The last text result stays in memory for recovery until a new session, cancellation or quit.

History is off by default. When enabled, successfully submitted text is saved in `~/Library/Application Support/Murmur/history.json`, with user-only permissions and a 200-entry cap. Retention is pruned while the app runs (on launch, when adding entries and while Settings is open), not by a background deletion service. Disable history or Delete all local history to remove it immediately. Settings and dictionary remain local in the same Application Support folder. Any API key previously saved by 0.1.x is not read, used, or deleted by this version; you can remove the `com.steph.murmur`/`openai` entry in Keychain Access if you created one.

## Build and checks

```sh
./scripts/build-app.sh release
./scripts/test.sh
```

Swift 5.9+ and Command Line Tools are sufficient; the first build fetches the WhisperKit package (pinned to 1.1.1) from GitHub. Open Package.swift in Xcode if desired.

The build stages a fresh signed bundle and swaps whole directories, avoiding in-place modification of running executables. `MURMUR_SIGN_IDENTITY` can supply a Developer ID for external distribution; notarization/stapling requires your own Apple credentials. A local build is not production qualification.

A noninteractive diagnostic is available:

```sh
./build/Murmur.app/Contents/MacOS/Murmur --check-speech-support
```

It reports whether the selected Whisper model is downloaded, without loading it, recording, or using the network.

The dependency-free checks exercise local cleanup behavior, settings migration, shortcuts, cancellation/session tokens and insertion policies. They do not validate the hardware microphone, actual recognition quality, permission grants, or every application's Accessibility behavior. See VALIDATION.md.

## Architecture

`MurmurCore` contains settings, provider protocols, local cleanup, shortcut/session state machines and insertion policies. `Murmur` contains the Whisper speech model manager, selected-microphone recording, keyboard monitor, target insertion, menu-bar lifecycle, SwiftUI settings and nonactivating waveform overlay. Recognition has cancellation, once-only continuation completion and a 60-second processing timeout. Failed recognition is never replaced by guessed or example text.

Apple references: [on-device support](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition), [requiring local recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition), [speech authorization](https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition).

## License

MIT. See [LICENSE](LICENSE). Murmur uses [WhisperKit](https://github.com/argmaxinc/WhisperKit) (MIT) and OpenAI Whisper models (MIT), downloaded separately at first run.

The full synthetic notetaker check runs through the meeting queue, both input-source paths, pause/stop, disk reload, local summaries and questions in a temporary archive. It does not open capture devices or change saved notes:

```sh
.build/release/Murmur --check-notetaker /absolute/path/to/16khz-mono-signed16le.pcm
```

This validates the processing pipeline; microphone and ScreenCaptureKit capture still require a live device/call test.
