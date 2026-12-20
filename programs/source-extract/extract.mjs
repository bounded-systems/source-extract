// source-extract: fetch an original source by its URI, apply a selector, and say what it found there.
//
// A selector has the shape of cake's named selectors (bdelanghe/cake docs/selectors.md): an object whose `find`s are ORed, each naming its
// `engine`. cake's engines select lines of a repository; these select a passage of a fetched source, and each maps onto a W3C Web Annotation
// selector (https://www.w3.org/TR/annotation-model/#selectors):
//   text-quote     TextQuoteSelector: { exact, prefix?, suffix? } over the source's text (HTML: its visible text). An optional `position: { start }`
//                  (a TextPositionSelector hint) is where the quote was last seen: a match elsewhere is still a match, recorded as moved.
//   pdf-quote      FragmentSelector page=N (RFC 8118) refined by a TextQuoteSelector: { page, exact, prefix?, suffix? } over that page's text.
//                  `text_layer` says which text: "pdf" (the default) is the PDF's own, born-digital text layer (pdftotext); "ocr" is an OCR text
//                  layer of the page's scan: pdftoppm renders the page (300 dpi, gray) and tesseract reads it (--psm 3) in `langs` (default
//                  $SOURCE_EXTRACT_OCR_LANGS, else "eng"). OCR text is cached by the PDF's sha256, the page and the engine's settings and version
//                  (<cache>/ocr/<sha256>/p<page>-<key>.txt), and its record says so: text_layer "ocr" and ocr { engine, version, langs, dpi, psm },
//                  so a quote checked against OCR never looks like one checked against a born-digital text layer.
//   property-path  a path into a structured source, with an optional `exact` the value must equal:
//                    format "json"  path is a JSON Pointer (RFC 6901): a Wikidata entity's labels/en/value, an Open Library record's title,
//                                   a JSON-LD context's term;
//                    format "ucd"   path is "<code point>/<field>" in a UnicodeData.txt-shaped file, e.g. "U+3005/name";
//                    format "iana-xml"  path is "record[<child>=<value>]/<child>" in an IANA registry's XML, e.g. "record[value=ja]/description".
// A quote is compared after Unicode NFC and with every run of white space as one space, on both sides. A quote found more than once, after its
// prefix and suffix are applied, is ambiguous, and not a match: the selector must say which.
//
// The record of one extraction: { uri, selector, find, text, matched, reason?, position?, moved?, charset? (text-quote), page?, text_layer?, ocr? (pdf-quote),
// fetched_at, sha256, media_type, extractor }.
// `matched` is true only when the selector found its passage in the bytes whose sha256 is given; `text` is what it found.
//
// Bytes are cached by their sha256 (<cache>/blobs/<sha256>), and each URI's latest fetch is noted (<cache>/uris/<sha256 of the uri>.json), so a
// build can be re-run offline: --offline reads only the cache, and a selector or claim that pins `sha256` reads exactly those bytes.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync, renameSync, rmSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export const EXTRACTOR = "source-extract/1";
const ENGINES = ["text-quote", "pdf-quote", "property-path"];

const sha256 = (b) => createHash("sha256").update(b).digest("hex");

// ---- the cache
export function cacheAt(dir) {
  mkdirSync(join(dir, "blobs"), { recursive: true });
  mkdirSync(join(dir, "uris"), { recursive: true });
  const put = (path, data) => { const tmp = `${path}.${process.pid}.tmp`; writeFileSync(tmp, data); renameSync(tmp, path); };
  return {
    blobPath: (sha) => join(dir, "blobs", sha),
    ocrText(sha, name) { const p = join(dir, "ocr", sha, name); return existsSync(p) ? readFileSync(p, "utf8") : null; },
    keepOcr(sha, name, text) { mkdirSync(join(dir, "ocr", sha), { recursive: true }); put(join(dir, "ocr", sha, name), text); },
    tmpDir: () => mkdtempSync(join(dir, "tmp-")),
    blob(sha) { const p = join(dir, "blobs", sha); return existsSync(p) ? readFileSync(p) : null; },
    note(uri) { const p = join(dir, "uris", `${sha256(uri)}.json`); return existsSync(p) ? JSON.parse(readFileSync(p, "utf8")) : null; },
    keep(uri, bytes, meta) {
      const sha = sha256(bytes);
      if (!existsSync(join(dir, "blobs", sha))) put(join(dir, "blobs", sha), bytes);
      put(join(dir, "uris", `${sha256(uri)}.json`), JSON.stringify({ uri, sha256: sha, ...meta }) + "\n");
      return sha;
    },
  };
}

