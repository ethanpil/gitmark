#!/bin/sh
# GitMark - aggregate a repository into one Markdown file for LLMs.

VERSION="1.2.0"

# --- CONFIGURATION (override with environment variables) ---
# Record which settings were supplied by the caller (before defaults are applied)
SET_VARS=""
for _v in OUTPUT_FILE MAX_FILESIZE_KB ADD_LINE_NUMBERS EXCLUDE INCLUDE MAX_TOKENS \
          NO_DEFAULT_EXCLUDES DRY_RUN QUIET ESTIMATOR COMPACT; do
    eval "[ -n \"\${$_v:-}\" ]" && SET_VARS="$SET_VARS $_v "
done

OUTPUT_FILE="${OUTPUT_FILE:-llm_context.md}"
MAX_FILESIZE_KB="${MAX_FILESIZE_KB:-250}"
ADD_LINE_NUMBERS="${ADD_LINE_NUMBERS:-false}"
EXCLUDE="${EXCLUDE:-}"                       # comma-separated globs to skip
INCLUDE="${INCLUDE:-}"                       # comma-separated globs; if set, ONLY these are kept
MAX_TOKENS="${MAX_TOKENS:-}"                 # token budget; largest files are dropped first
NO_DEFAULT_EXCLUDES="${NO_DEFAULT_EXCLUDES:-false}"
DRY_RUN="${DRY_RUN:-false}"
QUIET="${QUIET:-false}"
ESTIMATOR="${ESTIMATOR:-heuristic}"          # heuristic | chars
COMPACT="${COMPACT:-true}"                   # lossless size reductions (CR/trailing-space strip, dedupe, compact tree)

