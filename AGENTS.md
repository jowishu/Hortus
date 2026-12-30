# Working on Hortus

## Editing stability and mandatory regression tests

**Stable input takes priority over preview fidelity.** Apply this rule to every change that can affect editing, including shared Rust and FFI code, typography, rendering, file reloads, toolbars, sidebars and window layout.

- Keep native input responsive. Preserve marked text, selection, undo history and focus. Defer disruptive preview work and saving until IME composition ends. Coalesce duplicate notifications and discard stale asynchronous results.
- Preserve source line breaks in live preview. Long lines may wrap naturally. Merge soft breaks only in reading mode. Keep line height and baseline stable when typing the first character or mixing Chinese and English.
- Keep the visible editing line stable as images, formulas, diagrams, tables and code fences expand, collapse or load. Preserve the source position across mode switches and resizing. Respect manual scrolling. Scroll past end adds optional space. Only explicit typewriter mode may automatically center the caret.

### Required before completing an editor change

1. For a bug fix, reproduce the failure and add or extend a regression test that fails before the fix and passes afterward. Cover new behavior and adjacent interactions. Preserve existing assertions unless the intended behavior changes or a measurement error is demonstrated.
2. Run the affected client's regression suite after the final code change. Use `./tools/test-macos.sh` on macOS, `./tools/test-linux.sh` on Linux and `./tools/test-android.sh` on Android. For shared Rust or FFI changes, also run `cargo test --workspace`. If the standard runner is unavailable, run equivalent tests where possible and document any coverage gaps.
3. Verify continuous typing at the end of a document, IME commit and cancellation, multiline paste, undo/redo, mode switching, sidebar resizing, manual scrolling and moving into and out of rich blocks. Include delayed rendering and long notes. Use isolated temporary notes. Check text, selection and the caret line's position relative to the usable viewport. Exercise uncovered interactions manually.
4. Verify the test summary and report commands, results, skips and blockers. Fix regressions and rerun the affected tests. A successful build alone is insufficient. If any required checks fail or cannot run, explicitly mark verification incomplete.

## Rust workspace

Use rustup stable. On Apple Silicon, prepend the toolchain to `PATH` when needed:

```sh
export PATH="$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin:$PATH"
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
python3 -B tools/test-math-checks.py
python3 -B tools/check-public-tree.py
```

## Platform builds

- **macOS (Apple Silicon, macOS 26.0+, Xcode 27.1 / Swift 6.4):** `./tools/build-macos.sh`, `./tools/test-macos.sh` (runs tests in the background without popping windows or stealing focus; automated screenshot/inspection runs default to background capture and accept `--inspect-foreground` / `HORTUS_INSPECT_FOREGROUND=1` when foreground `CGEvent` input is required). Build with warnings treated as errors; output lands at `build/Hortus.app`.
- **Linux (GTK4 / libadwaita / VTE4, `apps/linux/`):** `./tools/test-linux.sh` (runs GTK4 tests inside an isolated Xvfb virtual screen without opening desktop windows) or `nix flake check`.
- **Android (`arm64-v8a`, API 29+):** `./tools/build-android.sh`, `./tools/test-android.sh` (runs unit tests, all instrumented tests, and signed Release end-to-end smoke inside an isolated headless `-no-window` emulator backed by `$TMPDIR` without polluting `~/.android/avd/`).

Regression tools accept `--output`; defaults write under `target/reports/`.

## Dependencies

- Pin external Cargo dependencies to exact versions (`=x.y.z`).
- Keep `crates/` dependencies under permissive licenses (MIT, Apache-2.0, BSD, MPL-2.0); `apps/` dependencies must stay AGPL-3.0-only compatible.

## License

The entire repository (`crates/`, `apps/`, `tools/`) uses GNU AGPL-3.0-only (`LICENSE`). Preserve CC0 notices on sample notes. Contributions follow AGPL-3.0-only without a CLA.

## Vault isolation

Note folders hold user content only. Write inside a vault exclusively when saving user notes, never for app state, caches, indexes, or leftover temporary files. When an entire external volume is opened as a vault, `.TemporaryItems/…/NSIRD_*` may exist briefly during atomic save; clean it afterward.

## State directories

- Configuration: `~/.config/hortus/` (`$XDG_CONFIG_HOME/hortus/` on Linux).
- Rebuildable caches or recovery drafts: system cache directory (`~/Library/Caches/Hortus/` on macOS).
- Agent session snapshots: persistent app data directory (`~/Library/Application Support/Hortus/agent-sessions/` on macOS).

## Native boundaries

- Native text controls own key handling, input methods, cursor, undo; Rust receives edits, returning semantic structure.
- Rust lays out Mermaid diagrams; each platform only draws scenes so layouts match across all three clients or the CLI.
- Keep RaTeX types encapsulated inside `hortus-math`; register bundled KaTeX fonts off the main thread, preserving OFL attribution.

## Runtime guardrails

- Zero WebView across every client: never link WebKit or JavaScriptCore, never import HTML via `NSAttributedString`, never bundle `.html` or `.js` assets.
- Zero runtime networking or telemetry.
- Keep the interface restrained: establish hierarchy with color, weight, indentation rather than heavy borders or fills.

## Local samples

Private local notes may exist in ignored `fixtures/mermaid/tree/`. Tests requiring them must print why they skip when absent. Assert numeric or structural properties only; never copy private text into committed files, snapshots, or logs. Never commit build outputs, credentials, or machine-specific paths.
