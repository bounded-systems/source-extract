# source-extract

`source-extract` checks a claim against its original source. A claim names the source by URI and the passage by a selector. It is verified only when the selector matches at that URI. The record says what matched, when the source was fetched, and the source bytes' sha256.

```
source-extract extract <uri> <selector>   fetch the source, apply the selector, print the record; exit 0 matched, 3 not
source-extract verify <claims.json>       verify each { uri, selector, ... } claim; exit 3 if one said verified without a match
--offline                                 read only the cache (keyed by sha256)
```

Selectors are [W3C Web Annotation selectors](https://www.w3.org/TR/annotation-model/#selectors):
- `text-quote`: a quote in HTML or text.
- `pdf-quote`: a page plus a quote, from the PDF's own text layer or, with `text_layer: "ocr"`, an OCR layer from tesseract.
- `property-path`: a JSON Pointer, a UnicodeData.txt field, or an IANA registry record's field.

The full format is at the top of `programs/source-extract/extract.mjs`.

## Use it from home-manager

```nix
inputs.source-extract.url = "github:bounded-systems/source-extract";
inputs.source-extract.inputs.nixpkgs.follows = "nixpkgs";

# in a home-manager configuration
imports = [ inputs.source-extract.homeManagerModules.default ];
programs.sourceExtract.enable = true;
programs.sourceExtract.ocrLanguages = [ "eng" "jpn" ];   # tesseract traineddata to build in (default [ "eng" ])
programs.sourceExtract.ocrDefaultLangs = "jpn+eng";       # an OCR selector with no langs reads these (default "eng")
```

## Test

`nix flake check` runs `tests/source-extract.sh`. It needs no network: every source is a local fixture or a loopback server. The OCR tests use a fake tesseract. To also run one real scanned PDF through the real tesseract, set `SOURCE_EXTRACT_REAL_PDF`, `_SHA256`, `_PAGE` and `_EXACT`, and optionally `_LANG`.

## License

MIT.
