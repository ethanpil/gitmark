# GitMark

**GitMark** is a lightweight, pipe-friendly shell script designed to aggregate your Git repository into a single, formatted Markdown file. The output file is designed to be uploaded or pasted into chat interfaces of Large Language Models (LLMs) like ChatGPT, Claude, or Gemini.

It respects your `.gitignore`, filters out "noise" (lockfiles, binaries), and includes a directory tree for structural context.

## ✨ Features

* **Git-Aware:** Respects `.gitignore` (via `git ls-files`). Still works without git, using `find` or a pure-POSIX fallback.
* **Default Excludes:** `node_modules/`, `.git/`, `.wasm`, build/cache folders (`dist`, `build`, `.next`, `__pycache__`, `vendor`, `target`, ...), lockfiles, minified/sourcemap/SVG files, and images/fonts/archives are skipped.
* **Pretty Terminal UI:** On an interactive terminal you get a banner, colored sections and a live progress bar with spinner, file counter and current file while analyzing and writing. When output is piped or redirected, or with `NO_COLOR=1` / `--quiet`, it falls back to plain text.
* **Settings Echo:** Each run prints every setting in effect and whether it is a default or was set in that run.
* **Exclusion Report:** The settings header shows every default exclude pattern in a compact Extensions / Directories / Files table sized to your terminal width. After every run GitMark prints what was excluded and why: counts per category plus the matching files, with fully excluded directories collapsed to their top-level name (e.g. `node_modules/`, `web/dist/`), and oversized/binary/budget drops.
* **Include / Exclude Globs:** `EXCLUDE="*.test.js,docs"` and `INCLUDE="src,*.md"`.
* **Token Budget:** `MAX_TOKENS=50000` drops the largest files first until the export fits.
* **Dry Run:** `--dry-run` shows the files and token estimate without writing anything.
* **Compact Output (lossless):** CRLF and trailing whitespace are stripped (line numbers unaffected), identical files are referenced instead of repeated, the tree prints each directory once, and per-file wrappers are minimal. Set `COMPACT=false` for byte-exact contents.
* **Directory Tree:** A compact map of the file structure at the top of the output.
* **Binary Safety:** Checks mime types so only text files are added.

---

## ⚡ Quick Start (One-Liner)

Run GitMark directly from the web without downloading anything, and leaves no traces except the output file. 
This commands pipes the script into `sh` and runs it in your current repo's directory. Outside a Git repo it still works, but without `.gitignore` rules.

```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | sh

```

*This generates a file named `llm_context.md` in your current directory.*

⚠️ **NOTE:** Are files in your `.gitignore` are still being included? This is happening because git tracks files even if they are in .gitignore if they were committed *before* you added the ignore rule. In this scenario, `git ls-files` faithfully reports everything Git is tracking.  To prevent this from happening you can completely remove the tracked files without deleting them. `git rm -r --cached [item]`

---

## Configuration

You can customize GitMark's behavior by passing environment variables before the `sh` command.

| Variable | Default | Description |
| --- | --- | --- |
| **`OUTPUT_FILE`** | `llm_context.md` | Name of the generated markdown file. |
| **`MAX_FILESIZE_KB`** | `250` | Skip files larger than this (KB). |
| **`ADD_LINE_NUMBERS`** | `false` | Add line numbers to code blocks (costs roughly 10% more tokens). |
| **`EXCLUDE`** | *(none)* | Comma-separated globs to exclude, in addition to the defaults. |
| **`INCLUDE`** | *(none)* | Comma-separated globs; if set, only matching files are kept. |
| **`MAX_TOKENS`** | *(none)* | Token budget. Largest files are dropped first to fit. |
| **`NO_DEFAULT_EXCLUDES`** | `false` | Disable the built-in excludes (except `.git` and the output file). |
| **`DRY_RUN`** | `false` | Same as `--dry-run`. |
| **`QUIET`** | `false` | Same as `--quiet`. |
| **`ESTIMATOR`** | `heuristic` | `heuristic` or `chars` (plain chars/4). |
| **`COMPACT`** | `true` | Lossless size reductions (see Features). `false` keeps file contents byte-exact. |

