#!/bin/sh
# Minimal regression tests for gitmark.sh. Usage: sh tests/run.sh
SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/gitmark.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAIL=0
ok()   { echo "  ok   - $1"; }
bad()  { echo "  FAIL - $1"; FAIL=1; }
has()  { grep -q -- "$2" "$1" && ok "$3" || bad "$3"; }
hasnt(){ grep -q -- "$2" "$1" && bad "$3" || ok "$3"; }

mk() {
    rm -rf "$T/p"; mkdir -p "$T/p/node_modules/x" "$T/p/src" "$T/p/dist" "$T/p/docs.svgs"; cd "$T/p" || exit 1
    echo 'keep' > a.txt; echo '{"a":1}' > package.json; echo 'dep' > node_modules/x/i.js
    printf '\0asm' > b.wasm; echo '{}' > package-lock.json; echo y > "src/sp ace.txt"
    echo 'built' > dist/o.js; echo 'readme' > docs.svgs/readme.md; echo 'x' > logo.svg
    echo 'test' > app.test.js; head -c 200000 /dev/zero | tr '\0' a > big.txt
}

for mode in nogit git; do
    echo "== $mode"; mk
    [ $mode = git ] && { git init -q . && git add -f .; }
    sh "$SCRIPT" > "$T/out.log" 2>&1
    has llm_context.md 'a.txt' "includes normal file"
    has llm_context.md 'sp ace.txt' "handles spaces"
    has llm_context.md 'package.json' "includes json"
    has llm_context.md 'docs.svgs/readme.md' "anchored noise patterns keep docs.svgs/"
    hasnt llm_context.md 'node_modules/x/i.js' "excludes node_modules"
    hasnt llm_context.md 'b.wasm' "excludes wasm"
    hasnt llm_context.md 'dist/o.js' "excludes dist"
    hasnt llm_context.md 'logo.svg' "excludes svg"
    has "$T/out.log" 'inside node_modules' "reports node_modules"
    has "$T/out.log" 'WebAssembly' "reports wasm"
    EXCLUDE='*.test.js' sh "$SCRIPT" -q > "$T/out2.log" 2>&1
    hasnt llm_context.md 'app.test.js' "EXCLUDE glob works"
    [ ! -s "$T/out2.log" ] && ok "quiet prints nothing" || bad "quiet prints nothing"
    INCLUDE='src' sh "$SCRIPT" -q; hasnt llm_context.md 'a.txt' "INCLUDE restricts"; has llm_context.md 'sp ace' "INCLUDE keeps match"
    NO_DEFAULT_EXCLUDES=true sh "$SCRIPT" -q; has llm_context.md 'dist/o.js' "NO_DEFAULT_EXCLUDES un-excludes"
    rm -f llm_context.md; sh "$SCRIPT" --dry-run > "$T/dry.log"; [ ! -f llm_context.md ] && ok "dry-run writes nothing" || bad "dry-run writes nothing"
    has "$T/dry.log" 'Dry run' "dry-run summary"
    MAX_TOKENS=12 sh "$SCRIPT" > "$T/bud.log" 2>&1; has "$T/bud.log" 'MAX_TOKENS' "token budget reported"
done
echo "== compact"
mk; printf 'a  \r\nb\r\n' > crlf.txt; cp a.txt a_copy.txt
sh "$SCRIPT" -q; has llm_context.md 'same-content-as="a.txt"' "dedupes identical files"
hasnt llm_context.md "$(printf '\r')" "strips CR"
hasnt llm_context.md '1	a  $' "strips trailing whitespace"
COMPACT=false sh "$SCRIPT" -q; has llm_context.md 'a_copy.txt">' "COMPACT=false keeps duplicates"
echo "== settings"
mk; MAX_TOKENS=999 sh "$SCRIPT" > "$T/set.log"
has "$T/set.log" 'MAX_TOKENS *999 *\[set in this run\]' "shows run-supplied setting"
has "$T/set.log" 'ADD_LINE_NUMBERS *false *\[default\]' "line numbers default off"
hasnt llm_context.md '^1	' "no line numbers by default"
ADD_LINE_NUMBERS=true sh "$SCRIPT" -q; has llm_context.md '^1	' "line numbers on when requested"
echo "== exclusion report"
mk; mkdir -p web/dist/node_modules/q; echo a > web/dist/node_modules/q/a.js
sh "$SCRIPT" > "$T/rep.log"
has "$T/rep.log" 'web/dist/node_modules/' "collapses excluded dir to its top-level name"
hasnt "$T/rep.log" 'node_modules/x/i.js' "does not list files inside excluded dirs"
has "$T/rep.log" 'Default excludes' "lists default exclude patterns"
has "$T/rep.log" 'MAX_FILESIZE_KB *250 *\[default\]' "max file size defaults to 250"
echo "== largest"
mk; sh "$SCRIPT" > "$T/big.log"
has "$T/big.log" 'Largest included files' "prints largest files section"
has "$T/big.log" 'KB.*package.json\|B .*a.txt' "shows sizes"
echo "== width + warnings"
mk; mkdir -p deep/dir/with/a/very/long/path/structure/for/testing/width/limits/node_modules/q p1/node_modules
echo a > deep/dir/with/a/very/long/path/structure/for/testing/width/limits/node_modules/q/a.js; echo a > p1/node_modules/f.js
COLUMNS=80 EXCLUDE='*.log,aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' sh "$SCRIPT" > "$T/w.log" 2> "$T/w.err"
[ ! -s "$T/w.err" ] && ok "no stderr warnings (awk escapes)" || bad "no stderr warnings: $(head -1 "$T/w.err")"
if command -v python3 >/dev/null 2>&1; then
    python3 -c "import sys; sys.exit(any(len(l.rstrip('\n'))>80 for l in open(sys.argv[1], encoding='utf-8')))" "$T/w.log" \
        && ok "all output lines <= 80 columns" || bad "all output lines <= 80 columns"
fi
echo "== cli"
sh "$SCRIPT" --version | grep -q gitmark && ok "--version" || bad "--version"
sh "$SCRIPT" --help | grep -q Usage && ok "--help" || bad "--help"
[ $FAIL = 0 ] && echo "ALL PASSED" || { echo "SOME FAILED"; exit 1; }
