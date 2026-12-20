{ config, lib, pkgs, ... }:

# programs.sourceExtract: `source-extract`, verifies claims against their original sources: each claim carries the source's URI and a selector,
# and is verified only when the selector matches at that URI. One command, no unit, nothing runs until called; it reads sources and writes only
# its own cache. Shaped for a public core (docs/architecture/long-term.md): no machine facts here; hosts set the options.
#
#   source-extract extract <uri> <selector>   fetch the original source, apply the selector, print the record (uri, selector, the matched text,
#                                             fetched_at, sha256, matched true or false). Exit 0 matched, 3 not.
#   source-extract verify <claims.json>       each claim { uri, selector, ... } is verified true only on a match at its uri; anything else is false
#                                             with a reason. Exit 3 when a claim came in saying verified without a matching record.
#   --offline                                 read only the cache (bytes keyed by sha256, so a build re-runs offline); a pinned sha256 reads
#                                             exactly those bytes.
#
# Selectors have the shape of cake's (bdelanghe/cake docs/selectors.md: ORed finds, each with an engine); the engines are W3C Web Annotation
# selectors: text-quote (TextQuoteSelector, HTML and text), pdf-quote (page + quote; the PDF's own text layer from poppler's pdftotext, or with
# text_layer "ocr" an OCR text layer from tesseract over poppler's pdftoppm render, recorded as OCR with the engine's version), property-path (a JSON Pointer, a
# UnicodeData.txt line's field, an IANA registry record's field). Format and rules: programs/source-extract/extract.mjs.
let
  cfg = config.programs.sourceExtract;
  # The OCR engine for pdf-quote's text_layer "ocr": tesseract from this flake's nixpkgs, with the traineddata cfg.ocrLanguages names (fixed-output
  # fetches, so pinned by hash with the nixpkgs input). Its version goes in every OCR record and in the OCR cache's key.
  tesseract = pkgs.tesseract.override { enableLanguages = cfg.ocrLanguages; };
  cli = pkgs.writeShellScriptBin "source-extract" ''
    export SOURCE_EXTRACT_PDFTOTEXT=${pkgs.poppler-utils}/bin/pdftotext
    export SOURCE_EXTRACT_PDFTOPPM=${pkgs.poppler-utils}/bin/pdftoppm
    export SOURCE_EXTRACT_TESSERACT=${tesseract}/bin/tesseract
    export SOURCE_EXTRACT_OCR_LANGS=${lib.escapeShellArg cfg.ocrDefaultLangs}
    exec ${pkgs.bun}/bin/bun ${./source-extract}/cli.mjs "$@"
  '';
in
{
  options.programs.sourceExtract = {
    enable = lib.mkEnableOption "source-extract, the original-source extractor for claims";
    ocrLanguages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "eng" ];
      example = [ "eng" "jpn" "jpn_vert" ];
      description = "Tesseract traineddata to build into the OCR engine for pdf-quote's text_layer \"ocr\".";
    };
    ocrDefaultLangs = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z_]+(\\+[A-Za-z_]+)*";
      default = "eng";
      example = "jpn+eng";
      description = "The tesseract languages, joined by +, an OCR selector reads in when it names no langs. Each must be in ocrLanguages.";
    };
  };
  config = lib.mkIf cfg.enable { home.packages = [ cli ]; };
}