**Glob syntax:** `*` matches within a path segment, `**` matches across `/`, `?` matches one character. A pattern without a slash matches a file or directory name at any depth (`tests` matches `tests/` and `src/tests/`); a pattern with a slash is anchored to the repo root (`docs/*.md`).

**Flags** (pass after `sh -s --` when piping): `-n/--dry-run`, `-q/--quiet`, `-v/--version`, `-h/--help`.

### Usage Examples

**1. Custom Output Filename**
Save the context to a specific file.

```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | OUTPUT_FILE="backend_context.md" sh

```

**2. Enable Line Numbers**
Add line numbers for easier referencing in chats (costs extra tokens).

```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | ADD_LINE_NUMBERS=true sh

```

**3. Increase File Size Limit**
Include larger files (e.g., up to 500KB).

```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | MAX_FILESIZE_KB=500 sh

```

**4. Exclude Additional Files or Directories**
Exclude files or directories matching a pattern, in addition to the built-in filters. Separate multiple patterns with a comma. Dots are treated as literals.

```bash
# Exclude a single directory
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | EXCLUDE="tests" sh

# Exclude multiple patterns (directories, globs and a file)
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | EXCLUDE="tests,docs,*.test.js,.env" sh

```

> **Note:** `EXCLUDE` is **additive**. To un-exclude a default (e.g. `dist`), set `NO_DEFAULT_EXCLUDES=true` and re-add what you want skipped via `EXCLUDE`.

**5. Combine Multiple Options**
Customize everything at once.

```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | OUTPUT_FILE="full_repo.md" MAX_FILESIZE_KB=200 ADD_LINE_NUMBERS=true sh

```

**6. Preview, Include Only, and Budget**
```bash
# See what would be included, and the token estimate, without writing a file
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | sh -s -- --dry-run

# Only src and markdown files, capped at ~30k tokens
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | INCLUDE="src,*.md" MAX_TOKENS=30000 sh
```

**7. On Windows**
In the Windows cmd.exe shell, you can still pipe the script without saving it, but it will require sh.exe in your path, and its best to set the options before piping, like this:

```batch
SET EXCLUDE=".github,.gitignore,.replit,CHANGELOG.md,.claude,DOCUMENTATION.md,go.mod,go.sum,TODO.md" & curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh | sh.exe

```

---

## Local Installation

For frequent use or if you want to modify the script defaults permanently, download it locally.

1. **Download the script:**
```bash
curl -fsSL https://raw.githubusercontent.com/ethanpil/gitmark/refs/heads/main/gitmark.sh -o gitmark.sh

```


2. **Make it executable:**
```bash
chmod +x gitmark.sh

```


3. **Run it:**
```bash
./gitmark.sh
# OR with options
OUTPUT_FILE="my_app.md" ./gitmark.sh

```

---

## Tests

```bash
sh tests/run.sh
```

## ⚠️ A Note on Token Counts

GitMark prints an **estimated token count** at the end. The default estimator is a linear model over simple text features (letter runs, digits, punctuation, indentation, non-ASCII bytes) fitted against the `cl100k_base` tokenizer on ~2,700 real source and doc files. On held-out files its mean error was about 5% (90th percentile about 12%), against about 16% (90th percentile about 34%) for `chars / 4`; on this repo's own output it lands within 1-6%.

It still cannot be exact: Claude's tokenizer is not public, and different models tokenize differently, so expect roughly +/-10-15%. Non-ASCII text is the weakest spot. For exact numbers use your model's own tokenizer or token-counting API.

Tips to cut tokens further: keep `ADD_LINE_NUMBERS` off (the default; line numbers add roughly 10% on code), `INCLUDE`/`EXCLUDE` to narrow scope, and `MAX_TOKENS` to enforce a budget.
