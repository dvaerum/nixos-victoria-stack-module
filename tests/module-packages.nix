{ pkgs, nixosModule }:

# The packages the module builds itself (docs/decisions/0040) must come from the
# module flake's own nixpkgs, whatever nixpkgs the consuming system runs on.
let
  inherit (pkgs) lib;
  system = pkgs.stdenv.hostPlatform.system;
  own = nixosModule.packages.${system};

  # A consumer on a different (older) nixpkgs than the module's own input; no
  # `nixpkgs.pkgs` override, so the module sees that nixpkgs as its `pkgs`.
  consumerSrc = nixosModule.inputs.nixpkgs-without-alloy-checkconfig;
  consumer = import (consumerSrc + "/nixos/lib/eval-config.nix") {
    inherit system;
    modules = [
      nixosModule.nixosModules.victoriaStack
      {
        system.stateVersion = lib.trivial.release;
        services.victoriaStack = {
          metrics = {
            enable = true;
            mcp.enable = true;
          };
          logs = {
            enable = true;
            mcp.enable = true;
          };
          traces = {
            enable = true;
            mcp.enable = true;
          };
          vmauth.enable = true;
        };
      }
    ];
  };
  cfg = consumer.config.services.victoriaStack;

  # Same derivation, not merely the same version: a different Go toolchain or
  # stdenv changes the drvPath.
  defaults = {
    "metrics.package" = {
      got = cfg.metrics.package;
      want = own.victoriametrics-cluster;
    };
    "vmauth.package" = {
      got = cfg.vmauth.package;
      want = own.victoriametrics-cluster;
    };
    "metrics.mcp.package" = {
      got = cfg.metrics.mcp.package;
      want = own.mcp-victoriametrics;
    };
    "logs.mcp.package" = {
      got = cfg.logs.mcp.package;
      want = own.mcp-victorialogs;
    };
    "traces.mcp.package" = {
      got = cfg.traces.mcp.package;
      want = own.mcp-victoriatraces;
    };
  };
  wrong = lib.attrNames (lib.filterAttrs (_: v: v.got.drvPath != v.want.drvPath) defaults);
in
{
  module-built-packages-ignore-the-consumers-nixpkgs =
    assert toString consumerSrc != toString pkgs.path; # the consumer really is another nixpkgs
    pkgs.runCommand "module-built-packages-ignore-the-consumers-nixpkgs" { } (
      if wrong == [ ] then
        "echo OK > $out"
      else
        throw "built from the consumer's pkgs, not the module's own nixpkgs: ${builtins.toJSON wrong}"
    );

  # The defaults stay mkDefault: an override still wins.
  module-built-package-defaults-stay-overridable =
    let
      overridden = consumer.extendModules {
        modules = [
          { services.victoriaStack.metrics.mcp.package = pkgs.hello; }
        ];
      };
    in
    pkgs.runCommand "module-built-package-defaults-stay-overridable" { } (
      if overridden.config.services.victoriaStack.metrics.mcp.package.drvPath == pkgs.hello.drvPath then
        "echo OK > $out"
      else
        throw "metrics.mcp.package no longer overridable"
    );

  # Consumers routinely write `inputs.<module>.inputs.nixpkgs.follows = ...`,
  # which would hand the build back to their nixpkgs; the packages therefore
  # build from an input of their own that nobody follows by accident.
  module-built-packages-have-their-own-nixpkgs-input =
    let
      lock = lib.importJSON ../flake.lock;
      rootInputs = lock.nodes.root.inputs;
      sameAsOwn =
        (import ../packages (import nixosModule.inputs.nixpkgs-packages { inherit system; }))
        .victoriametrics-cluster.drvPath == own.victoriametrics-cluster.drvPath;
    in
    assert rootInputs ? nixpkgs-packages;
    assert builtins.isString rootInputs.nixpkgs-packages; # a real lock entry, not a `follows` list
    assert sameAsOwn;
    pkgs.runCommand "module-built-packages-have-their-own-nixpkgs-input" { } "echo OK > $out";
}