usage() {
    cat <<USAGE
GitMark $VERSION - bundle a repository into one Markdown file for LLMs.

Usage: sh gitmark.sh [options]
       curl -fsSL <url>/gitmark.sh | sh -s -- [options]

Options:
  -n, --dry-run   List what would be included, with token estimates; write nothing
  -q, --quiet     Only print errors
  -v, --version   Print version
  -h, --help      Show this help

Environment variables:
  OUTPUT_FILE=llm_context.md   MAX_FILESIZE_KB=250   ADD_LINE_NUMBERS=false
  EXCLUDE=a,b/*.js             INCLUDE=src,*.md      MAX_TOKENS=50000
  NO_DEFAULT_EXCLUDES=false    DRY_RUN=false         QUIET=false
  ESTIMATOR=heuristic|chars    COMPACT=true (false = byte-exact file contents)
Patterns are globs: * (not /), ** (anything), ? ; a pattern with no slash
matches a file or directory name at any depth.
USAGE
}

for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        -v|--version) echo "gitmark $VERSION"; exit 0 ;;
        -n|--dry-run) DRY_RUN=true; SET_VARS="$SET_VARS DRY_RUN " ;;
        -q|--quiet) QUIET=true; SET_VARS="$SET_VARS QUIET " ;;
        *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

log() { [ "$QUIET" = true ] || printf '%s\n' "$*"; }

# Output width: terminal width (COLUMNS, then tput), clamped to 40..80
TW="${COLUMNS:-}"; case "$TW" in ''|*[!0-9]*) TW=$(tput cols 2>/dev/null) ;; esac
case "$TW" in ''|*[!0-9]*) TW=80 ;; esac
[ "$TW" -gt 80 ] && TW=80; [ "$TW" -lt 40 ] && TW=40

# fit_tail STRING MAX -> FIT: keeps the end of long strings, prefixed with "…"
fit_tail() {
    FIT=$1
    if [ "${#FIT}" -gt "$2" ] && [ "$2" -gt 1 ]; then
        _n=$(( ${#FIT} - $2 + 1 )); _pat=$(printf '%*s' "$_n" '' | tr ' ' '?')
        FIT="…${FIT#$_pat}"
    fi
}

# --- UI: colors, banner, progress bar -----------------------------------------
# Animation and color are used only on an interactive terminal (and never with
# --quiet). When output is piped or redirected, plain text is printed instead.
FANCY=false; [ -t 1 ] && [ "$QUIET" != true ] && [ "${TERM:-}" != dumb ] && FANCY=true
if [ "$FANCY" = true ] && [ -z "${NO_COLOR:-}" ]; then
    ESC=$(printf '\033')
    RST="$ESC[0m"; BLD="$ESC[1m"; DIM="$ESC[2m"; RED="$ESC[31m"; GRN="$ESC[32m"
    YLW="$ESC[33m"; CYN="$ESC[36m"; MAG="$ESC[35m"
else
    RST=""; BLD=""; DIM=""; RED=""; GRN=""; YLW=""; CYN=""; MAG=""
fi
CLR=""; [ "$FANCY" = true ] && CLR=$(printf '\033[K')
WARN_LOG=""; PROG_LABEL=""; PROG_TOTAL=0; PROG_N=0

banner() {
    [ "$QUIET" = true ] && return
    if [ "$FANCY" = true ]; then
        printf '%s\n' "${CYN}${BLD}  ╭──────────────────────────────────────╮${RST}"
        _pad=$((38 - 2 - 11 - ${#VERSION}))
        printf '%s\n' "${CYN}${BLD}  │${RST}  ${MAG}${BLD}◆ GitMark${RST} ${DIM}v$VERSION${RST}$(printf '%*s' "$_pad" '')${CYN}${BLD}│${RST}"
        printf '%s\n' "${CYN}${BLD}  │${RST}  ${DIM}repo → one markdown file, for LLMs${RST}  ${CYN}${BLD}│${RST}"
        printf '%s\n\n' "${CYN}${BLD}  ╰──────────────────────────────────────╯${RST}"
    else
        printf 'GitMark %s\n\n' "$VERSION"
    fi
}

section() { log "${BLD}${CYN}▸ $1${RST}"; }
okline()  { log "  ${GRN}✔${RST} $1"; }
warn() {  # shown immediately on plain output; held until the bar finishes on a terminal
    if [ "$FANCY" = true ] && [ "$PROG_TOTAL" -gt 0 ]; then WARN_LOG="$WARN_LOG
  ${YLW}⚠${RST} $1"
    else log "  ${YLW}⚠${RST} $1"; fi
}

spin_frame() {
    case $(( $1 % 10 )) in
        0) printf '⠋';; 1) printf '⠙';; 2) printf '⠹';; 3) printf '⠸';; 4) printf '⠼';;
        5) printf '⠴';; 6) printf '⠦';; 7) printf '⠧';; 8) printf '⠇';; *) printf '⠏';;
    esac
}

progress_start() { PROG_LABEL="$1"; PROG_TOTAL="$2"; PROG_N=0; WARN_LOG=""; PROG_FIX=$((2 + 1 + 1 + 10 + 1 + 20 + 1 + 4 + 1)); }
progress_tick() {  # $1 = current item label
    PROG_N=$((PROG_N + 1))
    [ "$FANCY" = true ] || return 0
    [ "$PROG_TOTAL" -gt 0 ] || return 0
    pct=$((PROG_N * 100 / PROG_TOTAL)); filled=$((pct * 20 / 100)); bar=""; i=0
    while [ $i -lt 20 ]; do
        if [ $i -lt $filled ]; then bar="$bar█"; else bar="$bar░"; fi
        i=$((i + 1))
    done
    _cnt="$PROG_N/$PROG_TOTAL"
    fit_tail "$1" $((TW - PROG_FIX - ${#_cnt} - 1))
    printf '\r%s  %s%s%s %-10s %s%s%s %3d%% %s%s%s %s%s%s' "$CLR" "$CYN" "$(spin_frame "$PROG_N")" "$RST" \
        "$PROG_LABEL" "$GRN" "$bar" "$RST" "$pct" "$DIM" "$_cnt" "$RST" "$DIM" "$FIT" "$RST"
}
progress_end() {
    if [ "$FANCY" = true ] && [ "$PROG_TOTAL" -gt 0 ]; then
        printf '\r%s' "$CLR"
        okline "$PROG_LABEL ${DIM}($PROG_TOTAL file(s))${RST}"
        [ -n "$WARN_LOG" ] && printf '%s\n' "$WARN_LOG"
    fi
    WARN_LOG=""; PROG_TOTAL=0
}

# Names in the default excludes that are directories (everything else without a
# leading "*." is a file name); used to lay the patterns out in three columns.
DEFAULT_DIR_NAMES=" .git node_modules dist build .next .nuxt __pycache__ .pytest_cache .venv venv vendor target coverage "

print_default_excludes() {
    _w=$TW
    : > "$WORK/c_ext"; : > "$WORK/c_dir"; : > "$WORK/c_file"
    {
        printf '%s\n' ".git"
        while IFS='|' read -r _label _globs; do printf '%s\n' "$_globs" | tr ',' '\n'; done <<GROUPS
$DEFAULT_GROUPS
GROUPS
    } | while IFS= read -r _g; do
        case "$_g" in
            \*.*) printf '%s\n' "${_g#\*}" >> "$WORK/c_ext" ;;
            *) case "$DEFAULT_DIR_NAMES" in *" $_g "*) printf '%s\n' "$_g" >> "$WORK/c_dir" ;; *) printf '%s\n' "$_g" >> "$WORK/c_file" ;; esac ;;
        esac
    done
    # Pick how many items per row in each column so the table is as short as possible
    awk -v W="$((_w - 3))" -v B="$BLD" -v R="$RST" -v D="$DIM" -v F1="$WORK/c_ext" -v F2="$WORK/c_dir" -v F3="$WORK/c_file" '
    function load(f, k,   l) { while ((getline l < f) > 0) { n[k]++; it[k, n[k]] = l; if (length(l) > w[k]) w[k] = length(l) } close(f) }
    BEGIN {
        load(F1, 1); load(F2, 2); load(F3, 3)
        hd[1] = "Extensions"; hd[2] = "Directories"; hd[3] = "Files"
        for (k = 1; k <= 3; k++) w[k] += 1
        best = 1e9
        for (a = 1; a <= 10; a++) for (b = 1; b <= 6; b++) for (c = 1; c <= 4; c++) {
            w1 = a * w[1]; if (w1 < 11) w1 = 11; w2 = b * w[2]; if (w2 < 12) w2 = 12
            wid = w1 + w2 + c * w[3] + 4
            if (wid > W) continue
            r = int((n[1] + a - 1) / a); r2 = int((n[2] + b - 1) / b); r3 = int((n[3] + c - 1) / c)
            if (r2 > r) r = r2; if (r3 > r) r = r3
            if (r < best || (r == best && wid < bw)) { best = r; bw = wid; pa = a; pb = b; pc = c }
        }
        if (best == 1e9) { pa = 3; pb = 1; pc = 1; best = int((n[1] + 2) / 3) }
        cw1 = pa * w[1]; if (cw1 < 11) cw1 = 11; cw2 = pb * w[2]; if (cw2 < 12) cw2 = 12
        printf "   %s%-*s  %-*s  %s%s\n", B, cw1, hd[1], cw2, hd[2], hd[3], R
        for (r = 0; r < best; r++) {
            line = ""
            for (i = 1; i <= pa; i++) { x = it[1, r * pa + i]; line = line sprintf("%-*s", w[1], x) }
            line = sprintf("%-*s  ", cw1, line)
            seg = ""
            for (i = 1; i <= pb; i++) { x = it[2, r * pb + i]; seg = seg sprintf("%-*s", w[2], x) }
            line = line sprintf("%-*s  ", cw2, seg)
            for (i = 1; i <= pc; i++) { x = it[3, r * pc + i]; line = line sprintf("%-*s", w[3], x) }
            sub(/ +$/, "", line)
            print "   " line
        }
    }'
    log "   ${DIM}Also skipped: the output file and this script.${RST}"
    log "   ${DIM}Off: NO_DEFAULT_EXCLUDES=true   Add more: EXCLUDE=\"a,b\"${RST}"
}

print_settings() {
    section "Settings"
    for _v in OUTPUT_FILE MAX_FILESIZE_KB ADD_LINE_NUMBERS COMPACT EXCLUDE INCLUDE MAX_TOKENS \
              NO_DEFAULT_EXCLUDES ESTIMATOR DRY_RUN QUIET; do
        eval "_val=\$$_v"
        [ -n "$_val" ] || _val="(none)"
        case "$SET_VARS" in
            *" $_v "*) _tag="${YLW}${BLD}[set in this run]${RST}" ;;
            *) _tag="${DIM}[default]${RST}" ;;
        esac
        fit_tail "$_val" 24; _val=$FIT
        log "   $(printf '%-20s' "$_v") $(printf '%-24s' "$_val") $_tag"
    done
    log ""
    section "Default excludes"
    if [ "$NO_DEFAULT_EXCLUDES" = true ]; then
        log "   ${YLW}disabled${RST} ${DIM}(only .git and the output file are skipped)${RST}"
    else
        [ "$QUIET" = true ] || print_default_excludes
    fi
    log ""
}

human_size() {  # bytes -> KB/MB
    if [ "$1" -ge 1048576 ]; then echo "$(($1 / 1048576)).$(($1 % 1048576 * 10 / 1048576)) MB"
    elif [ "$1" -ge 1024 ]; then echo "$(($1 / 1024)).$(($1 % 1024 * 10 / 1024)) KB"
    else echo "$1 B"; fi
}
START_TS=$(date +%s)

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t gitmark)" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT INT TERM
FILE_LIST="$WORK/all"; RULES="$WORK/rules"; FILTERED="$WORK/filtered"
CAND="$WORK/cand"; SELECTED="$WORK/selected"; : > "$RULES"; : > "$CAND"

# --- GLOB -> REGEX -----------------------------------------------------------
glob_to_regex() {
    g="$1"
    g="${g#./}"; g="${g%/}"
    anchored=false
    case "$g" in /*) anchored=true; g="${g#/}" ;; */*) anchored=true ;; esac
    body=$(printf '%s' "$g" | sed -e 's/[].[+^$(){}|\\]/\\&/g' \
        -e 's|\*\*|%%DS%%|g' -e 's|\*|[^/]*|g' -e 's|?|[^/]|g' -e 's|%%DS%%|.*|g')
    if [ "$anchored" = true ]; then printf '^%s(/|$)' "$body"
    else printf '(^|/)%s(/|$)' "$body"; fi
}