// ---- fetching: file: and http(s): URIs; anything else is refused
function mediaTypeOf(uri, bytes, header) {
  if (header) return header.split(";")[0].trim().toLowerCase();
  if (bytes.subarray(0, 5).toString("latin1") === "%PDF-") return "application/pdf";
  const ext = (uri.split(/[?#]/)[0].match(/\.([A-Za-z0-9]+)$/) || [])[1]?.toLowerCase();
  return { html: "text/html", htm: "text/html", json: "application/json", jsonld: "application/ld+json", xml: "application/xml", pdf: "application/pdf" }[ext]
    || "text/plain";
}

// The charset parameter of a Content-Type header, if it names one.
function charsetOf(header) {
  const m = /;\s*charset\s*=\s*"?([^";\s]+)/i.exec(header || "");
  return m ? m[1].toLowerCase() : undefined;
}

async function fetchBytes(uri) {
  const u = new URL(uri);
  if (u.protocol === "file:") {
    const p = fileURLToPath(u);
    if (!existsSync(p)) return { error: `no file at ${p}` };
    const bytes = readFileSync(p);
    return { bytes, media_type: mediaTypeOf(uri, bytes) };
  }
  if (u.protocol !== "http:" && u.protocol !== "https:") return { error: `unsupported scheme ${u.protocol}` };
  let res;
  try { res = await fetch(uri, { redirect: "follow", headers: { "user-agent": `${EXTRACTOR} (source verification)`, accept: "*/*" } }); }
  catch (e) { return { error: `fetch failed: ${e.cause?.code || e.message}` }; }
  if (!res.ok) return { error: `fetch failed: HTTP ${res.status}` };
  const bytes = Buffer.from(await res.arrayBuffer());
  const ct = res.headers.get("content-type");
  return { bytes, media_type: mediaTypeOf(uri, bytes, ct), charset: charsetOf(ct), final_uri: res.url !== uri ? res.url : undefined };
}

// The bytes a selector runs on: a pinned sha256 from the cache, else (online) a fresh fetch, else (offline) the URI's last cached fetch.
async function source(uri, { cache, offline, pin }) {
  if (pin) {
    const b = cache.blob(pin);
    if (b) {
      const n = cache.note(uri), same = n?.sha256 === pin;
      return { bytes: b, sha256: pin, media_type: same ? n.media_type : mediaTypeOf(uri, b), charset: same ? n.charset : undefined, fetched_at: same ? n.fetched_at : null };
    }
    if (offline) return { error: `offline: the pinned bytes ${pin} are not in the cache` };
  }
  if (offline) {
    const n = cache.note(uri);
    if (!n) return { error: "offline: this uri is not in the cache" };
    const b = cache.blob(n.sha256);
    if (!b) return { error: `offline: the cache notes ${n.sha256} for this uri but does not hold it` };
    return { bytes: b, sha256: n.sha256, media_type: n.media_type, charset: n.charset, fetched_at: n.fetched_at };
  }
  const got = await fetchBytes(uri);
  if (got.error) return got;
  const fetched_at = new Date().toISOString();
  const sha = cache.keep(uri, got.bytes, { media_type: got.media_type, ...(got.charset ? { charset: got.charset } : {}), fetched_at, ...(got.final_uri ? { final_uri: got.final_uri } : {}) });
  const out = { bytes: got.bytes, sha256: sha, media_type: got.media_type, charset: got.charset, fetched_at };
  return pin && sha !== pin ? { ...out, changed_from: pin } : out;
}

// ---- decoding: a byte order mark, else the HTTP header's charset (kept in the cache note, so offline and pinned reads agree), else what the
// document says of itself (<meta charset>, <meta http-equiv content-type>, <?xml encoding?>), else UTF-8. Labels are WHATWG's (TextDecoder):
// shift_jis also answers to x-sjis, windows-31j and ms932; euc-jp; iso-2022-jp. An unknown label is passed over, not guessed.
function decoderFor(label) {
  try { return new TextDecoder(String(label).trim().toLowerCase()); } catch { return null; }
}

function declaredCharset(bytes, media_type) {
  const head = bytes.subarray(0, 4096).toString("latin1");
  if (/html/.test(media_type)) {
    const m = /<meta\b[^>]*?\bcharset\s*=\s*["']?\s*([A-Za-z0-9._:+-]+)/i.exec(head);
    // a page cannot declare itself UTF-16 in ASCII bytes; HTML treats that declaration as UTF-8
    return m ? (/^utf-16/i.test(m[1]) ? "utf-8" : m[1]) : undefined;
  }
  if (/xml/.test(media_type)) return (/^\s*<\?xml\b[^>]*?\bencoding\s*=\s*["']([A-Za-z0-9._:+-]+)["']/.exec(head) || [])[1];
  return undefined;
}

export function decodeText(bytes, media_type, headerCharset) {
  const bom = bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf ? "utf-8"
    : bytes[0] === 0xff && bytes[1] === 0xfe ? "utf-16le" : bytes[0] === 0xfe && bytes[1] === 0xff ? "utf-16be" : undefined;
  for (const label of [bom, headerCharset, declaredCharset(bytes, media_type), "utf-8"]) {
    const d = label && decoderFor(label);
    if (d) return { text: d.decode(bytes), charset: d.encoding };
  }
}

// ---- text
const ENT = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
export function htmlText(html) {
  return html
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<(script|style|noscript|template)\b[\s\S]*?<\/\1\s*>/gi, " ")
    // a block element's tag separates words; an inline one (b, i, a, span, ruby...) does not: "in <b>Akasaka</b>," is "in Akasaka,"
    .replace(/<\/?(?:address|article|aside|blockquote|body|br|dd|div|dl|dt|figcaption|figure|footer|form|h[1-6]|head|header|hr|html|li|main|nav|ol|option|p|pre|section|table|tbody|td|tfoot|th|thead|title|tr|ul)\b[^>]*>/gi, " ")
    .replace(/<[^>]*>/g, "")
    .replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z]+);/gi, (m, e) => {
      if (e[0] === "#") { const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10); return Number.isFinite(n) ? String.fromCodePoint(n) : m; }
      return ENT[e.toLowerCase()] ?? m;
    });
}
export const norm = (s) => String(s).normalize("NFC").replace(/\s+/gu, " ").trim();

