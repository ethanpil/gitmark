#!/bin/sh

# Configuration (Defaults can be overridden by Environment Variables)
# Usage: OUTPUT_FILE="my_context.md" ADD_LINE_NUMBERS=false curl ... | sh
OUTPUT_FILE="${OUTPUT_FILE:-llm_context.md}"
MAX_FILESIZE_KB="${MAX_FILESIZE_KB:-100}"
ADD_LINE_NUMBERS="${ADD_LINE_NUMBERS:-true}"
EXCLUDE="${EXCLUDE:-}"

# --- PIPE-AWARENESS LOGIC ---
# If the script is run locally, exclude itself. If piped, $0 is usually 'sh'.
if [ -f "$0" ]; then
    SCRIPT_NAME="$(basename "$0")"
    EXCLUDE_PATTERN="^($SCRIPT_NAME|$OUTPUT_FILE)$"
else
    EXCLUDE_PATTERN="^($OUTPUT_FILE)$"
fi
SELF_PATTERN="$EXCLUDE_PATTERN"

# --- SMART IGNORE (NOISE FILES) ---
# Exclude lockfiles and minified code
NOISE_FILES="package-lock.json|yarn.lock|pnpm-lock.yaml|go.sum|cargo.lock|.min.js|.min.css|.svg"
NOISE_REGEX=$(echo "$NOISE_FILES" | sed 's/\./\\./g')
EXCLUDE_PATTERN="$EXCLUDE_PATTERN|($NOISE_REGEX)"

# --- DEFAULT EXCLUDES (dependencies, VCS data, binaries) ---
# node_modules directories, .git folders and .wasm files are always skipped.
DEFAULT_EXCLUDES='(^|/)node_modules/|(^|/)\.git/|\.wasm$'
EXCLUDE_PATTERN="$EXCLUDE_PATTERN|$DEFAULT_EXCLUDES"

# --- USER-SUPPLIED EXCLUSIONS ---
if [ -n "$EXCLUDE" ]; then
    # Strip surrounding quotes, carriage returns (\r from Windows CMD), and trailing commas
    EXCLUDE=$(printf '%s' "$EXCLUDE" | tr -d '\r' | tr -d '"'"'" | sed 's/,*$//')
    EXCLUDE_REGEX=$(echo "$EXCLUDE" | tr ',' '|' | sed 's/\./\\./g')
    EXCLUDE_PATTERN="$EXCLUDE_PATTERN|($EXCLUDE_REGEX)"
fi

# Temp files: file list + log of files skipped during aggregation
FILE_LIST="$(mktemp)"
SKIP_LOG="$(mktemp)"
trap 'rm -f "$FILE_LIST" "$SKIP_LOG"' EXIT INT TERM

# Detect if we are in a git repo
IS_GIT_REPO=true
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    IS_GIT_REPO=false
    echo "⚠️ Not a git repository. Running without .gitignore rules."
fi

