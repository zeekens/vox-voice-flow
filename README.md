# ![Vox](docs/images/vox.png)

**Dictate in English or Swedish, right where you type.** Press your shortcut to start and again to finish. Vox copies the result and can paste it into the active app.

| Platform | Get Vox | Toggle |
| --- | --- | --- |
| **macOS 26+** · Apple silicon | [Mac ZIP](https://github.com/zeekens/vox-voice-clean/releases/download/mac-v1.1.1/Vox-arm64.zip) · [Mac guide](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md) | <kbd>Ctrl</kbd> <kbd>Option</kbd> <kbd>Space</kbd> |
| **Windows 10/11** · x64 | [ZIP via Actions](https://github.com/zeekens/vox-voice-clean/actions/workflows/ci.yml?query=branch%3Amaster+event%3Apush+is%3Asuccess) · [Setup](docs/desktop.md#windows) | <kbd>Ctrl</kbd> <kbd>Alt</kbd> <kbd>Space</kbd> |
| **Linux** · Wayland / Omarchy | [Build from source](docs/desktop.md#linux) | Bind `vox toggle` |

For push-to-talk, hold **Right Command** on Mac or **Right Win** on Windows while you speak.

| macOS · Dictation | Windows & Linux · History |
| :---: | :---: |
| [<img src="docs/images/mac-dictation.png" width="540" alt="Mac dictation with on-device speech and automatic language detection">](docs/images/mac-dictation.png) | [<img src="docs/images/desktop-history.png" width="540" alt="History with a sample ferry trip message and controls to copy it or run it again">](docs/images/desktop-history.png) |

<sub>Sample data only. Click either screenshot to enlarge it.</sub>

## Get started

- **Mac** uses on-device speech by default. Unzip the download, move `Vox.app` to Applications and allow microphone access and [auto-paste](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md#auto-paste-and-macos-permissions).
- **Windows and Linux** use Antigravity CLI by default. Install and sign in to `agy` or choose [another provider](docs/desktop.md#speech-and-formatting) in Settings. Cloud providers receive the audio or text they process.

Keep your wording with **Raw Verbatim**, or use a formatter to turn a voice note into an email, a code prompt or a translation. Add names in **Vocabulary** and find past transcripts in **History**.

[Shortcuts](docs/desktop.md#shortcuts) · [Command line](docs/desktop.md#command-line) · [Mac source](https://github.com/zeekens/vox-voice-clean/tree/macos) · [MIT license](LICENSE)