# add_rule "label" "glob,glob,..."  -> appends "label<TAB>regex" to RULES
add_rule() {
    label="$1"; list="$2"; alt=""
    set -f
    for g in $(printf '%s' "$list" | tr -d '\r"'"'" | tr ',' ' '); do
        [ -n "$g" ] || continue
        r=$(glob_to_regex "$g")
        alt="${alt:+$alt|}$r"
    done
    set +f
    [ -n "$alt" ] && printf '%s\t%s\n' "$label" "$alt" >> "$RULES"
}

# --- RULES (order = how exclusions are attributed in the report) -------------
SELF_LIST="$OUTPUT_FILE"
[ -f "$0" ] && SELF_LIST="$SELF_LIST,$(basename "$0")"
add_rule "output/script file(s)" "$SELF_LIST"
add_rule "file(s) inside .git" ".git"
# Built-in exclude groups ("label|globs"), applied unless NO_DEFAULT_EXCLUDES=true
DEFAULT_GROUPS='file(s) inside node_modules|node_modules
WebAssembly (.wasm) file(s)|*.wasm
build/cache/vendor file(s)|dist,build,.next,.nuxt,__pycache__,.pytest_cache,.venv,venv,vendor,target,coverage,.DS_Store,Thumbs.db
lockfile(s)|package-lock.json,yarn.lock,pnpm-lock.yaml,go.sum,Cargo.lock,poetry.lock,composer.lock,Gemfile.lock
minified/sourcemap/svg file(s)|*.min.js,*.min.css,*.map,*.svg
image/font/archive/media file(s)|*.png,*.jpg,*.jpeg,*.gif,*.ico,*.webp,*.bmp,*.pdf,*.woff,*.woff2,*.ttf,*.eot,*.otf,*.zip,*.tar,*.gz,*.tgz,*.7z,*.jar,*.mp3,*.mp4,*.mov,*.exe,*.dll,*.so,*.dylib'
if [ "$NO_DEFAULT_EXCLUDES" != true ]; then
    while IFS='|' read -r _label _globs; do add_rule "$_label" "$_globs"; done <<GROUPS
