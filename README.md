# Vox for Mac

A native Swift port of [Vox](https://github.com/zeekens/vox-voice-flow) for Apple silicon and macOS 26 or newer. The app uses SwiftUI and AppKit, AVFoundation, Speech, Accelerate, Metal, Core Animation and Keychain. The default dictation path runs locally. No Qt, Python, FFmpeg or additional runtime is needed to run it.

## Getting started

1. Extract `Vox-arm64.zip` and move `Vox.app` to Applications before granting permissions. For a local build, use `dist/Vox.app`. The waveform icon appears in the menu bar by default.
2. Click **Dictate** and allow microphone access, or use **Import audio** to try an existing clip. In **Settings → Speech**, download a missing English or Swedish speech asset if needed.
3. Click in a text box in another app. Press **Control–Option–Space** to start and again to finish. Keep that app focused while Vox transcribes. Use **⌘V** to paste manually if needed.
4. To apply a prompt to local speech, select a **Post-processor** in **Settings → Speech**. With the default *None*, Apple transcribes with punctuation and Vox applies vocabulary replacements. The translation, code, email and custom instructions require a processor or a combined speech provider.

### Keyboard and menu bar

Click the yellow minimize button or press **⌘M** to send Vox to the menu bar. Closing the window also leaves Vox running. Click the waveform and choose **Open Vox** to bring it back, or **Quit Vox** to stop it. In **Settings → Shortcuts & delivery → Menu bar**, choose a custom icon color or **Use system color** to restore automatic contrast. Turn off **Show Vox in the menu bar** to use standard Dock minimization.

| Action | Default shortcut |
| --- | --- |
| Hold to talk | Right Command |
| Toggle from any app | ⌃⌥Space |
| Show Vox | ⌘⌥V |
| Dictate in Vox | Space or ⌃R |
| Cancel in Vox | Escape |
| Switch sections | 1–5 |
| Select and copy a transcript | ↑ / ↓ and C |
| Shortcuts | ? or F1 |

In **Settings → Shortcuts & delivery**, choose **Hold** or **Toggle** separately for two individual keys and one key combination. Hold records until release. Toggle starts and stops on successive presses. Tap a right-side modifier by itself to toggle. Using it in a chord like ⌘V cancels the tap.

Single keys can use right-side modifiers, F13–F20 or mouse buttons 3–5. The dictation combination also accepts mouse buttons 3–5. Keyboard combinations use physical US key positions. Enter a combination like `ctrl+alt+space` or `cmd+shift+d`, then click **Apply shortcuts**. Enter `none` to disable a binding. Changes to **Hold** and **Toggle** take effect immediately.

Use **Test shortcuts** to try each binding in another app for 20 seconds without recording. From the CLI, start the test with `vox test-shortcuts` and check the result with `vox status --json`. Use `vox set` with `ptt-key-mode`, `ptt-key-2-mode` or `toggle-hotkey-mode` and a value of `hold` or `toggle` to change the behavior.

### Auto-paste and macOS permissions

In **Vox → Settings → Shortcuts & delivery**, enable **Auto-paste into the active app**. Choose **Allow auto-paste** if the permission is missing. In **System Settings → Privacy & Security**, the control is called **Device Control and Data Access** on macOS 27 and **Accessibility** on macOS 26. This permission allows Vox to send ⌘V to another app. **Input Monitoring** is separate and lets Vox detect right-side modifier keys in the background.

If the switch is on but Vox still reports missing permission after an update, remove only Vox from the device control list and add `/Applications/Vox.app` again. Reopen Vox if prompted. Run `vox status --json` to check `pasteAllowed` and `lastDelivery` from the running app. A result of `pasteSent` means Vox sent ⌘V. The destination app decides whether its focused control accepts Paste.

### Lightning position

In **Settings → Border glow**, turn on **Preview glow**. Increase **Top margin** to leave the menu bar clear or **Bottom margin** to leave room for the Dock. Both default to zero. **Edge inset** adjusts the border inside that space.

The CLI equivalents are `vox set glow-top-margin 32` and `vox set glow-bottom-margin 80` (0–240 points each).

## Usage estimates

The **Usage** pane estimates metered API spend in USD for each model and for the selected period. Local and subscription/OAuth CLI runs keep their token and request counts. Usage with an unknown billing path, missing rates or insufficient measurement is marked **Unpriced**. A partial total shows the known amount with a **+**. Use `vox usage --period today --json` for the same breakdown from the CLI. `vox usage --reset` clears all usage and keeps history. Filtered resets are rejected.

Vox retains dates for the latest 5,000 calls. If a date filter extends beyond that window, Usage warns that totals may be incomplete and the CLI sets `periodTruncated` to true. All time keeps the older counts and marks usage without billing details as unpriced.

Open **Details** under a model’s estimated USD per active hour to see the raw Probe rate and the calculation basis. Observed rates need at least three eligible calls and one minute of active speech on that path. Until enough usage is recorded, a baseline uses 60 minutes at the catalog’s per-minute rate or the token assumptions shown in Details. The latency badge switches from a short-clip baseline to the median of at least three timed calls. Hourly estimates exclude idle time.

## Providers and privacy

| Choice | Speech | Prompt formatting | Setup |
| --- | --- | --- | --- |
| Apple | On device | On device | Speech assets for recognition. Apple Intelligence must be available for formatting. |
| OpenAI API or compatible server | Yes | Separate stage | Set the key, model and transcription URL. The specified endpoint receives audio and the OpenAI API key. |
| Gemini API | Yes | Combined or separate | Set the Google API key and model. |
| Antigravity | Yes | Combined or separate | Install and sign in to `agy` with permission to read the staged audio. |
| Codex | — | Separate stage | Sign in to `codex`. Vox uses ephemeral read-only execution. |
| Superwhisper | Yes | Separate stage | Requires a compatible `superwhisper transcribe <file>` executable. |
| Custom | Yes | Separate stage | Runs a trusted shell template with `{audio}` or an appended filename. Print text or JSON with a `text` field. |

- **Auto** runs installed English and Swedish dictation models concurrently and selects the higher-confidence transcript per clip. Choose a single language to reduce work. For frequent switching within a sentence, Gemini and Antigravity receive bilingual instructions.
- Apple speech prepares its models while the microphone records 16 kHz mono PCM. A vectorized 100 ms RMS check rejects silent audio before starting transcription. Vox sends WAV clips of 192,000 bytes or less directly. For larger WAV uploads, Core Audio encodes AAC in M4A for OpenAI and FLAC for Gemini, with the original file as fallback.
- With combined Gemini or Antigravity recognition, raw history contains the single model response before vocabulary replacements. A separate second stage preserves the initial transcript for retry if formatting fails. **Re-run** uses stored text. Original recordings are deleted after normal completion or cancellation.
- Online providers and external CLIs can receive speech, transcripts, hints or mode instructions depending on the selected stage. The optional Antigravity streaming worker reuses a session for up to eight turns, restarts when the model changes, and closes after five idle minutes. It respects the CLI's permission checks. Its working directory is private to the user.
- API connections require HTTPS except on loopback. Vox can start a TLS handshake with the selected API hosts while you record. This step sends no audio or API keys. Vox refuses redirects and caps each API response at 10 MiB.
- API keys are stored in macOS Keychain. `OPENAI_API_KEY` and `GEMINI_API_KEY` take priority in processes that inherit them. Use the secure fields for Finder launches. The app looks for command-line tools on PATH and in common Homebrew, per-user and Codex locations.
- Local settings, usage totals and the latest 500 history entries live under `~/Library/Application Support/Vox`. The app uses owner-only JSON files with locks and atomic replacement. History is plain text. Clearing history and resetting usage are independent operations. Temporary workspaces are under `Runtime`. If you override the data directories, use private folders owned by your account with permissions `0700`. An interrupted process can leave files there. There is no automatic import from Linux or Windows.
- When pasting, Vox checks the foreground app and clipboard revision just before sending ⌘V. It leaves the transcript in History if automatic paste cannot proceed. Imported audio and text tests save results without changing the clipboard.
- The UI includes English, Swedish and Danish strings. Technical errors, some system labels, CLI output and the editable default prompts may appear in English. macOS controls the light or dark appearance. The click-through Metal border responds to the existing microphone level while recording. **Settings → Border glow → Preview glow** simulates speech without using the mic. The shader draws only the edges at up to 30 fps. Reduce Motion freezes the animation and systems without Metal use a static Core Animation outline.

### Checking API models

In **Settings → Speech**, choose **OpenAI API** or **Gemini API**, save the key and click **Probe**. Vox reads the endpoint's catalog and excludes Pro models before counting or sending test requests. It picks up to two candidates per model family, giving preference to the current model and stable releases. It shows the maximum request count before testing.

Click **Test models** to send a short synthetic sample to the configured endpoint. These requests may use paid quota. For speech recognition, Vox generates a WAV file of “Blue river seven” locally and checks that the transcript contains exactly those words. It ignores case and punctuation and accepts “7” for “seven”. For post-processing it uses a fixed text prompt. It never uses your microphone, dictation history, vocabulary or custom prompts for these checks. Tests run separately from dictation history and usage totals.

Only models returning the expected words appear in **Models**. Compare estimated USD per active hour and response times in the two shaded columns. Use the arrow keys and Return to choose a model, or press Escape to close the list. When Gemini handles both stages, a model must pass both checks. A timeout or quota limit can hide a compatible model until you retry. You can still type a model ID manually. Testing never changes the saved model. Results last for this session and are cleared if the key, endpoint or required input changes.

The CLI equivalent is `vox probe gemini --json` or `vox probe openai --json` for untested candidates. Add `--verify` to run the API checks.

## Command line

The same executable supplies the app and CLI. Use `dist/vox` in this checkout or `/Applications/Vox.app/Contents/MacOS/vox` after moving the bundle. You can symlink that executable into a directory on PATH.

```sh
dist/vox help
dist/vox status --json
dist/vox set stt apple
dist/vox set language auto
dist/vox start
dist/vox stop --no-paste
dist/vox transcribe clip.wav --language sv --json
printf '%s' 'Hej super whisper' | dist/vox process - --backend none
dist/vox modes
dist/vox history --limit 5
dist/vox usage --json
dist/vox glow --phase listening --timeout 1500
```

Recording commands start the menu bar app when necessary. Stop acknowledges the transition to transcription. Use `status --json` and `history` for the result. File and text commands wait for processing and only request clipboard delivery with `--paste`. As in upstream Vox, `process` defaults to Antigravity when there is no configured processor. Pass `--backend none` for local replacements only.

For a CLI key update, use `vox set openai-key -` or `vox set gemini-key -` with the secret on standard input. Empty input leaves the stored key unchanged. To delete a key, use `vox set openai-key --remove` or `vox set gemini-key --remove`.

The CLI supports `VOX_CONFIG_DIR`, `VOX_DATA_DIR` and `VOX_RUNTIME_DIR` for isolated test sessions. Use the same short, private runtime root for both app and CLI. The runtime socket accepts only same-user peers.

## Building and checking

Use Xcode 26 or newer with Swift 6.2 or newer. Open `Package.swift` in Xcode for development. Run the package script to embed the permissions, localizations and icon.

```sh
swift test
scripts/package.sh
python3 scripts/smoke.py dist/vox --glow
```

The script generates `dist/Vox.app`, `dist/vox` and `dist/Vox-arm64.zip`. The default signature is ad hoc for local use. Rebuilding can require renewed permission grants. Set `VOX_SIGN_IDENTITY` to use an installed signing identity. The script does not notarize the app.

Run `python3 scripts/benchmark.py dist/vox` to measure CLI latency offline. To compare builds, pass two executable paths in baseline-first order. The script alternates builds and reports the median of nine timed runs after warmup. It uses a temporary profile with 500 synthetic transcripts, 5,000 usage events, a local transcription stub and a loopback model catalog. These timings include CLI startup and exclude live provider latency.

The smoke test uses temporary stand-ins for online CLIs and temporary settings. Omit `--glow` to skip the visible border. The optional speech test uses the installed English and Swedish models. Generate its two local fixtures with macOS voices as follows.

```sh
mkdir -p .build/fixtures
say -v Samantha -o .build/fixtures/en.wav --data-format=LEI16@16000 "Please send the meeting notes to my friend tomorrow morning at nine."
say -v Alva -o .build/fixtures/sv.wav --data-format=LEI16@16000 "Hej, jag skulle vilja boka ett möte på torsdag klockan åtta."
VOX_TEST_SPEECH="$PWD/.build/fixtures" swift test
```

For manual device verification, check a short utterance and a long hold in a text editor, cancel an active job, change focus during processing, and test the selected provider with your own account. Microphone hardware, cross-app events and provider access are outside the automated tests.

## Attribution

Based on Vox at commit `482dccc4f126caf230f0c8105016d02ec6932ec5`. This port implements the application in Swift. The original SVG artwork, vocabulary defaults, mode concepts and translated UI strings are adapted under the [MIT license](LICENSE).
