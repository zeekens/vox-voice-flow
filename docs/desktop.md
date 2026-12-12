# Vox for Windows and Linux

[Overview](../README.md) · [Windows](#windows) · [Linux](#linux) · [Speech and formatting](#speech-and-formatting) · [Shortcuts](#shortcuts) · [Command line](#command-line) · [Mac guide](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md)

## Windows

Vox runs on Windows 10 and 11 (x64). The portable package includes Qt. It uses Windows audio capture, a Direct3D 11 recording overlay and the system clipboard.

1. Download the [Windows ZIP](https://github.com/zeekens/vox-voice-clean/releases/download/windows-v0.1.0/vox-0.1.0-windows-x64.zip) for Windows 10 or 11 (x64). The [release page](https://github.com/zeekens/vox-voice-clean/releases/tag/windows-v0.1.0) includes a SHA-256 checksum.
2. Extract the entire ZIP and run `vox.exe`. Keep the bundled libraries and folders beside it. This portable build is unsigned.
3. [Choose a speech provider](#speech-and-formatting) and allow microphone access. Focus a text field. Hold **Right Win** while speaking, or press **Ctrl+Alt+Space** once to start and again to finish. **Win+Alt+V** opens Vox.

In **Settings**, choose up to two push-to-talk keys or mouse buttons, change the toggle and open shortcuts, or enable launch at sign-in. If another app owns a shortcut, choose a different one. The tray menu keeps Vox accessible when you close the window.

### Build on Windows

Install Visual Studio 2022 with the C++ desktop tools, CMake, Ninja and Qt 6.8 for MSVC 2022 x64, including Multimedia, Shader Tools and SVG. Run PowerShell from the repository root and adjust the Qt path for your installation.

```powershell
$qt = "C:\Qt\6.8.3\msvc2022_64"
.\bin\build.ps1 -QtRoot $qt
.\bin\test.ps1 -QtRoot $qt
.\bin\package.ps1 -QtRoot $qt -Zip
.\dist\vox\vox.exe
```

The package script writes the portable ZIP to `dist`. For an optional per-user installation with a Start menu shortcut, close Vox and run `.\bin\install.ps1` after packaging.

## Linux

Vox targets Wayland and Omarchy. Install PipeWire’s `pw-record` for recording and `wl-copy` from wl-clipboard for clipboard delivery. Automatic paste uses Hyprland’s `hyprctl dispatch o.universal_paste` on Omarchy. On other Wayland desktops, paste from the clipboard manually.

Build from the repository root with a C++17 compiler, CMake 3.21+ and Qt 6.8 development packages for Core, GUI, OpenGL, Network, QML, Quick, Quick Controls 2 and Test. Qt Widgets enables tray support. Qt SVG and LayerShellQt are optional.

```sh
./bin/test -V
cmake --install build --prefix "$HOME/.local"
"$HOME/.local/bin/vox"
```

`./bin/test` builds Vox before running the tests. Use `./bin/build` for a build alone. Add `~/.local/bin` to your PATH so your desktop can find `vox`.

After [choosing a provider](#speech-and-formatting), bind `vox toggle` in your desktop’s shortcut settings. For push-to-talk, bind `vox start` to key down and `vox stop` to release. These commands also work without the window open. Check existing Omarchy bindings before assigning new ones.

## Lightning position

In Vox 0.2.0 and later, open **Settings → Customize glow** and switch on **Preview glow**. Increase **Bottom margin** to leave the taskbar clear. If the taskbar or desktop panel sits at the top, increase **Top margin** instead. The lightning and status badge stay inside the remaining area.

Both margins default to zero and accept 0–240 logical pixels. **Edge inset** adjusts the border within that area. The CLI equivalents are `vox set glow-top-margin 32` and `vox set glow-bottom-margin 48`.

## Speech and formatting

In **Settings → Backends & Language**, select **Auto (English / Swedish)**, **English** or **Swedish**. Choose a provider under **Transcription (Stage 1)**.

| Speech provider | Setup | Formatting |
| --- | --- | --- |
| Antigravity CLI (default) | Install and sign in to `agy`. | Can apply a mode while transcribing. |
| Gemini API | Enter a Google API key and choose a model. | Can apply a mode while transcribing. |
| OpenAI API | Enter an API key, model and transcription URL. | Choose a separate processor for rewrites. |
| Superwhisper CLI | Install a compatible `superwhisper` executable. | Choose a separate processor for rewrites. |
| Custom command | Use a trusted command with `{audio}` for the file path. | Choose a separate processor for rewrites. |

For a separate formatting pass, choose Gemini API, Antigravity CLI or Codex CLI under **Post-processor (Stage 2)**. Select **None** to skip this pass. Use **Modes** to edit instructions and **Vocabulary** for spelling hints and exact replacements.

**Privacy.** Your speech provider receives audio and your post-processor receives text. Online services may charge for use. A custom OpenAI endpoint receives both your API key and audio. Windows protects saved keys with DPAPI. Linux saves keys in the local configuration file. Keep configuration and transcript history private.

## Shortcuts

These shortcuts work in the Vox window when you’re outside a text field.

| Keys | Action |
| --- | --- |
| Space or Ctrl+R | Start or stop dictation |
| Escape | Cancel the recording or current job |
| 1 through 5 | Open History, Modes, Vocabulary, Settings or Usage |
| ↑ or ↓, then C | Select and copy a history entry |
| ? or F1 | Show keyboard shortcuts |
| Q or Ctrl+Q | Quit |

In **History**, compare the raw transcript with the formatted result or choose **Re-run** to try another mode. **Usage** shows totals by model. In **Settings**, preview the recording border and tune its brightness, inset, corners, thickness, speed and fade.

## Command line

Run `vox` from your PATH. In PowerShell, use `.\vox.exe` from the extracted portable folder. The [Mac CLI](https://github.com/zeekens/vox-voice-clean/blob/macos/README.md#command-line) ships inside the app bundle.

```sh
vox status --json
vox modes
vox transcribe clip.wav --mode clean --language sv
vox process "hej på dig" --mode clean --backend agy --language sv
vox history --limit 10
vox usage
```

| Command | Purpose |
| --- | --- |
| `vox` | Open or focus the app |
| `vox start`, `vox stop`, `vox toggle` | Control recording |
| `vox cancel` | Cancel a recording or job |
| `vox set language auto` | Switch back to automatic language detection |
| `vox set ptt-key mouse4` | Use the back mouse button for push-to-talk on Windows |
| `vox set toggle-hotkey ctrl+alt+space` | Set the Windows toggle shortcut |
| `vox worker` | Start the persistent Antigravity worker |
| `vox glow` | Show the recording overlay |

On Windows, `ptt-key` and `ptt-key-2` accept `rwin`, `apps`, `rctrl`, `ralt`, `capslock`, `mouse3` through `mouse5`, `f13` through `f24` or `none`. Use `open-hotkey` to change the window shortcut.