$DEFAULT_GROUPS
GROUPS
fi
add_rule "file(s) matching your EXCLUDE" "$EXCLUDE"

# --- FILE LISTING ------------------------------------------------------------
IS_GIT_REPO=true
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    IS_GIT_REPO=false
    NOT_GIT_NOTE=1
fi

_list_files_recursive() {
    for item in "$1"/* "$1"/.*; do
        [ -e "$item" ] || continue
        case "$(basename "$item")" in .|..) continue ;; esac
        if [ -d "$item" ]; then _list_files_recursive "$item"
        elif [ -f "$item" ]; then printf '%s\n' "$item" | sed 's|^\./||'; fi
    done
}

list_files() {
    if [ "$IS_GIT_REPO" = true ]; then
        git ls-files --cached --others --exclude-standard
    elif command -v find >/dev/null 2>&1; then
        find . -type f | sed 's|^\./||'
    else
        _list_files_recursive "."
    fi
}

is_text() {
    if command -v file >/dev/null 2>&1; then
        file -b --mime-type "$1" | grep -qE 'text|json|xml|javascript|x-sh|yaml|toml'
    else
        [ -s "$1" ] && grep -qI . "$1"
    fi
}

# --- TOKEN ESTIMATION --------------------------------------------------------
# heuristic: a linear model over simple text features (letter runs, digits,
# punctuation, indentation, ...) fitted by least squares against the cl100k_base
# tokenizer on ~2,700 real source/doc files (mean error ~5%, vs ~16% for chars/4).
# Claude's tokenizer is not public, so treat the number as +/- 10-15%.
# chars: bytes/4.
EST_AWK='
function flush() {
    n = 0.0893*lines + 0.9038*indent + 0.7275*aruns + 0.0767*letters + 0.0406*up \
      + 1.1969*druns + 0.3834*digits + 0.2666*us + 0.6953*wsr + 0.4867*na + 0.3234*punct + ln*lines
    printf "%d %s\n", n + 0.5, cur
    lines = indent = aruns = letters = up = druns = digits = us = wsr = na = punct = 0
}
FNR == 1 && NR > 1 { flush() }
{
    cur = FILENAME; lines++; s = $0
    if (s ~ /^[ \t]+[^ \t]/) indent++
    t = s; aruns += gsub(/[A-Za-z]+/, "", t); letters += length(s) - length(t)
    t2 = s; up += gsub(/[A-Z]/, "", t2)
    u = t; druns += gsub(/[0-9]+/, "", u); digits += length(t) - length(u)
    v = u; us += gsub(/_/, "", v)
    w = v; wsr += gsub(/[ \t]+/, "", w)
    x = w; na += gsub(/[\200-\377]/, "", x)
    punct += length(x)
}
END { if (NR > 0) flush() }'

# est_tokens FILE [EXTRA_PER_LINE] -> prints one number
est_tokens() {
    if [ "$ESTIMATOR" = chars ]; then
        echo $(( $(wc -c < "$1") / 4 ))
    else
        _o=$(LC_ALL=C awk -v ln="${2:-0}" "$EST_AWK" "./$1"); echo "${_o%% *}"
    fi
}

# Batch helpers: process many files per process instead of one process per file.
HAVE_XARGS0=false
printf 'a\0b\0' | xargs -0 echo >/dev/null 2>&1 && HAVE_XARGS0=true
# nul_list FILE: print the list with "./" prefixed, NUL-separated
nul_list() { sed 's|^|./|' "$1" | tr '\n' '\0'; }

# Print a file's content as it will appear in the output (lossless clean-up when COMPACT=true)
emit_content() {
    if [ "$COMPACT" = true ]; then
        case "$1" in
            *.md|*.markdown|*.rst) tr -d '\r' < "$1" ;;                     # trailing spaces can be meaningful here
            *) tr -d '\r' < "$1" | sed 's/[ \t]*$//' ;;
        esac
    else
        cat "$1"
    fi
}

# Compact directory tree: each directory printed once, indented (reads paths on stdin)
compact_tree() {
    awk '{ n = split($0, p, "/"); same = 1
        for (i = 1; i < n; i++) {
            if (same && i <= dn && dir[i] == p[i]) continue
            same = 0; dir[i] = p[i]
            printf "%*s%s/\n", (i - 1) * 2, "", p[i]
        }
        dn = n - 1
        printf "%*s%s\n", (n - 1) * 2, "", p[n] }'
}

# --- FILTER ------------------------------------------------------------------
banner
print_settings
section "Scanning"
[ -n "${NOT_GIT_NOTE:-}" ] && warn "Not a git repository: no .gitignore rules applied."
list_files | sort -u > "$FILE_LIST"
okline "Found $(wc -l < "$FILE_LIST" | tr -d ' ') file(s)"
EXCLUDED_NOTES=""
add_note() { EXCLUDED_NOTES="$EXCLUDED_NOTES
   - $1${2:+
      >> $2}"; }

# Collapse excluded paths to the topmost excluded directory (or the file itself)
# and join up to 12 of them on one line. Reads paths on stdin; $1 = regex.
summarize_excluded() {
    RE="$1" awk '{ re = ENVIRON["RE"]; n = split($0, p, "/"); pre = ""
        for (i = 1; i <= n; i++) {
            pre = (i == 1 ? p[i] : pre "/" p[i])
            if (pre ~ re) { print (i < n ? pre "/" : pre); next } } }' | sort -u | \
    awk 'NR <= 12 { s = s (NR > 1 ? ", " : "") $0 } END { if (NR > 12) s = s " (+" NR - 12 " more)"; print s }'
}

cp "$FILE_LIST" "$FILTERED"
if [ -n "$INCLUDE" ]; then
    : > "$RULES.inc"; RULES_BAK="$RULES"; RULES="$RULES.inc"
    add_rule "include" "$INCLUDE"; INC_RE=$(cut -f2 "$RULES"); RULES="$RULES_BAK"
    before=$(wc -l < "$FILTERED")
    grep -E "$INC_RE" "$FILE_LIST" > "$FILTERED" || : > "$FILTERED"
    n=$((before - $(wc -l < "$FILTERED")))
    [ "$n" -gt 0 ] && add_note "$n file(s) not matching INCLUDE"
fi

while IFS="$(printf '\t')" read -r label regex; do
    n=$(grep -cE "$regex" "$FILTERED")
    if [ "$n" -gt 0 ]; then
        add_note "$n $label" "$(grep -E "$regex" "$FILTERED" | summarize_excluded "$regex")"
        grep -vE "$regex" "$FILTERED" > "$FILTERED.new"; mv "$FILTERED.new" "$FILTERED"
    fi
done < "$RULES"
okline "Applied filters ${DIM}→ $(wc -l < "$FILTERED" | tr -d ' ') file(s) remain${RST}"

# --- PRE-PASS: size/type checks and optional token budget --------------------
MAX_BYTES=$((MAX_FILESIZE_KB * 1024))
N_LARGE=0; N_BIN=0; N_BUDGET=0
LN_COST=0; [ "$ADD_LINE_NUMBERS" = true ] && LN_COST=1.5
NEED_TOKENS=false; { [ "$DRY_RUN" = true ] || [ -n "$MAX_TOKENS" ]; } && NEED_TOKENS=true

section "Analyzing"
EXIST="$WORK/exist"; : > "$EXIST"
while IFS= read -r _f; do [ -f "$_f" ] && printf '%s\n' "$_f"; done < "$FILTERED" > "$EXIST"
N_EXIST=$(wc -l < "$EXIST" | tr -d ' ')

# Fast path: one wc and one file(1) process for all files (falls back to per-file)
BATCH=false
if [ "$HAVE_XARGS0" = true ] && command -v file >/dev/null 2>&1 && [ "$N_EXIST" -gt 0 ]; then
    nul_list "$EXIST" | xargs -0 -n 200 sh -c 'wc -c "$@" /dev/null' sh 2>/dev/null \
        | grep -E '^ *[0-9]+ \./' > "$WORK/sizes"
    sed 's|^|./|' "$EXIST" | file -b --mime-type -f - > "$WORK/mimes" 2>/dev/null
    if [ "$(wc -l < "$WORK/sizes" | tr -d ' ')" = "$N_EXIST" ] && [ "$(wc -l < "$WORK/mimes" | tr -d ' ')" = "$N_EXIST" ]; then
        BATCH=true; exec 3< "$WORK/sizes" 4< "$WORK/mimes"
    fi
fi

progress_start "Analyzing" "$N_EXIST"
while IFS= read -r file; do
    progress_tick "$file"
    if [ "$BATCH" = true ]; then
        read -r size _n <&3; read -r mime <&4
        case "$mime" in *text*|*json*|*xml*|*javascript*|*x-sh*|*yaml*|*toml*) _istext=true ;; *) _istext=false ;; esac
    else
        size=$(wc -c < "$file"); _istext=false; is_text "$file" && _istext=true
    fi
    if [ "$size" -gt "$MAX_BYTES" ]; then
        fit_tail "$file" $((TW - 36)); warn "Skipping large file: $FIT ($((size / 1024))KB)"; N_LARGE=$((N_LARGE + 1)); continue
    fi
    if [ "$_istext" != true ]; then N_BIN=$((N_BIN + 1)); continue; fi
    printf '0 %s\n' "$file" >> "$CAND"
done < "$EXIST"
[ "$BATCH" = true ] && exec 3<&- 4<&-
progress_end

# Token estimates for the candidates (only needed for --dry-run / MAX_TOKENS)
if [ "$NEED_TOKENS" = true ] && [ -s "$CAND" ]; then
    sed 's/^[0-9]* //' "$CAND" > "$WORK/cand_files"
    if [ "$HAVE_XARGS0" = true ] && [ "$ESTIMATOR" != chars ]; then
        nul_list "$WORK/cand_files" | LC_ALL=C xargs -0 awk -v ln="$LN_COST" "$EST_AWK" \
            | sed 's|^\([0-9]*\) \./|\1 |' > "$WORK/cand_tok"
    fi
    if [ "$(wc -l < "$WORK/cand_tok" 2>/dev/null | tr -d ' ')" != "$(wc -l < "$CAND" | tr -d ' ')" ]; then
        : > "$WORK/cand_tok"
        while IFS= read -r _f; do printf '%s %s\n' "$(est_tokens "$_f" "$LN_COST")" "$_f"; done < "$WORK/cand_files" > "$WORK/cand_tok"
    fi
    cp "$WORK/cand_tok" "$CAND"
fi

cp "$CAND" "$SELECTED"
if [ -n "$MAX_TOKENS" ]; then
    sort -n "$CAND" | awk -v max="$MAX_TOKENS" '{ if (used + $1 <= max) { used += $1; print } }' > "$WORK/picked"
    # keep original order
    awk 'NR==FNR { sub(/^[0-9]+ /, ""); keep[$0]; next } { f=$0; sub(/^[0-9]+ /, "", f); if (f in keep) print }' \
        "$WORK/picked" "$CAND" > "$SELECTED"
    N_BUDGET=$(( $(wc -l < "$CAND") - $(wc -l < "$SELECTED") ))
fi
[ "$N_LARGE" -gt 0 ] && add_note "$N_LARGE file(s) over ${MAX_FILESIZE_KB}KB"
[ "$N_BIN" -gt 0 ] && add_note "$N_BIN non-text/binary/empty file(s)"
[ "$N_BUDGET" -gt 0 ] && add_note "$N_BUDGET file(s) dropped to fit MAX_TOKENS=$MAX_TOKENS (largest first)"

print_largest() {  # 10 largest included files (by size on disk)
    [ -s "$SELECTED" ] || return 0
    log ""
    log "${BLD}${CYN}▸ Largest included files${RST}"
    sed 's/^[0-9]* //' "$SELECTED" > "$WORK/lg_files"
    if [ "$HAVE_XARGS0" = true ]; then
        nul_list "$WORK/lg_files" | xargs -0 -n 200 sh -c 'wc -c "$@" /dev/null' sh 2>/dev/null \
            | grep -E '^ *[0-9]+ \./' | sed 's|^ *\([0-9]*\) \./|\1 |'
    else
        while IFS= read -r _f; do printf '%s %s\n' "$(wc -c < "$_f" | tr -d ' ')" "$_f"; done < "$WORK/lg_files"
    fi | sort -rn | head -10 | while IFS= read -r _l; do
        _b=${_l%% *}; _f=${_l#* }
        fit_tail "$_f" $((TW - 27))
        log "   $(printf '%9s' "$(human_size "$_b")")  ${DIM}$(printf "%-11s" "~$(est_tokens "$_f" 0) tok")${RST}  $FIT"
    done
}

print_report() {
    [ -n "$EXCLUDED_NOTES" ] || return 0
    log ""
    log "${BLD}${CYN}▸ Excluded from output${RST}"
    [ "$QUIET" = true ] && return 0
    # Wrap to the terminal width; details get a hanging indent
    printf '%s\n' "$EXCLUDED_NOTES" | awk -v W="$TW" '
    function wrap(text, first, rest, width,   words, n, i, line, out, pre) {
        n = split(text, words, " "); line = ""; pre = first
        for (i = 1; i <= n; i++) {
            w = words[i]
            if (length(w) > width) w = "…" substr(w, length(w) - width + 2)
            if (line != "" && length(line) + 1 + length(w) > width) { print pre line; pre = rest; line = w }
            else line = (line == "" ? w : line " " w)
        }
        if (line != "") print pre line
    }
    /^$/ { next }
    /^   - / { wrap(substr($0, 6), "  • ", "    ", W - 4); next }
    /^      >> / { wrap(substr($0, 10), "      ↳ ", "        ", W - 8); next }
    { print }'
}

# --- DRY RUN -----------------------------------------------------------------
if [ "$DRY_RUN" = true ]; then
    total=0
    while IFS= read -r line; do
        t=${line%% *}; f=${line#* }; total=$((total + t))
        fit_tail "$f" $((TW - 22)); log "  ${DIM}•${RST} $FIT ${DIM}(~$t tokens)${RST}"
    done < "$SELECTED"
    log ""
    print_largest
    log ""
    log "${YLW}${BLD}Dry run:${RST} nothing written. ~$total tokens across $(wc -l < "$SELECTED" | tr -d ' ') file(s)."
    print_report
    exit 0
fi

# --- WRITE OUTPUT ------------------------------------------------------------
{
    echo "# Project Context for LLM"
    echo "Generated on: $(date)"
    echo "---"
    echo ""
    echo "## Directory Structure"
    echo '```text'
    sort "$FILTERED" | compact_tree
    echo '```'
    echo ""
} > "$OUTPUT_FILE"

# Duplicate detection: one cksum process for all selected files, aligned with SELECTED
DUPCOL="$WORK/dupcol"; : > "$DUPCOL"
N_DUP=0
if [ "$COMPACT" = true ] && [ -s "$SELECTED" ]; then
    sed 's/^[0-9]* //' "$SELECTED" > "$WORK/sel_files"
    if [ "$HAVE_XARGS0" = true ]; then
        nul_list "$WORK/sel_files" | xargs -0 cksum 2>/dev/null > "$WORK/sums"
    else
        while IFS= read -r _f; do cksum "./$_f"; done < "$WORK/sel_files" > "$WORK/sums" 2>/dev/null
    fi
    awk 'NR == FNR { n = $0; sub(/^[0-9]+ [0-9]+ \.\//, "", n); key[n] = $1 " " $2; next }
         { f = $0; k = key[f]
           if (k != "" && (k in first)) print first[k]; else { print ""; if (k != "") first[k] = f } }' \
        "$WORK/sums" "$WORK/sel_files" > "$DUPCOL"
fi
[ -s "$DUPCOL" ] || awk '{ print "" }' "$SELECTED" > "$DUPCOL"

if [ "$COMPACT" = true ]; then GM_STRIP=1; else GM_STRIP=0; fi
if [ "$ADD_LINE_NUMBERS" = true ]; then GM_NUMS=1; else GM_NUMS=0; fi
log ""
section "Writing"
if [ "$FANCY" = true ]; then progress_start "Writing" "$(wc -l < "$SELECTED" | tr -d ' ')"; fi
exec 5< "$DUPCOL"
while IFS= read -r line; do
    file=${line#* }
    read -r dup <&5
    if [ "$FANCY" = true ]; then progress_tick "$file"; else fit_tail "$file" $((TW - 4)); log "  ${GRN}+${RST} $FIT"; fi
    base=${file##*/}; ext=${base##*.}
    [ "$ext" = "$base" ] && ext="text"
    # a checksum match is confirmed byte-for-byte before a file is replaced by a reference
    if [ -n "$dup" ] && ! cmp -s "$file" "$dup"; then dup=""; fi
    if [ -n "$dup" ]; then
        N_DUP=$((N_DUP + 1))
        printf '<file path="%s" same-content-as="%s" />\n\n' "$file" "$dup" >> "$OUTPUT_FILE"
        continue
    fi
    # one awk process per file: strips CR/trailing spaces (not in .md/.rst), numbers lines, wraps
    case "$file" in *.md|*.markdown|*.rst) _trim=0 ;; *) _trim=$GM_STRIP ;; esac
    GM_PATH="$file" GM_EXT="$ext" awk -v strip="$GM_STRIP" -v trim="$_trim" -v nums="$GM_NUMS" '
        BEGIN { print "<file path=\"" ENVIRON["GM_PATH"] "\">"; print "```" ENVIRON["GM_EXT"] }
        { if (strip) gsub(/\r/, ""); if (trim) sub(/[ \t]+$/, ""); if (nums) print NR "\t" $0; else print $0 }
        END { print "```"; print "</file>"; print "" }' "./$file" >> "$OUTPUT_FILE"
done < "$SELECTED"
exec 5<&-
progress_end
[ "$N_DUP" -gt 0 ] && add_note "$N_DUP file(s) with duplicate content (referenced, not repeated)"

# --- SUMMARY -----------------------------------------------------------------
if [ "$ESTIMATOR" = chars ]; then METHOD="chars/4"; else METHOD="calibrated heuristic, +/-10-15%"; fi
EST_TOKENS=$(est_tokens "$OUTPUT_FILE" 0)
ELAPSED=$(( $(date +%s) - START_TS ))
OUT_BYTES=$(wc -c < "$OUTPUT_FILE")
N_FILES=$(wc -l < "$SELECTED" | tr -d ' ')
log ""
log "${GRN}${BLD}✔ Done${RST} in ${ELAPSED}s"
fit_tail "$OUTPUT_FILE" $((TW - 40))
log "   ${BLD}Output${RST}   $FIT ${DIM}($(human_size "$OUT_BYTES"), $N_FILES file(s))${RST}"
log "   ${BLD}Tokens${RST}   ~${EST_TOKENS} ${DIM}($METHOD; rough estimate)${RST}"
print_largest
print_report
