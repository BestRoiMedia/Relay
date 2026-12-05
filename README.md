# Relay

**Relay** is a native, local-first macOS code editor and live AI session companion built in **C++20** with thin **Objective-C++ (`AppKit` / `TextKit 2`)** adapters and the **Tree-sitter C API** for Apple silicon (`arm64`, macOS 14+).

![Relay Workspace](docs/screenshots/workspace.png)

## Highlights

- **Fast Native Editor (Offline-First):** Opens directly into a clean Editor with an untitled tab and no external dependencies. Powered by **TextKit 2** (`NSTextLayoutManager`), visible-fragment line numbers, instant cached/synchronous syntax coloring, per-tab undo/caret/scroll state, UTF-8/BOM/line-ending preservation, external edit conflict handling, binary file protection, **File → Open Recent**, Quick Open (`⌘P`), Find (`⌘F`), and a `+` new-tab button.
- **Tree-sitter C Syntax Highlighting:** Bundled Tree-sitter C grammars for Swift and JSON (with exact UTF-16 offset mapping for Unicode and emoji), plus Markdown, Python, TypeScript, JavaScript, Shell, C/C++, and Plain Text override.
- **Three Modes (`⌘1` / `⌘2` / `⌘3`):**
  - **Editor** — Project tree, tabs, code, line gutter, and status bar.
  - **Workspace** — Code central with a side-by-side live session map, concise run summary, and evidence-backed agent inspector.
  - **Observatory** — Full session topology diagram, chronological event ledger, and clickable source references (`Session → Open Tidepool Demo` lets you try it offline anytime).
- **Detachable Terminal Companion (`⌘D`):** Pop Observatory into a floating or side-by-side window alongside Terminal.app or iTerm2 with optional **Keep on Top**, non-focus-stealing reveal, and **Redock**.
- **Automatic Live AI Detection:** Open any project folder and Relay automatically detects supported AI coding CLIs running in that folder (`agy`, `claude`, `codex`, `gemini`, `aider`, `opencode`, `goose`, `amp`, `cline`, `kiro`), tracks their active child commands via Darwin `libproc`, and streams real-time workspace file modifications via macOS `FSEvents` — with zero setup required.
- **Terminal-Preserving Live Bridge (`relay watch`):** For richer hook-level tool calls and multi-agent links, `relay watch` spawns a detached per-session C++20 helper over a private per-user Unix-domain socket (`0700`/`0600`, `getpeereid` peer check + CSPRNG nonce + bounded replay journal) while `exec`ing your shell command directly so TTY input, window resizing, Ctrl-C, and exit codes remain untouched.

<details>
<summary>More Screenshots (Editor &amp; Observatory)</summary>

![Relay Editor](docs/screenshots/editor.png)
![Relay Observatory](docs/screenshots/observatory.png)

</details>

## Install

### Build & Install from Source (App + CLI)

Requires macOS 14+ (Apple silicon), Xcode Command Line Tools (Apple Clang with C++20), and CMake 3.24+.

```bash
./scripts/install.sh          # Builds and installs /Applications/Relay.app + ~/.local/bin/relay
./scripts/install.sh --user   # Installs to ~/Applications/Relay.app + ~/.local/bin/relay
```

Or build a drag-and-drop macOS installer disk image (`.dmg`):

```bash
./scripts/package_dmg.sh
open dist/Relay-1.0.0-arm64.dmg
```

After dragging **Relay.app** into **Applications**, open Relay and choose **Relay → Install Command Line Tools…** to link `relay`, `relay-helper`, and `relay-hook` into `~/.local/bin`.

To uninstall cleanly:

```bash
./scripts/uninstall.sh
```

> **Signing note:** Local builds are ad-hoc signed for personal use on your Mac. Distributing prebuilt `.dmg` binaries to other Macs requires Apple Developer ID signing and notarization.

## Connecting Terminal & AI Sessions

Wrap any interactive terminal AI CLI without altering its TTY behavior:

```bash
relay watch -- <your-agent-cli>
```

Optional project-scoped hook integration (preserves existing `.agents/hooks.json` settings and uses neutral defer-to-policy hook responses):

```bash
relay hook-install /path/to/your/project
```

Optional non-recursive zsh wrapper for any command (with one-command removal):

```bash
relay shell-setup <command>   # e.g. relay shell-setup agy
relay shell-remove
```

Inspect active runs or emit explicit parent/child worker events from custom tooling:

```bash
relay status
relay emit --run <run-id> --kind agent.assigned --actor Builder --parent Coordinator
```

## Development & Tests

```bash
cmake -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64
cmake --build build --parallel
ctest --test-dir build --output-on-failure
open build/app/Relay.app
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘N` / `⌘O` / `⌘P` | New untitled / Open file or folder / Quick Open |
| `⌘S` / `⌘⇧S` / `⌘W` | Save / Save As / Close active tab |
| `⌘F` / `⌘Z` / `⌘⇧Z` | Find / Undo / Redo |
| `⌘1` / `⌘2` / `⌘3` | Switch to Editor / Workspace / Observatory |
| `⌘D` | Detach / Redock Companion window |

## Architecture

- `core/` — C++20 event envelope, session reducer, deduplication, gap tracking, path safety, and demo replay.
- `documents/` — C++20 document buffers, encoding/line-ending round-trip, atomic saves, conflict checks, project tree, and search.
- `syntax/` — C++20 Tree-sitter C API highlighting engine and off-main-thread revisioned parse queue.
- `bridge/` — C++20 per-user Unix-domain socket IPC, peer-credential/nonce auth, and bounded append-only journal.
- `cli/` — C++20 `relay`, `relay-helper`, and `relay-hook` executables.
- `app/` — Thin Objective-C++ (`.mm`) AppKit / TextKit 2 UI, Observatory, Companion, and terminal integration.
- `scripts/` — macOS `.dmg` packaging, install, and uninstall scripts.
- `third_party/` — Pinned MIT-licensed dependencies (`tree-sitter`, `tree-sitter-swift`, `tree-sitter-json`, `nlohmann/json`); see [third_party/THIRD_PARTY_NOTICES.md](third_party/THIRD_PARTY_NOTICES.md).

## License

MIT — see [LICENSE](LICENSE).
