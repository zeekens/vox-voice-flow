# ![Vox](docs/images/vox.png)

**Dictate in English or Swedish, right where you type.** Focus a text field, press your shortcut and speak. Press it again to finish. Vox can paste the result into the active app.

| Platform | Get Vox | Toggle dictation |
| --- | --- | --- |
| **macOS 26+** · Apple silicon | [Mac release](https://github.com/zeekens/vox-voice-clean/releases/tag/mac-v1.1.1) · [Mac guide](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md) | `Control+Option+Space` |
| **Windows 10/11** · x64 | [Portable ZIP via Actions](https://github.com/zeekens/vox-voice-clean/actions/workflows/ci.yml?query=branch%3Amaster+event%3Apush+is%3Asuccess) · [Setup](docs/desktop.md#windows) | `Ctrl+Alt+Space` |
| **Linux** · Wayland / Omarchy | [Build from source](docs/desktop.md#linux) | Bind `vox toggle` |

| macOS · On-device dictation | Windows & Linux · Transcript history |
| :---: | :---: |
| [![Vox on Mac, ready to dictate with Apple speech and automatic English or Swedish detection](docs/images/mac-dictation.png)](docs/images/mac-dictation.png) | [![Vox showing a sample ferry trip message with options to copy it, view the raw text or run it again](docs/images/desktop-history.png)](docs/images/desktop-history.png) |

<sub>Previews use sample data. Select an image to enlarge it.</sub>

## Get started

- **Mac** uses Apple’s on-device speech by default. Extract `Vox-arm64.zip`, move Vox to Applications and allow microphone access and [auto-paste](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md#auto-paste-and-macos-permissions).
- **Windows and Linux** use Antigravity CLI by default. Install and sign in to `agy`, or choose [another speech provider](docs/desktop.md#speech-and-formatting) in Settings. Online providers receive the audio or text they process.

Prefer push-to-talk? Hold **Right Command** on Mac or **Right Win** on Windows and release when you’re done.

Keep the original wording with **Raw Verbatim**, or use a formatting provider to turn a voice note into an email, code prompt or translation. Save names in **Vocabulary** and revisit transcripts in **History**.

[Shortcuts](docs/desktop.md#shortcuts) · [Command line](docs/desktop.md#command-line) · [Mac source](https://github.com/zeekens/vox-voice-clean/tree/macos) · [MIT license](LICENSE)