// Every place `exact` occurs in `text` whose preceding text ends with `prefix` and following text starts with `suffix` (all normalized).
function quoteMatches(text, { exact, prefix, suffix }) {
  const q = norm(exact), p = prefix ? norm(prefix) : "", s = suffix ? norm(suffix) : "";
  const out = [];
  if (!q) return out;
  for (let i = text.indexOf(q); i !== -1; i = text.indexOf(q, i + 1)) {
    const before = text.slice(0, i).trimEnd(), after = text.slice(i + q.length).trimStart();
    if (p && !before.endsWith(p)) continue;
    if (s && !after.startsWith(s)) continue;
    out.push({ start: i, end: i + q.length });
  }
  return out;
}

function quoteResult(text, find, extra = {}) {
  if (typeof find.exact !== "string" || !find.exact.trim()) return { matched: false, reason: "the selector has no exact quote" };
  const hits = quoteMatches(text, find);
  if (hits.length === 0) {
    const anywhere = quoteMatches(text, { exact: find.exact }).length;
    return { matched: false, reason: anywhere ? `the quote occurs ${anywhere} time(s), but not with this prefix and suffix` : "the quote is not in the source" };
  }
  if (hits.length > 1) return { matched: false, reason: `ambiguous: the quote occurs ${hits.length} times with this prefix and suffix; give a longer prefix or suffix` };
  const h = hits[0];
  const r = { matched: true, text: text.slice(h.start, h.end), position: { ...extra, start: h.start, end: h.end } };
  if (find.position && Number.isInteger(find.position.start) && find.position.start !== h.start) r.moved = { from: find.position.start, to: h.start };
  return r;
}