# Helper: Pure-shell recursive file lister (no external dependencies)
_list_files_recursive() {
    for item in "$1"/* "$1"/.*; do
        # Skip non-existent globs and the . / .. entries
        [ -e "$item" ] || continue
        case "$(basename "$item")" in .|..) continue ;; esac

        if [ -d "$item" ]; then
            _list_files_recursive "$item"
        elif [ -f "$item" ]; then
            echo "$item" | sed 's|^\./||'
        fi
    done
}

# Helper: List project files respecting gitignore (git) or using find/shell walk (non-git)
list_files() {
    if [ "$IS_GIT_REPO" = true ]; then
        git ls-files --cached --others --exclude-standard
    elif command -v find >/dev/null 2>&1; then
        find . -type f | sed 's|^\./||'
    else
        _list_files_recursive "."
    fi
}

echo "🚀 Starting export to $OUTPUT_FILE..."

list_files > "$FILE_LIST"

# Initialize file
echo "# Project Context for LLM" > "$OUTPUT_FILE"
echo "Generated on: $(date)" >> "$OUTPUT_FILE"
echo "---" >> "$OUTPUT_FILE"
echo "" >> "$OUTPUT_FILE"

# --- DIRECTORY TREE ---
echo "## Directory Structure" >> "$OUTPUT_FILE"
echo '```text' >> "$OUTPUT_FILE"

if command -v tree >/dev/null 2>&1; then
    grep -vE "$EXCLUDE_PATTERN" "$FILE_LIST" | \
    tree --fromfile . >> "$OUTPUT_FILE"
else
    echo "." >> "$OUTPUT_FILE"
    grep -vE "$EXCLUDE_PATTERN" "$FILE_LIST" | \
    while IFS= read -r file; do
        echo "├── $file" >> "$OUTPUT_FILE"
    done
fi
echo '```' >> "$OUTPUT_FILE"
echo "" >> "$OUTPUT_FILE"
echo "---" >> "$OUTPUT_FILE"

# --- FILE AGGREGATION ---
MAX_BYTES=$((MAX_FILESIZE_KB * 1024))

while IFS= read -r file; do
    # Check exclusion pattern
    if echo "$file" | grep -qE "$EXCLUDE_PATTERN"; then continue; fi

    if [ -f "$file" ]; then
        # Check file size
        FILE_SIZE=$(wc -c < "$file")
        if [ "$FILE_SIZE" -gt "$MAX_BYTES" ]; then
            echo "⚠️ Skipping large file: $file ($((FILE_SIZE / 1024))KB)"
            echo "large" >> "$SKIP_LOG"
            continue
        fi

        # Check if text file using 'file' command
        if file -b --mime-type "$file" | grep -q "text"; then
            echo "✅ Adding: $file"
            
            # Extract extension for code block
            ext="${file##*.}"
            # If no extension, default to text
            if [ "$ext" = "$file" ]; then ext="text"; fi

            echo "## File: \`$file\`" >> "$OUTPUT_FILE"
            echo "<file path=\"$file\">" >> "$OUTPUT_FILE"
            echo '```'"$ext" >> "$OUTPUT_FILE"
            
            # Feature: Optional Line Numbers
            if [ "$ADD_LINE_NUMBERS" = "true" ]; then
                # nl -ba numbers all lines (POSIX equivalent to cat -n)
                nl -ba "$file" >> "$OUTPUT_FILE"
            else
                cat "$file" >> "$OUTPUT_FILE"
            fi
            
            echo '```' >> "$OUTPUT_FILE"
            echo "</file>" >> "$OUTPUT_FILE"
            echo "" >> "$OUTPUT_FILE"
            echo "---" >> "$OUTPUT_FILE"
            echo "" >> "$OUTPUT_FILE"
        else
            echo "binary" >> "$SKIP_LOG"
        fi
    fi
done < "$FILE_LIST"

# --- EXCLUSION REPORT ---
# Count what was dropped, each file attributed to the first matching category.
REMAINING="$(mktemp)"
cp "$FILE_LIST" "$REMAINING"
EXCLUDED_NOTES=""
_note() { # $1=label $2=regex
    n=$(grep -cE "$2" "$REMAINING")
    if [ "$n" -gt 0 ]; then
        EXCLUDED_NOTES="$EXCLUDED_NOTES\n   - $n $1"
        grep -vE "$2" "$REMAINING" > "$REMAINING.new"; mv "$REMAINING.new" "$REMAINING"
    fi
}
_note "file(s) inside node_modules" '(^|/)node_modules/'
_note "file(s) inside .git" '(^|/)\.git/'
_note "WebAssembly (.wasm) file(s)" '\.wasm$'
_note "lockfile/minified/svg noise file(s)" "$NOISE_REGEX"
_note "output/script file(s) (self-exclusion)" "$SELF_PATTERN"
[ -n "$EXCLUDE" ] && _note "file(s) matching your EXCLUDE" "$EXCLUDE_REGEX"
rm -f "$REMAINING" "$REMAINING.new"
N_LARGE=$(grep -c '^large$' "$SKIP_LOG")
N_BIN=$(grep -c '^binary$' "$SKIP_LOG")
[ "$N_LARGE" -gt 0 ] && EXCLUDED_NOTES="$EXCLUDED_NOTES\n   - $N_LARGE file(s) over ${MAX_FILESIZE_KB}KB"
[ "$N_BIN" -gt 0 ] && EXCLUDED_NOTES="$EXCLUDED_NOTES\n   - $N_BIN non-text/binary file(s)"

# --- TOKEN ESTIMATION ---
CHAR_COUNT=$(wc -c < "$OUTPUT_FILE")
EST_TOKENS=$((CHAR_COUNT / 4))

echo ""
echo "✅ Done! Output saved to $OUTPUT_FILE"
echo "📊 Estimated Token Count: ~${EST_TOKENS} tokens (VERY ROUGH ESTIMATE!)"
if [ -n "$EXCLUDED_NOTES" ]; then
    echo "ℹ️  Excluded from output:"
    printf '%b\n' "$EXCLUDED_NOTES" | sed '1{/^$/d}'
fi
