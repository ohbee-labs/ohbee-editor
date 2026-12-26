# Ohbee Editor

A local-first text workbench for macOS. Clean, fast, no cloud, no AI writing assistant, no telemetry.

Current release: **1.1.11**

> A text workbench - not a full IDE, not a note-taking app.

## Features

### Editing
- **Multi-tab** — up to 50 tabs open simultaneously, mix scratch notes and file-backed documents
- **Session restore** — scratch notes, dirty file-backed tabs, and large unsaved buffers restore locally. An unreadable session file is quarantined rather than overwritten, and local note text is kept
- **Debounced local persistence** — session state is saved locally without writing on every keystroke, then flushed when the app closes or backgrounds
- **Open With / drag & drop** — open files from Finder, file panels, recent files, or by dropping files onto the editor
- **Smart indentation** — auto-indent respects language context
- **Find & Replace** — regex support, case-sensitive and whole-word toggles, highlighted matches, and visible match navigation. Regex mode refuses nested quantifiers such as `(a+)+` and pattern backreferences, and stops pathological matching on a deadline
- **Large-file guardrails** — avoids expensive full-document highlighting, line-number scans, and search on large inputs
- **Same encoding on save** — UTF-16, UTF-8 with BOM, Shift-JIS, and other encodings are kept; if the text no longer fits, the file is saved as UTF-8 and the app says so
- **Changed on disk** — saving warns first when another app changed the file
- **Read-only files** — non-writable files open safely with a clear read-only label and one-click Save As
- **Unsaved-change warnings** — closing one dirty tab offers Save, Close Without Saving, or Cancel; closing several offers Save All, and a cancelled save aborts the close
- **Reopen Closed File** — reopen up to 10 recently closed file-backed tabs with `⌘⇧T`
- **Save All** — save all dirty file-backed tabs at once with `⌘⌥S`

### Syntax Highlighting
Automatic detection from file extension, with manual override via the Language menu:

Plain Text · Markdown · JSON · YAML · HTML · XML · CSS · JavaScript · Swift · Python · Java · C · C++ · C# · Shell · SQL

Plain Text mode stays visually plain: no automatic URL linkification or browser-opening behavior.

### Text Tools
Common text operations in the **Text Tools** menu, in the status bar, and in the **Command Palette** (`⌘⇧P`, then type, `↑`/`↓`, and `Return`) — no copy-pasting into web tools:

| Operation | Description |
|---|---|
| Trim Whitespace | Strip leading and trailing whitespace from every line |
| Trim Trailing Spaces | Remove trailing spaces only, preserve indentation |
| Remove Empty Lines | Delete all blank lines |
| Remove Duplicate Lines | Keep first occurrence of each line |
| Sort Lines | Alphabetical sort A→Z or Z→A |
| Join Lines | Collapse multi-line text into a single line |
| lowercase / UPPERCASE / Title Case | Case conversions |
| snake_case / kebab-case / camelCase / PascalCase | Identifier case conversions, one identifier per line |
| Clean AI Output | Strip code fences, compact blank lines, trim trailing whitespace |
| Duplicate / Move Line | Duplicate the current line or move it with native undo |

Core line transforms preserve the dominant source line ending (`LF`, `CRLF`, or `CR`) where practical.

### JSON Tools
Format · Minify · Validate — available for JSON and plain-text tabs, including new notes. Only whitespace changes: numbers, key order, and duplicate keys stay as written, and errors give the line and column.

### XML Tools
Format · Minify — available for XML and plain-text tabs, including new notes. Document type and entity declarations are refused, so formatting never reads another file.

### URL Tools
Encode · Decode · Remove common tracking parameters while preserving unknown query parameters. Tracking cleanup also works on URLs embedded inside prose.

### Inspect Tools
- **Document info** — lines, words, characters, language, and file size
- **Word Frequency** — top words in the current text
- **Compare Tabs** — create a local annotated line diff between two open tabs
- **Hash** — SHA-256 and MD5 checksums for selected text or the full document, with a button to copy the result
- **Image Viewer** — inspect local PNG, JPG, WEBP, BMP, and SVG files with zoom and metadata

### Safe Share
Before pasting content somewhere else, run a scan:

- **Review Safe Share** — shows a local review sheet with categorized findings and a masked preview
- **Selective masking** — choose individual findings to include or exclude from the masked output, reveal one value on screen, or jump to it in the text
- **Copy Masked** — copies the redacted preview without changing the document
- **Apply Mask** — replaces sensitive values with a fixed `***REDACTED***` placeholder in-place and remains undoable; no prefix, suffix, or length of the original value is kept
- **Detect Sensitive Text** — quick status-only scan for likely bearer tokens, JWTs, emails, phone numbers, `.env` secrets, short passwords such as `password: hunter2`, passwords in URLs, private keys, and API keys including AWS, Google, and Slack
- **Copy Findings Summary** — copy category counts without copying the sensitive values themselves

Safe Share is conservative and best-effort. It helps notice likely sensitive text; it does not guarantee complete secret detection.

## Requirements

- macOS 13 Ventura or later
- Full Xcode toolchain selected with `xcode-select` (the standalone Command Line Tools may not
  include the SwiftUI macro plugins required by the app target)
- No external dependencies — built entirely with Swift Package Manager

## Build & Install

```bash
# Clone
git clone git@github.com:ohbee-labs/ohbee-editor.git
cd ohbee-editor

# Install the signed, sandboxed app (recommended)
make install DEVELOPER_ID="Developer ID Application: You (TEAMID)"

# Or just build the bundle without installing
make bundle
```

HTTPS clone URL: `https://github.com/ohbee-labs/ohbee-editor.git`

### Makefile targets

| Command | Description |
|---|---|
| `make check-toolchain` | Verify full Xcode is selected before compiling the SwiftUI app target |
| `make dev` | Run via `swift run` for development — no file type registration |
| `make bundle` | Build release `.app` bundle in the project directory |
| `make run` | Build release bundle and open it |
| `make install` | Sign with App Sandbox entitlements, deploy to `/Applications`, and register file types |
| `make install-dev` | Install an explicitly unsigned/unsandboxed local development bundle |
| `make check-version` | Verify `Makefile`, `Support/Info.plist`, and `README.md` agree on the version |
| `make clean` | Remove build artifacts and unregister the local bundle |

## File Type Support

After installing, Ohbee Editor appears as an option in **Get Info → Open With** for:

`.txt` `.text` `.md` `.markdown` `.log` `.conf` `.cfg` `.ini` `.env` `.csv` `.tsv`
`.json` `.yaml` `.yml` `.html` `.htm` `.xml` `.css` `.js` `.ts` `.swift` `.py`
`.sh` `.bash` `.zsh` `.sql` `.java` `.cs` `.cpp` `.c` `.h` `.hpp`

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘N` | New scratch note |
| `⌘O` | Open file(s) |
| `⌘S` | Save |
| `⌘⇧S` | Save As |
| `⌘⌥S` | Save All file-backed tabs |
| `⌘W` | Close tab |
| `⌃⇥` / `⌃⇧⇥` | Next / previous tab |
| `⌘1`–`⌘8`, `⌘9` | Go to that tab, go to the last tab |
| `⌘⇧T` | Reopen closed file |
| `⌘⇧P` | Command Palette |
| `⌘F` | Find |
| `⌘⌥F` | Find and Replace |
| `⌘G` / `⌘⇧G` | Find next / previous |
| `Esc` in the search bar | Close it and return to the text |
| `⌘⇧J` | Format JSON |
| `⌘⇧M` | Minify JSON |
| `⌘⇧K` | Clean AI Output |
| `⌘⇧R` | Review Safe Share |
| `⌘⌥C` | Copy All Text |
| `⌘⇧C` | Compare Tabs |
| `⌘⇧D` | Duplicate Line |
| `⌥↑` / `⌥↓` | Move Line Up / Down |
| `⌘+` / `⌘−` / `⌘0` | Increase / decrease / reset font size |

## Project Structure

```
Sources/
  OhbeeEditorCore/   — Pure Swift library: document model, file I/O, transforms, search
  OhbeeEditor/       — SwiftUI + AppKit UI layer
  OhbeeEditorSelfTests/ — Executable self-tests (no XCTest dependency)
Support/
  Info.plist         — App bundle metadata and file type declarations
```

## Open Source

- License: [MIT](LICENSE)
- Changes: [CHANGELOG.md](CHANGELOG.md)
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security and privacy reports: [SECURITY.md](SECURITY.md)

---

© 2026 Ohbee Labs · [ohbee.link](https://ohbee.link)