// ---- structured sources
function jsonPointer(doc, ptr) {
  if (ptr === "" || ptr === "/") return { value: doc };
  if (!ptr.startsWith("/")) return { error: `not a JSON Pointer: ${ptr}` };
  let v = doc;
  for (const raw of ptr.slice(1).split("/")) {
    const k = raw.replace(/~1/g, "/").replace(/~0/g, "~");
    if (v === null || typeof v !== "object" || !(k in v)) return { error: `no ${ptr} in the source (stopped at ${JSON.stringify(k)})` };
    v = v[k];
  }
  return { value: v };
}

// UnicodeData.txt: 15 semicolon-separated fields a line (https://www.unicode.org/reports/tr44/#UnicodeData.txt)
const UCD_FIELDS = ["code_point", "name", "general_category", "canonical_combining_class", "bidi_class", "decomposition", "numeric_6", "numeric_7",
  "numeric_8", "bidi_mirrored", "unicode_1_name", "iso_comment", "simple_uppercase", "simple_lowercase", "simple_titlecase"];
// Ranges: UnicodeData.txt gives some blocks as two lines, "<X, First>" and "<X, Last>", and the names in them are derived, not listed
// (The Unicode Standard, 4.8 Name, rules NR1 and NR2): Hangul syllables by NR1, the ideograph ranges below by NR2, as prefix + code point.
// A range whose rule is not here (surrogates and private use have no name) is not guessed: the path does not resolve.
const NR2 = [[/^CJK Ideograph/, "CJK UNIFIED IDEOGRAPH-"], [/^Tangut Ideograph/, "TANGUT IDEOGRAPH-"]];
const JAMO_L = ["G", "GG", "N", "D", "DD", "R", "M", "B", "BB", "S", "SS", "", "J", "JJ", "C", "K", "T", "P", "H"];
const JAMO_V = ["A", "AE", "YA", "YAE", "EO", "E", "YEO", "YE", "O", "WA", "WAE", "OE", "YO", "U", "WEO", "WE", "WI", "YU", "EU", "YI", "I"];
const JAMO_T = ["", "G", "GG", "GS", "N", "NJ", "NH", "D", "L", "LG", "LM", "LB", "LS", "LT", "LP", "LH", "M", "B", "BS", "S", "SS", "NG", "J", "C", "K", "T", "P", "H"];
function derivedName(range, cp) {
  const hex = cp.toString(16).toUpperCase().padStart(4, "0");
  if (/^Hangul Syllable/.test(range)) {   // NR1
    const s = cp - 0xac00, l = Math.floor(s / 588), v = Math.floor((s % 588) / 28), t = s % 28;
    return { value: `HANGUL SYLLABLE ${JAMO_L[l]}${JAMO_V[v]}${JAMO_T[t]}`, rule: "NR1" };
  }
  for (const [re, prefix] of NR2) if (re.test(range)) return { value: prefix + hex, rule: "NR2" };
  return { error: `U+${hex} is in the range ${range}, whose names this extractor does not derive` };
}
function ucdPath(text, path) {
  const m = /^U\+([0-9A-Fa-f]{4,6})\/([a-z_0-9]+)$/.exec(path);
  if (!m) return { error: `not a UCD path (U+XXXX/<field>): ${path}` };
  const field = UCD_FIELDS.indexOf(m[2]);
  if (field < 0) return { error: `no UCD field ${m[2]}` };
  const want = parseInt(m[1], 16), cp = m[1].toUpperCase().replace(/^0+(?=[0-9A-F]{4})/, "");
  const lines = text.split("\n");
  let first = null;
  for (let i = 0; i < lines.length; i++) {
    const f = lines[i].split(";");
    if (f.length < 15) continue;
    const at = parseInt(f[0], 16), range = /^<(.+), (First|Last)>$/.exec(f[1]);
    if (range && range[2] === "First") { first = { at, line: i + 1, name: range[1] }; continue; }
    if (range && range[2] === "Last" && first && first.name === range[1] && want >= first.at && want <= at) {
      if (field !== 1) return { value: f[field], line: first.line, range: range[1] };
      const d = derivedName(range[1], want);
      return d.error ? d : { value: d.value, line: first.line, range: range[1], rule: d.rule };
    }
    if (f[0] === cp) return { value: f[field], line: i + 1 };
  }
  return { error: `no line for U+${cp} in the source` };
}

