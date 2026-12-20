# Glass Notes

Minimal native macOS Liquid Glass floating scratchpad. One continuous markdown note with persistent `Cmd+Z` / `Cmd+Shift+Z` undo/redo and 7-day history.

## Features

- **Single continuous note** stored as plain UTF-8 Markdown (`~/Library/Application Support/GlassNotes/note.md`)
- **Persistent undo/redo** (`Cmd+Z` / `Cmd+Shift+Z`) backed by an append-only 7-day diff log (`history.jsonl`) that survives app restarts
- **Liquid Glass panel** (`NSGlassEffectView` on macOS 26+) with dark-at-top smoke gradient, smooth blur, continuous `18pt` corners, and active non-subdued appearance
- **Minimal hover-only top bar** with todo, bullet, and bold controls that fade in on hover
- **Fast inline Markdown styling** that restyles only the edited paragraph(s) during typing
- **Global toggle hotkey** (`ç`) and menu bar icon; `Cmd+W` hides the note

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `ç` | Show / hide note (global) |
| `Cmd+W` | Hide note |
| `Cmd+Z` / `Cmd+Shift+Z` | Persistent undo / redo (7-day history) |
| `Cmd+L` | Toggle todo (`- [ ]` / `- [x]`) |
| `Cmd+Shift+8` | Toggle bullet (`- `) |
| `Cmd+Shift+H` | Cycle heading (`#` / `##` / plain) |
| `Cmd+B` | Toggle bold (`**...**`) |

## Build & test

Requires macOS 26+ and Swift 6.

```bash
swift test
./scripts/build-app.sh
```

The built bundle is output to `Glass Notes.app`.

## Data layout

```
~/Library/Application Support/GlassNotes/
  note.md         # Current note content
  state.json      # Visibility, window frame, updated timestamp
  history.jsonl   # Append-only 7-day undo/redo patch log
```

No telemetry, no network calls, no private frameworks linked.

## License

MIT
