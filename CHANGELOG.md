# Changelog

All notable changes to GitMark are documented here. Format based on [Keep a Changelog](https://keepachangelog.com/).

## [1.2.0] - 2026-12-18

### Added
- Default excludes for `node_modules/`, `.git/`, `.wasm` files, build/cache folders (`dist`, `build`, `.next`, `__pycache__`, `vendor`, `target`, ...), more lockfiles, sourcemaps, and image/font/archive/media files. `NO_DEFAULT_EXCLUDES=true` disables them.
- The settings header shows every default exclude pattern in a compact Extensions / Directories / Files table sized to the terminal width.
- The final summary lists the 10 largest included files with sizes and token estimates.
- End-of-run exclusion report: counts per category plus the matching files, with fully excluded directories collapsed to their top-level name (e.g. `web/dist/node_modules/`).
- Glob syntax (`*`, `**`, `?`) for `EXCLUDE`, and a new `INCLUDE` option.
- `MAX_TOKENS` budget (drops the largest files first), `--dry-run`, `--quiet`, `--help`, `--version`.
- Settings echo showing every setting in effect and whether it is a default or set in that run.
- Interactive terminal UI: banner, colored sections, spinner and live progress bar (plain output when piped, with `--quiet`, or `NO_COLOR=1`).
- Calibrated token estimator (mean error about 5% against `cl100k_base`, versus about 16% for `chars / 4`). `ESTIMATOR=chars` restores the old behavior.
- Lossless output compaction (`COMPACT=true`): CRLF and trailing-whitespace stripping, duplicate-file references, compact directory tree, minimal per-file wrappers.
- Regression tests: `sh tests/run.sh`.

### Changed
- Much faster on large repos: file sizes, mime types, checksums and token estimates are now computed in batches instead of one process per file, and each file is written by a single `awk` process. About 4-5x faster on a 2,000-file test (16.6s to 3.9s; dry run 11.7s to 2.4s), with identical output.
- All output sections wrap or truncate to the terminal width (capped at 80 columns): long paths are shortened with a leading `…`, and the excluded-paths report wraps with a hanging indent.
- `MAX_FILESIZE_KB` now defaults to `250` (was `100`).
- `ADD_LINE_NUMBERS` now defaults to `false`; line numbers, when enabled, use a tab separator.
- `EXCLUDE` patterns are globs matched on path segments (`tests` matches a `tests` file or directory, not any path containing the text).
- Noise patterns are anchored, so `docs.svgs/` is no longer skipped by the `.svg` rule.

### Fixed
- Files with no trailing newline no longer get their closing code fence glued onto the last line.
- Duplicate files are confirmed byte-for-byte (`cmp`) before being replaced by a reference.
- Spurious `awk: warning: escape sequence` messages when listing excluded paths.
- JSON, XML and YAML files were skipped as non-text; they are now included.
- `Cargo.lock` was never excluded because of a lowercase pattern.
- Filenames containing spaces are handled correctly.
- README typos, and the claim that GitMark does not work outside a Git repo.
