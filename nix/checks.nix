{
  pkgs,
  root,
  corpus,
}:

let
  lib = pkgs.lib;
  mixBuilders = import ./pkgs/mix-builders.nix { inherit pkgs; };
  inherit (mixBuilders) fetchMixDeps mixRelease;
  version = "6.4.0";
  checkSrc = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.gitTracked root;
  };
  mixCheckDeps = fetchMixDeps {
    pname = "lolek-mix-check-deps";
    inherit version;
    src = root;
    mixEnv = "dev";
    hash = "sha256-mxg97m8uc0EFdoiWTHM66eNPZrO69IN9VYNMBsjg9uA=";
  };
in
{
  mix-check = mixRelease {
    pname = "lolek-mix-check";
    inherit version;
    src = checkSrc;
    mixEnv = "dev";
    mixFodDeps = mixCheckDeps;
    erlangDeterministicBuilds = false;
    # This check produces a success marker, not a release with executables.
    dontMixReleaseFixup = true;
    nativeBuildInputs = [
      pkgs.getconf
      pkgs.writableTmpDirAsHomeHook
    ];

    buildPhase = ''
      runHook preBuild

      export LOLEK_BOT_TOKEN="test_token"
      # These checks fetch data from Hex at runtime, but the Nix sandbox
      # has no network access.
      mix check --except hex_audit --except mix_audit --except hex_outdated

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      touch "$out"

      runHook postInstall
    '';
  };

  python-typecheck =
    pkgs.runCommand "lolek-python-typecheck"
      {
        nativeBuildInputs = [
          corpus
          pkgs.ty
        ];
      }
      ''
        cd ${checkSrc}/corpus
        ty check src tests
        touch "$out"
      '';

  python-lint =
    pkgs.runCommand "lolek-python-lint"
      {
        nativeBuildInputs = [ pkgs.ruff ];
      }
      ''
        cd ${checkSrc}
        # checkSrc is a read-only Nix store path, so Ruff cannot create its
        # usual .ruff_cache directory alongside the sources.
        ruff format --check --no-cache .
        ruff check --no-cache .
        touch "$out"
      '';
}
