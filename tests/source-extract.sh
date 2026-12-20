#!/usr/bin/env bash
# sources: programs/source-extract.nix programs/source-extract
# programs/source-extract, network-free: every source is a local fixture (file: URIs; one http: URI to a closed port for the dead case; one loopback server).
#   1. each selector kind: text-quote on HTML (tags, entities, script ignored) and on plain text; pdf-quote on a page (pdftotext faked: the PDF engine's
#      own part is the page split and the quote, poppler's is the text layer); property-path json (a Wikidata-shaped entity), ucd (a UnicodeData line),
#      iana-xml (a registry record); each records uri, selector, text, matched, fetched_at, sha256
#   2. a moved passage: found away from its recorded position, still matched, recorded as moved
#   3. a dead URI (no file; a closed port): not matched, with the reason, no sha
#   4. a quote that occurs twice: ambiguous, not matched; a prefix, or a suffix, decides
#   5. ORed finds: the first that matches is the record's; a value that is not the exact text is not a match
#   6. the cache: --offline reads the last fetch with the source gone; a pinned sha256 reads exactly those bytes after the source changed; offline
#      with nothing cached is not a match
#   7. verify: verified only on a match at the claim's uri; a claim saying verified without one exits 3 and is named; no uri / no selector are reasons
#   8. charsets: Shift_JIS, EUC-JP and ISO-2022-JP pages decoded by the HTTP header, else the <meta>, else UTF-8; the record names it; offline and
#      pinned reads decode by the cached header charset
#   9. an OCR text layer: pdf-quote with text_layer "ocr" reads the page from tesseract (faked: a page image is the page's text), not pdftotext; the
#      record says text_layer ocr with the engine, its version, languages, dpi and psm; the OCR text is cached by the PDF's sha256, page and engine
#      settings (a second read runs no engine); verify's verified_reason says "matched OCR text layer, tesseract <ver>", unlike a born-digital match;
#      an unknown layer, bad languages, a failing engine are reasons. Then the real thing when it is given: a scanned PDF (no text layer) named by
#      SOURCE_EXTRACT_REAL_PDF, with its sha256, page and one known passage, matches through the pinned tesseract (skipped without them or tesseract)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); D=$HERE/../programs/source-extract
BUN=${BUN:-bun}
for t in "$BUN" jq; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP: $t not on PATH"; exit 0; }; done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fails=0; ok() { if [ "$2" = 1 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); [ -f "$T/out" ] && head -c 2000 "$T/out"; fi; }
export SOURCE_EXTRACT_CACHE=$T/cache
X() { "$BUN" "$D/cli.mjs" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
F=$T/fx; mkdir -p "$F"
f() { printf 'file://%s' "$F/$1"; }
j() { jq -r "$1" "$T/out"; }

# ---- fixtures
cat >"$F/page.html" <<'EOF'
<html><head><title>Hie Shrine</title><script>var x = "The shrine is in Akasaka";</script></head>
<body><h1>Hie&nbsp;Shrine</h1><p>The shrine is in <b>Akasaka</b>, Minato&#44; Tokyo.</p>
<p>It is a Shinto shrine. A shrine visit is quiet.</p><p>It is a Shinto shrine. Another visit is loud.</p></body></html>
EOF
printf 'line one\nThe   quick brown\nfox jumps.\n' >"$F/plain.txt"
printf '%%PDF-1.4 fixture\nCover page\fLesson 1\nあいうえお are the vowels.\fLesson 2\nかきくけこ\n' >"$F/book.pdf"
{ printf '#!%s\n' "$BASH"; cat <<'EOF'; } >"$T/pdftotext"
# stands in for poppler's pdftotext -enc UTF-8 <file> -: the fixture's text after its first line, pages already split by form feeds
tail -n +2 "$3"
EOF
chmod +x "$T/pdftotext"; export SOURCE_EXTRACT_PDFTOTEXT=$T/pdftotext
jq -n '{entities:{Q702042:{labels:{en:{language:"en",value:"Hie Shrine"},ja:{language:"ja",value:"日枝神社"}},claims:{P31:[{mainsnak:{datavalue:{value:{id:"Q845945"}}}}]}}}}' >"$F/Q702042.json"
printf '3004;IDEOGRAPHIC CLOSING MARK;Lo;0;L;;;;;N;;;;;\n3005;IDEOGRAPHIC ITERATION MARK;Lm;0;L;;;;;N;;;;;\n3042;HIRAGANA LETTER A;Lo;0;L;;;;;N;;;;;\n%s\n%s\n%s\n%s\n%s\n%s\n' \
  '4E00;<CJK Ideograph, First>;Lo;0;L;;;;;N;;;;;' '9FFF;<CJK Ideograph, Last>;Lo;0;L;;;;;N;;;;;' 'AC00;<Hangul Syllable, First>;Lo;0;L;;;;;N;;;;;' \
  'D7A3;<Hangul Syllable, Last>;Lo;0;L;;;;;N;;;;;' 'E000;<Private Use, First>;Co;0;L;;;;;N;;;;;' 'F8FF;<Private Use, Last>;Co;0;L;;;;;N;;;;;' >"$F/UnicodeData.txt"
cat >"$F/registry.xml" <<'EOF'
<registry id="language-subtag"><record><type>language</type><value>ja</value><description>Japanese</description></record>
<record><type>language</type><value>ain</value><description>Ainu (Japan)</description></record></registry>
EOF

# 1. each selector kind
X extract "$(f page.html)" '{"name":"hie-akasaka","find":[{"engine":"text-quote","exact":"The shrine is in Akasaka, Minato, Tokyo."}]}'
ok "text-quote on HTML: tags, entities and the script ignored; matched, with uri, selector, text, fetched_at, sha256" \
  $( [ "$RC" = 0 ] && [ "$(j .matched)" = true ] && [ "$(j .text)" = "The shrine is in Akasaka, Minato, Tokyo." ] && [ "$(j .uri)" = "$(f page.html)" ] \
     && [ "$(j .selector.name)" = hie-akasaka ] && j .fetched_at | grep -Eq '^20[0-9]{2}-' && [ "$(j .sha256)" = "$(shasum -a 256 "$F/page.html" | cut -d' ' -f1)" ] \
     && [ "$(j .media_type)" = text/html ] && [ "$(j .extractor)" = source-extract/1 ] && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"text-quote","exact":"var x"}'
ok "text inside a script is not the page's text: not matched, exit 3" $( [ "$RC" = 3 ] && [ "$(j .matched)" = false ] && [ "$(j .reason)" = "the quote is not in the source" ] && echo 1 || echo 0 )
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"quick brown fox"}'
ok "text-quote on plain text, white space runs as one space" $( [ "$RC" = 0 ] && [ "$(j .text)" = "quick brown fox" ] && echo 1 || echo 0 )
X extract "$(f book.pdf)" '{"engine":"pdf-quote","page":2,"exact":"あいうえお are the vowels."}'
ok "pdf-quote: the quote on its page, position names the page" $( [ "$RC" = 0 ] && [ "$(j .position.page)" = 2 ] && [ "$(j .media_type)" = application/pdf ] && echo 1 || echo 0 )
X extract "$(f book.pdf)" '{"engine":"pdf-quote","page":3,"exact":"あいうえお"}'
ok "pdf-quote: the quote on another page is not a match on this one" $( [ "$RC" = 3 ] && [ "$(j .reason)" = "the quote is not in the source" ] && echo 1 || echo 0 )
X extract "$(f book.pdf)" '{"engine":"text-quote","exact":"Lesson 1"}'
ok "text-quote on a PDF is refused: use pdf-quote with its page" $( [ "$RC" = 3 ] && j .reason | grep -q 'use pdf-quote' && echo 1 || echo 0 )
X extract "$(f Q702042.json)" '{"engine":"property-path","format":"json","path":"/entities/Q702042/labels/ja/value","exact":"日枝神社"}'
ok "property-path json: a Wikidata label by JSON Pointer, equal to exact" $( [ "$RC" = 0 ] && [ "$(j .text)" = 日枝神社 ] && [ "$(j .position.path)" = /entities/Q702042/labels/ja/value ] && echo 1 || echo 0 )
X extract "$(f Q702042.json)" '{"engine":"property-path","format":"json","path":"/entities/Q702042/claims/P31/0/mainsnak/datavalue/value/id"}'
ok "property-path json with no exact: the statement's value is the text" $( [ "$RC" = 0 ] && [ "$(j .text)" = Q845945 ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+3005/name","exact":"IDEOGRAPHIC ITERATION MARK"}'
ok "property-path ucd: a code point's name, with its line" $( [ "$RC" = 0 ] && [ "$(j .position.line)" = 2 ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+3006/name"}'
ok "property-path ucd: a code point with no line is not a match" $( [ "$RC" = 3 ] && [ "$(j .reason)" = "no line for U+3006 in the source" ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+4E03/name","exact":"CJK UNIFIED IDEOGRAPH-4E03"}'
ok "property-path ucd: an ideograph in a First/Last range gets its derived name (NR2)" $( [ "$RC" = 0 ] && [ "$(j .position.rule)" = NR2 ] && [ "$(j .position.range)" = "CJK Ideograph" ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+4E00/name","exact":"CJK UNIFIED IDEOGRAPH-4E00"}'
ok "property-path ucd: the range's own First line is derived too, not <CJK Ideograph, First>" $( [ "$RC" = 0 ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+D4DB/name","exact":"HANGUL SYLLABLE PWILH"}'
ok "property-path ucd: a Hangul syllable's name by NR1 (U+D4DB, PWILH, the standard's example)" $( [ "$RC" = 0 ] && [ "$(j .position.rule)" = NR1 ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+4E03/general_category","exact":"Lo"}'
ok "property-path ucd: another field of a ranged code point is the range line's" $( [ "$RC" = 0 ] && echo 1 || echo 0 )
X extract "$(f UnicodeData.txt)" '{"engine":"property-path","format":"ucd","path":"U+E001/name"}'
ok "property-path ucd: private use has no derived name: not guessed, not a match" $( [ "$RC" = 3 ] && j .reason | grep -q 'whose names this extractor does not derive' && echo 1 || echo 0 )
X extract "$(f registry.xml)" '{"engine":"property-path","format":"iana-xml","path":"record[value=ja]/description","exact":"Japanese"}'
ok "property-path iana-xml: a registry record's field" $( [ "$RC" = 0 ] && [ "$(j .text)" = Japanese ] && echo 1 || echo 0 )

# 2. a moved passage
X extract "$(f page.html)" '{"engine":"text-quote","exact":"Minato, Tokyo.","position":{"start":3}}'
ok "a moved passage: matched where it is now, recorded as moved from its old position" \
  $( [ "$RC" = 0 ] && [ "$(j .moved.from)" = 3 ] && [ "$(j .moved.to)" = "$(j .position.start)" ] && [ "$(j .position.start)" != 3 ] && echo 1 || echo 0 )
start=$(j .position.start); X extract "$(f page.html)" "{\"engine\":\"text-quote\",\"exact\":\"Minato, Tokyo.\",\"position\":{\"start\":$start}}"
ok "the same passage at its recorded position is not moved" $( [ "$RC" = 0 ] && [ "$(j .moved)" = null ] && echo 1 || echo 0 )

# 3. a dead URI
X extract "$(f gone.html)" '{"engine":"text-quote","exact":"x"}'
ok "a dead file: URI: not matched, the reason, no sha256" $( [ "$RC" = 3 ] && j .reason | grep -q '^no file at ' && [ "$(j .sha256)" = null ] && echo 1 || echo 0 )
X extract "http://127.0.0.1:9/page" '{"engine":"text-quote","exact":"x"}'
ok "a dead http: URI (a closed port): not matched, fetch failed" $( [ "$RC" = 3 ] && j .reason | grep -q '^fetch failed' && echo 1 || echo 0 )

# 4. a quote that occurs twice
X extract "$(f page.html)" '{"engine":"text-quote","exact":"It is a Shinto shrine."}'
ok "a quote that occurs twice: ambiguous, not matched" $( [ "$RC" = 3 ] && j .reason | grep -q '^ambiguous: the quote occurs 2 times' && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"text-quote","exact":"It is a Shinto shrine.","suffix":"Another visit"}'
second=$(j .position.start)
ok "a suffix decides: the second one" $( [ "$RC" = 0 ] && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"text-quote","exact":"It is a Shinto shrine.","prefix":"Minato, Tokyo."}'
ok "a prefix decides: the first one, before the second" $( [ "$RC" = 0 ] && [ "$(j .position.start)" -lt "$second" ] && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"text-quote","exact":"It is a Shinto shrine.","prefix":"nowhere"}'
ok "a prefix that fits neither: not matched, and says the quote is there" $( [ "$RC" = 3 ] && j .reason | grep -q 'occurs 2 time(s), but not with this prefix' && echo 1 || echo 0 )

# 5. ORed finds; exact values
X extract "$(f Q702042.json)" '{"find":[{"engine":"property-path","format":"json","path":"/entities/Q702042/labels/fr/value"},{"engine":"property-path","format":"json","path":"/entities/Q702042/labels/en/value"}]}'
ok "ORed finds: the first that matches is the record's (find 1)" $( [ "$RC" = 0 ] && [ "$(j .find)" = 1 ] && [ "$(j .text)" = "Hie Shrine" ] && echo 1 || echo 0 )
X extract "$(f Q702042.json)" '{"engine":"property-path","format":"json","path":"/entities/Q702042/labels/en/value","exact":"Sanno Shrine"}'
ok "a value that is not the exact text: not matched, the value still recorded" $( [ "$RC" = 3 ] && [ "$(j .text)" = "Hie Shrine" ] && j .reason | grep -q 'not the exact text' && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"xpath","exact":"x"}'
ok "an unknown engine is not a match, and names the engines" $( [ "$RC" = 3 ] && j .reason | grep -q 'text-quote, pdf-quote, property-path' && echo 1 || echo 0 )
X extract "$(f page.html)" 'not json'
ok "a selector that is not JSON is a usage error" $( [ "$RC" = 2 ] && echo 1 || echo 0 )

# 6. the cache
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"fox jumps."}'; pinned=$(j .sha256)
mv "$F/plain.txt" "$F/plain.moved"
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"fox jumps."}' --offline
ok "--offline reads the last fetch with the source gone, same sha256" $( [ "$RC" = 0 ] && [ "$(j .sha256)" = "$pinned" ] && echo 1 || echo 0 )
printf 'a different file now\n' >"$F/plain.txt"
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"fox jumps."}'
ok "online, the changed source is fetched again: not matched" $( [ "$RC" = 3 ] && [ "$(j .sha256)" != "$pinned" ] && echo 1 || echo 0 )
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"fox jumps."}' --sha256 "$pinned"
ok "a pinned sha256 reads exactly those bytes from the cache: matched" $( [ "$RC" = 0 ] && [ "$(j .sha256)" = "$pinned" ] && echo 1 || echo 0 )
X extract "$(f never.txt)" '{"engine":"text-quote","exact":"x"}' --offline
ok "--offline with nothing cached: not matched, says so" $( [ "$RC" = 3 ] && [ "$(j .reason)" = "offline: this uri is not in the cache" ] && echo 1 || echo 0 )
X extract "$(f plain.txt)" '{"engine":"text-quote","exact":"x"}' --offline --sha256 "$(printf '%064d' 0)"
ok "--offline with a pinned sha256 not in the cache: not matched, says so" $( [ "$RC" = 3 ] && j .reason | grep -q 'pinned bytes .* are not in the cache' && echo 1 || echo 0 )
[ "$(ls "$T/cache/blobs" | wc -l | tr -d ' ')" -ge 5 ] && for b in "$T/cache/blobs"/*; do [ "$(shasum -a 256 "$b" | cut -d' ' -f1)" = "$(basename "$b")" ] || echo bad; done >"$T/blobs"
ok "every cached blob is named by its own sha256" $( [ -f "$T/blobs" ] && [ ! -s "$T/blobs" ] && echo 1 || echo 0 )

# 7. verify
jq -n --arg h "$(f page.html)" --arg u "$(f UnicodeData.txt)" --arg g "$(f gone.html)" '{claims:[
  {id:"c1", uri:$h, selector:{engine:"text-quote", exact:"Minato, Tokyo."}, verified:true},
  {id:"c2", uri:$u, selector:{engine:"property-path", format:"ucd", path:"U+3042/name", exact:"HIRAGANA LETTER A"}, verified:false},
  {id:"c3", uri:$h, selector:{engine:"text-quote", exact:"It is a Shinto shrine."}},
  {id:"c4", uri:$g, selector:{engine:"text-quote", exact:"x"}},
  {id:"c5", selector:{engine:"text-quote", exact:"x"}},
  {id:"c6", uri:$h}]}' >"$T/claims.json"
X verify "$T/claims.json"
ok "verify: matches are verified (c1, c2), the rest false with a reason; exit 0 when no claim said verified wrongly" \
  $( [ "$RC" = 0 ] && [ "$(j '[.claims[] | select(.verified) | .id] | join(",")')" = c1,c2 ] && [ "$(j '.summary.not_verified')" = 4 ] \
     && j '.claims[] | select(.id=="c3") | .reason' | grep -q '^ambiguous' && j '.claims[] | select(.id=="c4") | .reason' | grep -q '^no file at' \
     && [ "$(j '.claims[] | select(.id=="c5") | .reason')" = "the claim has no uri" ] && [ "$(j '.claims[] | select(.id=="c6") | .reason')" = "the claim has no selector" ] \
     && [ "$(j '.claims[] | select(.id=="c1") | .record.text')" = "Minato, Tokyo." ] && echo 1 || echo 0 )
jq '.claims[2].verified = true | .claims[3].verified = true' "$T/claims.json" >"$T/claims2.json"
X verify "$T/claims2.json" --out "$T/verified.json"
ok "verify: claims saying verified without a matching record exit 3, are named, and come out verified false" \
  $( [ "$RC" = 3 ] && grep -q '2 said verified without a matching record: c3, c4' "$T/err" && [ "$(jq -r '.summary.said_verified_without_a_match | join(",")' "$T/verified.json")" = c3,c4 ] \
     && [ "$(jq -r '[.claims[] | select(.id=="c3" or .id=="c4") | .verified] | unique | join(",")' "$T/verified.json")" = false ] && echo 1 || echo 0 )
jq -n --arg u "$(f counted.txt)" '[range(3) | {id: "n\(.)", uri: $u, selector: {engine: "text-quote", exact: "fox"}}]' >"$T/same-uri.json"
printf 'the fox\n' >"$F/counted.txt"; X verify "$T/same-uri.json"
ok "verify reads a uri once a run: three claims at one uri, one cached fetch, all verified" \
  $( [ "$RC" = 0 ] && [ "$(j .summary.verified)" = 3 ] && [ "$(j '[.claims[].record.fetched_at] | unique | length')" = 1 ] && echo 1 || echo 0 )
X verify "$T/claims.json" --offline
ok "verify --offline from the cache alone gives the same verdicts" $( [ "$RC" = 0 ] && [ "$(j '[.claims[] | select(.verified) | .id] | join(",")')" = c1,c2 ] && echo 1 || echo 0 )

# 8. charsets: a page is decoded by the charset its HTTP header names, else its <meta>, else UTF-8, before NFC and the white space rule;
#    the record names the charset, and the cache keeps the header's so --offline decodes the same bytes the same way.
#    文化庁告示 as Shift_JIS, EUC-JP and ISO-2022-JP bytes (iconv), so no fixture is UTF-8.
SJ='\x95\xb6\x89\xbb\x92\xa1\x8d\x90\x8e\xa6'; EJ='\xca\xb8\xb2\xbd\xc4\xa3\xb9\xf0\xbc\xa8'; JJ='\x1b\x24\x42\x4a\x38\x32\x3d\x44\x23\x39\x70\x3c\x28\x1b\x28\x42'
printf "<html><head><meta charset=\"Shift_JIS\"><title>t</title></head><body><p>${SJ} No. 1937</p></body></html>" >"$F/sjis.html"
printf "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=EUC-JP\"></head><body><p>${EJ} No. 1954</p></body></html>" >"$F/euc.html"
printf "<html><head><meta charset='iso-2022-jp'></head><body><p>${JJ} No. 2025</p></body></html>" >"$F/jis.html"
printf "<html><head><meta charset=\"utf-8\"></head><body><p>${SJ} No. 1937</p></body></html>" >"$F/header-sjis.html"
X extract "$(f sjis.html)" '{"engine":"text-quote","exact":"文化庁告示 No. 1937"}'
ok "Shift_JIS by <meta charset>: decoded, matched, the record names shift_jis" $( [ "$RC" = 0 ] && [ "$(j .charset)" = shift_jis ] && echo 1 || echo 0 )
X extract "$(f euc.html)" '{"engine":"text-quote","exact":"文化庁告示 No. 1954"}'
ok "EUC-JP by <meta http-equiv content-type>: decoded, matched, euc-jp" $( [ "$RC" = 0 ] && [ "$(j .charset)" = euc-jp ] && echo 1 || echo 0 )
X extract "$(f jis.html)" '{"engine":"text-quote","exact":"文化庁告示 No. 2025"}'
ok "ISO-2022-JP by <meta charset='...'>: decoded, matched, iso-2022-jp" $( [ "$RC" = 0 ] && [ "$(j .charset)" = iso-2022-jp ] && echo 1 || echo 0 )
X extract "$(f page.html)" '{"engine":"text-quote","exact":"Minato, Tokyo."}'
ok "no charset named: UTF-8, and the record says so" $( [ "$RC" = 0 ] && [ "$(j .charset)" = utf-8 ] && echo 1 || echo 0 )
FX=$F/header-sjis.html "$BUN" -e 'const s = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response(require("fs").readFileSync(process.env.FX), { headers: { "content-type": "text/html; charset=Shift_JIS" } }) }); console.log(s.port);' >"$T/port" 2>/dev/null &
SRV=$!; for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done; HU="http://127.0.0.1:$(head -1 "$T/port")/notice"
X extract "$HU" '{"engine":"text-quote","exact":"文化庁告示 No. 1937"}'
ok "the HTTP header's charset wins over a <meta> that says otherwise: Shift_JIS, matched" $( [ "$RC" = 0 ] && [ "$(j .charset)" = shift_jis ] && echo 1 || echo 0 )
kill "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null
X extract "$HU" '{"engine":"text-quote","exact":"文化庁告示 No. 1937"}' --offline
ok "--offline with the server gone decodes by the cached header charset: matched, shift_jis" $( [ "$RC" = 0 ] && [ "$(j .charset)" = shift_jis ] && echo 1 || echo 0 )
X extract "$(f sjis.html)" '{"engine":"text-quote","exact":"文化庁告示 No. 1937"}' --sha256 "$(shasum -a 256 "$F/sjis.html" | cut -d' ' -f1)"
ok "a pinned sha256 decodes by the same charset" $( [ "$RC" = 0 ] && [ "$(j .charset)" = shift_jis ] && echo 1 || echo 0 )

# 9. an OCR text layer. scan.pdf's born-digital layer is empty (pdftotext-scan gives only the page breaks); its "page images" are its pages' text, so the
#    fake tesseract reads them back. Every engine call is counted, to see the cache work.
printf '%%PDF-1.4 scan\nCover\fTanaka-san wa nihonjin desu.\nSumisu-san wa sensee desu.\fLast page\n' >"$F/scan.pdf"
{ printf '#!%s\n' "$BASH"; cat <<'EOF'; } >"$T/pdftotext-scan"
# a scanned PDF: no text layer, only the page breaks
tail -n +2 "$3" | tr -cd '\f'
EOF
{ printf '#!%s\n' "$BASH"; cat <<'EOF'; } >"$T/pdftoppm"
# stands in for pdftoppm -f N -l N -r DPI -gray -png -singlefile <pdf> <prefix>: writes <prefix>.png holding page N's text
while [ "$#" -gt 2 ]; do case "$1" in -f) n=$2; shift 2 ;; -l|-r) shift 2 ;; *) shift ;; esac; done
echo "pdftoppm $n" >>"${CALLS:?}"
tail -n +2 "$1" | awk -v RS='\f' -v n="$n" 'NR == n { printf "%s", $0 }' >"$2.png"
EOF
{ printf '#!%s\n' "$BASH"; cat <<'EOF'; } >"$T/tesseract"
# stands in for tesseract: --version, or <image> stdout -l LANGS --psm N, printing the "image"
if [ "$1" = --version ]; then printf 'tesseract 9.9.9-fake\n leptonica-0\n'; exit 0; fi
case "$*" in *"-l xxx"*) echo "Failed loading language 'xxx'" >&2; exit 1 ;; esac
echo "tesseract $*" >>"${CALLS:?}"
cat "$1"
EOF
chmod +x "$T/pdftotext-scan" "$T/pdftoppm" "$T/tesseract"
export CALLS=$T/ocr-calls; : >"$CALLS"
OCRENV=(env SOURCE_EXTRACT_PDFTOTEXT="$T/pdftotext-scan" SOURCE_EXTRACT_TESSERACT="$T/tesseract" SOURCE_EXTRACT_PDFTOPPM="$T/pdftoppm" SOURCE_EXTRACT_OCR_LANGS=jpn+eng)
XO() { "${OCRENV[@]}" "$BUN" "$D/cli.mjs" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"exact":"Tanaka-san wa nihonjin desu."}'
ok "a scan's born-digital layer has no quote: not matched, and the record says text_layer pdf" \
  $( [ "$RC" = 3 ] && [ "$(j .text_layer)" = pdf ] && [ "$(j .reason)" = "the quote is not in the source" ] && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","exact":"Tanaka-san wa nihonjin desu."}'
ok "text_layer ocr: matched from the OCR text; the record names the layer, engine, version, languages, dpi, psm" \
  $( [ "$RC" = 0 ] && [ "$(j .text)" = "Tanaka-san wa nihonjin desu." ] && [ "$(j .text_layer)" = ocr ] && [ "$(j .position.page)" = 2 ] \
     && [ "$(j '.ocr | [.engine, .version, .langs, .dpi, .psm] | map(tostring) | join(" ")')" = "tesseract 9.9.9-fake jpn+eng 300 3" ] && echo 1 || echo 0 )
grep -q "^pdftoppm 2$" "$CALLS" && grep -q -- "-l jpn+eng --psm 3" "$CALLS" && n1=$(grep -c . "$CALLS")
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","exact":"Sumisu-san wa sensee desu."}'
ok "the OCR text is cached by the PDF's sha256: a second quote on the page runs no engine, and the cache file is under ocr/<sha256>/" \
  $( [ "$RC" = 0 ] && [ -n "${n1:-}" ] && [ "$(grep -c . "$CALLS")" = "$n1" ] && [ -d "$T/cache/ocr/$(j .sha256)" ] \
     && [ "$(ls "$T/cache/ocr/$(j .sha256)" | grep -c '^p2-.*\.txt$')" = 1 ] && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","langs":"eng","exact":"Sumisu-san wa sensee desu."}'
ok "other languages are another OCR text: the engine runs again, the record says eng" \
  $( [ "$RC" = 0 ] && [ "$(j .ocr.langs)" = eng ] && [ "$(grep -c . "$CALLS")" -gt "$n1" ] && echo 1 || echo 0 )
env SOURCE_EXTRACT_PDFTOTEXT="$T/pdftotext-scan" SOURCE_EXTRACT_TESSERACT="$T/tesseract" SOURCE_EXTRACT_PDFTOPPM="$T/pdftoppm" SOURCE_EXTRACT_OCR_LANGS= \
  "$BUN" "$D/cli.mjs" extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","exact":"Sumisu-san wa sensee desu."}' >"$T/out" 2>"$T/err"; RC=$?
ok "with no SOURCE_EXTRACT_OCR_LANGS and no langs in the selector, OCR reads in eng" $( [ "$RC" = 0 ] && [ "$(j .ocr.langs)" = eng ] && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":9,"text_layer":"ocr","exact":"x"}'
ok "an OCR page past the end: not matched, says how many pages" $( [ "$RC" = 3 ] && [ "$(j .reason)" = "the PDF has 3 pages, not 9" ] && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"vision","exact":"x"}'
ok "an unknown text layer: not matched, says which layers there are" $( [ "$RC" = 3 ] && [ "$(j .reason)" = 'unknown text_layer "vision" (pdf, ocr)' ] && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","langs":"jpn; rm","exact":"x"}'
ok "languages that are not tesseract language names: not matched, says so" $( [ "$RC" = 3 ] && j .reason | grep -q '^langs must be' && echo 1 || echo 0 )
XO extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","langs":"xxx","exact":"x"}'
ok "a failing engine: not matched, the reason quotes it" $( [ "$RC" = 3 ] && j .reason | grep -q "^tesseract failed: Failed loading language 'xxx'" && echo 1 || echo 0 )
SOURCE_EXTRACT_TESSERACT=$T/none "$BUN" "$D/cli.mjs" extract "$(f scan.pdf)" '{"engine":"pdf-quote","page":2,"text_layer":"ocr","exact":"x"}' >"$T/out" 2>"$T/err"; RC=$?
ok "no tesseract: not matched, says the engine is missing" $( [ "$RC" = 3 ] && j .reason | grep -q '^tesseract failed' && echo 1 || echo 0 )
jq -n --arg s "$(f scan.pdf)" --arg b "$(f book.pdf)" '{claims:[
  {id:"o1", uri:$s, selector:{engine:"pdf-quote", page:2, text_layer:"ocr", exact:"Tanaka-san wa nihonjin desu."}},
  {id:"o2", uri:$b, selector:{engine:"pdf-quote", page:2, exact:"あいうえお are the vowels."}}]}' >"$T/ocr-claims.json"
env SOURCE_EXTRACT_TESSERACT="$T/tesseract" SOURCE_EXTRACT_PDFTOPPM="$T/pdftoppm" "$BUN" "$D/cli.mjs" verify "$T/ocr-claims.json" >"$T/out" 2>"$T/err"; RC=$?
ok "verify: an OCR match says \"matched OCR text layer, tesseract 9.9.9-fake\"; a born-digital match says pdftotext; both verified" \
  $( [ "$RC" = 0 ] && [ "$(j .summary.verified)" = 2 ] && [ "$(j '.claims[] | select(.id=="o1") | .verified_reason')" = "matched OCR text layer, tesseract 9.9.9-fake" ] \
     && [ "$(j '.claims[] | select(.id=="o2") | .verified_reason')" = "matched PDF text layer, pdftotext" ] && echo 1 || echo 0 )

# the real thing, when a machine names one: a scanned PDF (no text layer) through the pinned tesseract, matching one short known passage. The
# PDF, its sha256, the page, the passage and the tesseract language come from the environment, so no file or text of anyone's is named here.
REAL_PDF=${SOURCE_EXTRACT_REAL_PDF:-}; REAL_SHA=${SOURCE_EXTRACT_REAL_PDF_SHA256:-}; REAL_PAGE=${SOURCE_EXTRACT_REAL_PDF_PAGE:-}
REAL_EXACT=${SOURCE_EXTRACT_REAL_PDF_EXACT:-}; REAL_LANG=${SOURCE_EXTRACT_REAL_PDF_LANG:-eng}
RT=${SOURCE_EXTRACT_REAL_TESSERACT:-$(command -v tesseract || true)}; RP=${SOURCE_EXTRACT_REAL_PDFTOPPM:-$(command -v pdftoppm || true)}
RX=${SOURCE_EXTRACT_REAL_PDFTOTEXT:-$(command -v pdftotext || true)}
if [ -n "$REAL_PDF" ] && [ -f "$REAL_PDF" ] && [ -n "$REAL_SHA" ] && [ -n "$REAL_PAGE" ] && [ -n "$REAL_EXACT" ] \
   && [ -n "$RT" ] && [ -n "$RP" ] && [ -n "$RX" ] && "$RT" --list-langs 2>/dev/null | grep -qx "$REAL_LANG"; then
  SEL=$(jq -nc --argjson p "$REAL_PAGE" --arg e "$REAL_EXACT" '{engine:"pdf-quote", page:$p, text_layer:"ocr", exact:$e}')
  env SOURCE_EXTRACT_CACHE="$T/real-cache" SOURCE_EXTRACT_TESSERACT="$RT" SOURCE_EXTRACT_PDFTOPPM="$RP" SOURCE_EXTRACT_PDFTOTEXT="$RX" \
    "$BUN" "$D/cli.mjs" extract "file://$REAL_PDF" "$SEL" --sha256 "$REAL_SHA" >"$T/out" 2>"$T/err"; RC=$?
  ok "a real scanned PDF through tesseract: the known passage matches, from the OCR text layer of those exact bytes" \
    $( [ "$RC" = 0 ] && [ "$(j .text_layer)" = ocr ] && [ "$(j .ocr.engine)" = tesseract ] && [ "$(j .sha256)" = "$REAL_SHA" ] && echo 1 || echo 0 )
  : >"$T/out"
else echo "SKIP a real scanned PDF through tesseract: set SOURCE_EXTRACT_REAL_PDF, _SHA256, _PAGE and _EXACT (and _LANG), with tesseract, pdftoppm and pdftotext"; fi

[ "$fails" = 0 ] && echo "source-extract: all ok" || { echo "source-extract: $fails failed"; exit 1; }