function ianaXmlPath(text, path) {
  const m = /^record\[([A-Za-z0-9_-]+)=([^\]]+)\]\/([A-Za-z0-9_-]+)$/.exec(path);
  if (!m) return { error: `not a registry path (record[<child>=<value>]/<child>): ${path}` };
  const [, key, want, field] = m;
  const child = (rec, name) => { const c = new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`).exec(rec); return c ? htmlText(c[1]) : null; };
  const recs = [...text.matchAll(/<record\b[^>]*>([\s\S]*?)<\/record>/g)].map((r) => r[1]).filter((r) => norm(child(r, key) ?? "") === norm(want));
  if (recs.length === 0) return { error: `no record with ${key}=${want}` };
  if (recs.length > 1) return { error: `ambiguous: ${recs.length} records with ${key}=${want}` };
  const v = child(recs[0], field);
  return v === null ? { error: `the record with ${key}=${want} has no ${field}` } : { value: v };
}

function propertyResult(bytes, find) {
  const fmt = find.format, path = find.path;
  if (typeof path !== "string") return { matched: false, reason: "the selector has no path" };
  let got;
  if (fmt === "json") {
    let doc;
    try { doc = JSON.parse(bytes.toString("utf8")); } catch { return { matched: false, reason: "the source is not JSON" }; }
    got = jsonPointer(doc, path);
  } else if (fmt === "ucd") got = ucdPath(bytes.toString("utf8"), path);
  else if (fmt === "iana-xml") got = ianaXmlPath(bytes.toString("utf8"), path);
  else return { matched: false, reason: `unknown property-path format ${JSON.stringify(fmt)} (json, ucd, iana-xml)` };
  if (got.error) return { matched: false, reason: got.error };
  const text = typeof got.value === "string" ? got.value : JSON.stringify(got.value);
  const r = { text, position: { path, ...(got.line ? { line: got.line } : {}), ...(got.range ? { range: got.range } : {}), ...(got.rule ? { rule: got.rule } : {}) } };
  if (find.exact !== undefined && norm(find.exact) !== norm(text)) return { ...r, matched: false, reason: "the value at this path is not the exact text" };
  return { ...r, matched: true };
}

// ---- pdf: one page's text from pdftotext (poppler), pages split on form feeds
function pdfPages(path, tool) {
  const out = execFileSync(tool, ["-enc", "UTF-8", path, "-"], { maxBuffer: 1 << 28 });
  return out.toString("utf8").split("\f");
}

// ---- an OCR text layer: pdftoppm renders the page, tesseract reads it. The settings are fixed but for langs, and every one is in the record.
const TEXT_LAYERS = ["pdf", "ocr"];
const OCR = { engine: "tesseract", dpi: 300, psm: 3, langs: process.env.SOURCE_EXTRACT_OCR_LANGS || "eng" };
const versions = new Map();
function tesseractVersion(tool) {
  if (!versions.has(tool)) {
    const out = execFileSync(tool, ["--version"], { stdio: ["ignore", "pipe", "pipe"] }).toString("utf8");
    const m = /^tesseract\s+v?(\S+)/m.exec(out);
    if (!m) throw new Error(`no version in its --version output`);
    versions.set(tool, m[1]);
  }
  return versions.get(tool);
}
function ocrPage(cache, sha, page, langs, opts) {
  const version = tesseractVersion(opts.tesseract);
  const ocr = { engine: OCR.engine, version, langs, dpi: OCR.dpi, psm: OCR.psm };
  const name = `p${page}-${sha256(JSON.stringify(ocr)).slice(0, 16)}.txt`;
  let text = cache.ocrText(sha, name);
  if (text === null) {
    const tmp = cache.tmpDir();
    try {
      execFileSync(opts.pdftoppm, ["-f", String(page), "-l", String(page), "-r", String(OCR.dpi), "-gray", "-png", "-singlefile", cache.blobPath(sha), join(tmp, "page")], { stdio: ["ignore", "ignore", "pipe"] });
      text = execFileSync(opts.tesseract, [join(tmp, "page.png"), "stdout", "-l", langs, "--psm", String(OCR.psm)], { stdio: ["ignore", "pipe", "pipe"], maxBuffer: 1 << 26 }).toString("utf8");
    } finally { rmSync(tmp, { recursive: true, force: true }); }
    cache.keepOcr(sha, name, text);
  }
  return { text, ocr };
}
const firstLine = (e) => String(e.stderr?.toString?.().trim() || e.message).split("\n")[0];

function applyFind(src, find, opts) {
  if (!find || !ENGINES.includes(find.engine)) return { matched: false, reason: `unknown engine ${JSON.stringify(find?.engine)} (${ENGINES.join(", ")})` };
  if (find.engine === "property-path") return propertyResult(src.bytes, find);
  if (find.engine === "pdf-quote") {
    if (src.media_type !== "application/pdf") return { matched: false, reason: `pdf-quote on a ${src.media_type} source` };
    if (!Number.isInteger(find.page) || find.page < 1) return { matched: false, reason: "pdf-quote needs a page (1-based)" };
    const layer = find.text_layer ?? "pdf";
    if (!TEXT_LAYERS.includes(layer)) return { matched: false, reason: `unknown text_layer ${JSON.stringify(layer)} (${TEXT_LAYERS.join(", ")})` };
    const langs = find.langs ?? OCR.langs;
    if (layer === "ocr" && (typeof langs !== "string" || !/^[A-Za-z_]+(\+[A-Za-z_]+)*$/.test(langs))) return { matched: false, reason: `langs must be tesseract language names joined by +, like "jpn+eng"` };
    let pages;
    try { pages = pdfPages(opts.cache.blobPath(src.sha256), opts.pdftotext); } catch (e) { return { matched: false, reason: `pdftotext failed: ${e.message.split("\n")[0]}` }; }
    if (find.page > pages.length) return { matched: false, reason: `the PDF has ${pages.length} pages, not ${find.page}` };
    if (layer === "pdf") return { ...quoteResult(norm(pages[find.page - 1]), find, { page: find.page }), text_layer: "pdf" };
    let got;
    try { got = ocrPage(opts.cache, src.sha256, find.page, langs, opts); }
    catch (e) { return { matched: false, reason: `${e.path === opts.pdftoppm || e.spawnargs?.[0] === opts.pdftoppm ? "pdftoppm" : "tesseract"} failed: ${firstLine(e)}`, text_layer: "ocr" }; }
    return { ...quoteResult(norm(got.text), find, { page: find.page }), text_layer: "ocr", ocr: got.ocr };
  }
  if (src.media_type === "application/pdf") return { matched: false, reason: "text-quote on a PDF: use pdf-quote with its page" };
  const { text: raw, charset } = decodeText(src.bytes, src.media_type, src.charset);
  return { ...quoteResult(norm(/html|xml/.test(src.media_type) ? htmlText(raw) : raw), find), charset };
}

export function finds(selector) {
  if (selector && Array.isArray(selector.find)) return selector.find;
  if (selector && typeof selector.engine === "string") return [selector];
  return null;
}

// One extraction: the record. Never throws for a source problem; the record says why it did not match.
export async function extract(uri, selector, { cacheDir, offline = false, pin, pdftotext = "pdftotext", tesseract = "tesseract", pdftoppm = "pdftoppm" } = {}) {
  const base = { uri, selector, extractor: EXTRACTOR };
  const fs = finds(selector);
  if (!fs || fs.length === 0) return { ...base, matched: false, reason: "not a selector: give find: [ { engine, ... } ] or one find", text: null, sha256: null, fetched_at: null };
  let u;
  try { u = new URL(uri); } catch { return { ...base, matched: false, reason: "not a URI", text: null, sha256: null, fetched_at: null }; }
  const cache = cacheAt(cacheDir);
  const src = await source(uri, { cache, offline, pin: pin || selector.sha256 });
  if (src.error) return { ...base, matched: false, reason: src.error, text: null, sha256: null, fetched_at: null };
  const meta = { sha256: src.sha256, media_type: src.media_type, fetched_at: src.fetched_at, ...(src.changed_from ? { changed_from: src.changed_from } : {}) };
  const reasons = [];
  for (let i = 0; i < fs.length; i++) {
    const r = applyFind(src, fs[i], { cache, pdftotext, tesseract, pdftoppm });
    if (r.matched) return { ...base, find: i, ...r, ...meta };
    reasons.push(fs.length > 1 ? `find ${i}: ${r.reason}` : r.reason);
    if (fs.length === 1) return { ...base, find: 0, text: r.text ?? null, ...r, ...meta };
  }
  return { ...base, matched: false, reason: reasons.join("; "), text: null, ...meta };
}

// verify: each claim { uri, selector, verified?, ... } gets verified true only on a matching record at its uri; anything else is false, with a reason.
// A verified claim says what it was checked against in verified_reason: an OCR text layer ("matched OCR text layer, tesseract <version>") never
// reads like the PDF's own text layer ("matched PDF text layer, pdftotext").
export function verifiedReason(rec) {
  if (rec.text_layer === "ocr") return `matched OCR text layer, ${rec.ocr.engine} ${rec.ocr.version}`;
  if (rec.text_layer === "pdf") return "matched PDF text layer, pdftotext";
  if (rec.position?.path !== undefined) return "matched property path";
  return `matched source text${rec.charset ? ` (${rec.charset})` : ""}`;
}
// `bad` lists the claims that came in saying verified: true without a matching record.
export async function verify(claims, opts) {
  const out = [], bad = [], seen = new Map();   // one fetch a uri a run: later claims at the same uri read the bytes the first one fetched
  for (const [i, c] of claims.entries()) {
    const said = c && c.verified === true;
    let rec, reason;
    if (!c || typeof c !== "object") reason = "not a claim";
    else if (typeof c.uri !== "string" || !c.uri) reason = "the claim has no uri";
    else if (!finds(c.selector)) reason = "the claim has no selector";
    else {
      rec = await extract(c.uri, c.selector, { ...opts, pin: c.sha256 || seen.get(c.uri) });
      if (rec.sha256 && !c.sha256 && !seen.has(c.uri)) seen.set(c.uri, rec.sha256);
      if (!rec.matched) reason = rec.reason;
    }
    const ok = !!(rec && rec.matched);
    if (said && !ok) bad.push(c?.id ?? i);
    out.push({ ...(c && typeof c === "object" ? c : { claim: c }), verified: ok, ...(ok ? { verified_reason: verifiedReason(rec) } : { reason }), record: rec ?? null });
  }
  return { claims: out, bad };
}
