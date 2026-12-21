{
  pkgs,
  module,
  package,
  telegym,
  testCases,
}:

let
  common = { inherit pkgs module package; };
  withTelegym = common // {
    inherit telegym;
    telegymModule = import ../telegym/module.nix { package = telegym; };
  };
in
pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
  nixos-module-url-allowlist = import ./module-url-allowlist.nix common;
  nixos-service = import ./service.nix withTelegym;
  nixos-local-upload = import ./local-upload.nix withTelegym;
  nixos-video-budget = import ./video-budget.nix withTelegym;
  nixos-private-media = import ./private-media.nix withTelegym;
  nixos-tiktok-audio-mux = import ./tiktok-audio-mux.nix withTelegym;
  nixos-concurrency = import ./concurrency.nix withTelegym;
  nixos-deadline = import ./deadline.nix withTelegym;
  nixos-corpus = import ./corpus.nix (withTelegym // { inherit testCases; });
}
