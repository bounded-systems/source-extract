// source-extract CLI (programs/source-extract.nix wraps it with bun, poppler's pdftotext and pdftoppm, and tesseract with the languages programs.sourceExtract.ocrLanguages names).
//   source-extract extract <uri> <selector json | @file> [--offline] [--cache DIR] [--sha256 HEX]
//       prints the record as one JSON line. Exit 0 matched, 3 not matched, 2 usage.
//   source-extract verify <claims.json> [--offline] [--cache DIR] [--out FILE]
//       claims.json is an array of claims, or { claims: [...] }; each claim { id?, uri, selector, sha256?, verified?, ... }.
//       Prints (or writes to FILE) { extractor, claims: [ claim + verified + reason? + record ], summary }. Exit 0, or 3 when a claim came in
//       saying verified: true without a matching record (they are named on stderr), 2 usage.
// The cache is $SOURCE_EXTRACT_CACHE, else $XDG_CACHE_HOME/source-extract, else ~/.cache/source-extract.
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { homedir } from "node:os";
import { extract, verify, EXTRACTOR } from "./extract.mjs";

const usage = () => { process.stderr.write("usage: source-extract extract <uri> <selector-json|@file> [--offline] [--cache DIR] [--sha256 HEX]\n       source-extract verify <claims.json> [--offline] [--cache DIR] [--out FILE]\n"); process.exit(2); };
const args = process.argv.slice(2);
const verb = args.shift();
const pos = [];
const opt = { offline: false, cacheDir: process.env.SOURCE_EXTRACT_CACHE || join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "source-extract"),
  pdftotext: process.env.SOURCE_EXTRACT_PDFTOTEXT || "pdftotext", tesseract: process.env.SOURCE_EXTRACT_TESSERACT || "tesseract",
  pdftoppm: process.env.SOURCE_EXTRACT_PDFTOPPM || "pdftoppm" };
let out = null, pin = null;
while (args.length) {
  const a = args.shift();
  if (a === "--offline") opt.offline = true;
  else if (a === "--cache") opt.cacheDir = args.shift() ?? usage();
  else if (a === "--out") out = args.shift() ?? usage();
  else if (a === "--sha256") { pin = args.shift() ?? usage(); if (!/^[0-9a-f]{64}$/.test(pin)) usage(); }
  else if (a.startsWith("--")) usage();
  else pos.push(a);
}
const readJson = (s, what) => { try { return JSON.parse(s.startsWith("@") ? readFileSync(s.slice(1), "utf8") : s); } catch (e) { process.stderr.write(`source-extract: ${what} is not JSON: ${e.message}\n`); process.exit(2); } };

if (verb === "extract") {
  if (pos.length !== 2) usage();
  const rec = await extract(pos[0], readJson(pos[1], "the selector"), { ...opt, pin });
  process.stdout.write(JSON.stringify(rec) + "\n");
  process.exit(rec.matched ? 0 : 3);
} else if (verb === "verify") {
  if (pos.length !== 1 || pin) usage();
  const doc = readJson(`@${pos[0]}`, pos[0]);
  const claims = Array.isArray(doc) ? doc : Array.isArray(doc?.claims) ? doc.claims : null;
  if (!claims) { process.stderr.write("source-extract: claims.json is neither an array nor { claims: [...] }\n"); process.exit(2); }
  const { claims: done, bad } = await verify(claims, opt);
  const n = done.filter((c) => c.verified).length;
  const result = { extractor: EXTRACTOR, verified_at: new Date().toISOString(), claims: done, summary: { claims: done.length, verified: n, not_verified: done.length - n, said_verified_without_a_match: bad } };
  const text = JSON.stringify(result, null, 1) + "\n";
  if (out) writeFileSync(out, text); else process.stdout.write(text);
  process.stderr.write(`source-extract: ${n} of ${done.length} claims verified${bad.length ? `; ${bad.length} said verified without a matching record: ${bad.join(", ")}` : ""}\n`);
  process.exit(bad.length ? 3 : 0);
} else usage();
