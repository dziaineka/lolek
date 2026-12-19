{ pkgs }:

let
  beamPackages = pkgs.beam.packages.erlang_29.overrideScope (
    _final: prev: {
      elixir = pkgs.beam.packages.erlang_29.elixir_1_20;
      hex = prev.hex.overrideAttrs (_: {
        __darwinAllowLocalNetworking = true;
      });
    }
  );

  # Mix coordinates compilation with local TCP sockets, but Darwin's Nix
  # sandbox denies listeners by default. Permit local networking for every
  # Mix derivation so its compilation locks and event pubsub keep working.
  withMixInputs =
    attrs:
    attrs
    // {
      __darwinAllowLocalNetworking = true;
    };

  rebar3WithPlugins = beamPackages.rebar3WithPlugins {
    globalPlugins = [ beamPackages.pc ];
  };
  fetchMixDepsBuilder = beamPackages.fetchMixDeps.override {
    rebar3 = rebar3WithPlugins;
  };
  mixReleaseBuilder = beamPackages.mixRelease.override {
    makeWrapper = pkgs.makeBinaryWrapper;
    rebar3 = rebar3WithPlugins;
  };
  # erlexec lists the rebar3_hex and rebar3_ex_doc plugins in its rebar.config.
  # It uses them only to publish to Hex. The Nix sandbox cannot download them,
  # so rebar3 prints errors when it compiles erlexec. Remove the plugin list
  # before the dependencies compile.
  withoutPublishPlugins =
    attrs:
    attrs
    // {
      preConfigure = ''
        if [ -f "$MIX_DEPS_PATH/erlexec/rebar.config" ]; then
          sed -i '/^{plugins, /d' "$MIX_DEPS_PATH/erlexec/rebar.config"
        fi
      ''
      + (attrs.preConfigure or "");
    };
in
{
  fetchMixDeps = attrs: fetchMixDepsBuilder (withMixInputs attrs);
  mixRelease = attrs: mixReleaseBuilder (withoutPublishPlugins (withMixInputs attrs));
}
