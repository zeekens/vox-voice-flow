# Vox

Omarchy voice dictation app and headless hotkey CLI powered by **Antigravity CLI (`agy`)** and **Codex CLI (`codex`)**, with built-in support for English and Swedish.

## Features

- **Zero local models required**: uses `agy` directly for audio transcription and formatting (or pairs `superwhisper` / a custom STT command with `agy` or `codex` for Stage 2 cleanup).
- **English & Swedish**: supports `Auto (EN / SV)` (including Swenglish), `English`, and `Swedish` with accurate `å`/`ä`/`ö` orthography.
- **Custom prompt modes**: Clean Dictation, Code Prompt, Casual Message, Formal Email, Translate to English, Translate to Swedish, Raw Verbatim, plus custom user modes.
- **Vocabulary & replacements**: passes recognized terms as prompt hints and applies deterministic word replacements.
- **History & re-run**: browse past dictations, inspect raw vs. processed text, copy, or re-run with another mode or backend (`agy` / `codex`).
- **Headless global hotkey**: `vox toggle` records via PipeWire (`pw-record`), copies to the Wayland clipboard (`wl-copy`), and auto-pastes into the focused window (`hyprctl dispatch o.universal_paste`).

## CLI Usage

```bash
vox                     # Open the desktop window
vox toggle              # Start/stop dictation (headless or via open window)
vox status --json       # Show current recording state and backend config
vox transcribe clip.wav --mode clean --language sv
vox process "hej pa dig" --mode clean --backend agy --language sv
vox modes               # List configured prompt modes
vox history --limit 10  # Print recent history entries
```

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Right Option` (hold) | Global push-to-talk dictation (via Omarchy dictation) |
| `Alt+Space` / `Ctrl+Alt+Space` | Global Hyprland dictation toggle |
| `Super+Alt+V` | Open or focus Vox window |
| `Space` / `Ctrl+R` | Start or stop dictation in window |
| `Escape` | Cancel active recording or job |
| `1` - `4` | Switch between History, Modes, Vocabulary, Settings |
| `Up` / `Down` | Select history entry |
| `C` | Copy selected history entry |
| `?` / `F1` | Show or hide keyboard shortcuts |
| `Q` / `Ctrl+Q` | Quit |

## Build & Test

```bash
./bin/build
./bin/test -V
cmake --install build --prefix ~/.local
```
