{
  description = "source-extract: verify claims against their original sources, by URI and W3C Web Annotation selector";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # The home-manager module: programs.sourceExtract.{enable, ocrLanguages, ocrDefaultLangs}.
      homeManagerModules.default = import ./programs/source-extract.nix;

      checks = forAll (pkgs: {
        # The network-free test suite (fixtures only; one loopback server).
        test = pkgs.runCommand "source-extract-test"
          {
            nativeBuildInputs = with pkgs; [ bash bun jq perl netcat-gnu coreutils findutils gawk gnugrep ];
          }
          ''
            cp -R ${./programs} programs; cp -R ${./tests} tests; chmod -R u+w .
            export HOME=$TMPDIR
            bash tests/source-extract.sh | tee $out
            grep -q "^source-extract: all ok$" $out
          '';
      });

      formatter = forAll (pkgs: pkgs.nixpkgs-fmt);
    };
}
