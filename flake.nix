{
  description = "Lolek Telegram media downloader bot";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    {
      self,
      nixpkgs,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];

      forAllSystems = nixpkgs.lib.genAttrs systems;
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [
            (final: prev: {
              beam = prev.beam // {
                packages = prev.beam.packages // {
                  erlang_29 = prev.beam.packages.erlang_29 // {
                    elixir_1_20 = prev.beam.packages.erlang_29.elixir_1_20.overrideAttrs (_: {
                      version = "1.20.5";
                      src = prev.fetchFromGitHub {
                        owner = "elixir-lang";
                        repo = "elixir";
                        rev = "v1.20.5";
                        hash = "sha256-MsRNaWAQ05ysL3hOqpfhm//tRNL0Z4Ia/NfEWEQfEWE=";
                      };
                    });
                  };
                };
              };
              # Keep Nix builds on the versions pinned in .tool-versions.
              yt-dlp = prev.yt-dlp.overrideAttrs (old: {
                version = "2026.12.18.232715";
                src = prev.fetchzip {
                  url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2026.12.18.232715/yt-dlp.tar.gz";
                  hash = "sha256-amhF5TID8HV8O3s5U6OWh4tV/jRlKvGf0SvEALYlcCw=";
                };
                # The release archive installs docs too. Let Nix install them
                # into its separate outputs without duplicate directories.
                postInstall = ''
                  rm -rf "$out/share/doc" "$out/share/man"
                ''
                + old.postInstall;
              });
              gallery-dl = (prev.gallery-dl.override { yt-dlp = final.yt-dlp; }).overrideAttrs (_: {
                version = "1.32.22";
                src = prev.fetchFromCodeberg {
                  owner = "mikf";
                  repo = "gallery-dl";
                  tag = "v1.32.22";
                  hash = "sha256-2Pj1bE+nt0kDX9iXxZvwwGl516VzGKmkfXRBToOczIY=";
                };
              });
            })
          ];
        };
    in
    {
      packages = forAllSystems (
        system:
        import ./nix/package.nix {
          pkgs = pkgsFor system;
          root = ./.;
          telegym = import ./nix/telegym/package.nix {
            pkgs = pkgsFor system;
            inherit systems;
          };
          inherit systems;
        }
      );

      lib.nixosTests =
        {
          system,
          package ? self.packages.${system}.lolek,
        }:
        import ./nix/tests {
          inherit package;
          pkgs = pkgsFor system;
          module = self.nixosModules.default;
          inherit (self.packages.${system}) telegym;
          testCases = self.packages.${system}.get-test-cases;
        };

      checks = forAllSystems (
        system:
        import ./nix/checks.nix {
          pkgs = pkgsFor system;
          root = ./.;
          inherit (self.packages.${system}) corpus;
        }
        // self.lib.nixosTests { inherit system; }
      );

      apps = forAllSystems (
        system:
        let
          mkApp = name: description: {
            type = "app";
            program = nixpkgs.lib.getExe self.packages.${system}.${name};
            meta = { inherit description; };
          };
        in
        {
          get-test-cases = mkApp "get-test-cases" "List upstream extractor test cases";
          live-corpus = mkApp "live-corpus" "Test Lolek through live media services";
          live-corpus-check = mkApp "live-corpus-check" "Detect live yt-dlp regressions";
          live-corpus-gallery = mkApp "live-corpus-gallery" "Test live gallery-dl media";
          live-corpus-gallery-check = mkApp "live-corpus-gallery-check" "Detect live gallery-dl regressions";
        }
      );

      formatter = forAllSystems (
        system:
        import ./nix/formatter.nix {
          pkgs = pkgsFor system;
        }
      );

      nixosModules.default = import ./nix/module.nix { inherit self; };
    };
}
