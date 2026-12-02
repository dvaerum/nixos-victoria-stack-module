{ pkgs, nixosModule }:

let
  inherit (pkgs) lib;
  collectorModule = nixosModule.nixosModules.victoriaCollector;

  collectorConfig = {
    system.stateVersion = lib.trivial.release;
    services.victoriaCollector = {
      metrics.enable = true;
      traces.enable = true;
      hostType = "server";
      writeEndpoint = "http://127.0.0.1:4204";
    };
  };

  # The module evaluated against a given nixpkgs source.
  evalAgainst =
    nixpkgsSrc:
    import (nixpkgsSrc + "/nixos/lib/eval-config.nix") {
      inherit (pkgs) system;
      modules = [
        collectorModule
        collectorConfig
      ];
    };

  # Pinned revs either side of the nixpkgs commit that added the option
  # (docs/decisions/0039); the asserts below prove the pins, they cannot rot.
  withCheckConfig = evalAgainst nixosModule.inputs.nixpkgs-with-alloy-checkconfig;
  withoutCheckConfig = evalAgainst nixosModule.inputs.nixpkgs-without-alloy-checkconfig;
  onMainNixpkgs = evalAgainst pkgs.path;
in
{
  # nixpkgs' services.alloy.checkConfig runs `alloy validate` with no
  # --stability.level, which rejects otelcol.storage.file. Building the checks
  # the system carries is what a consumer's `nixos-rebuild build` does.
  system-checks-pass-on-a-nixpkgs-with-alloy-checkconfig =
    assert withCheckConfig.options.services.alloy ? checkConfig;
    pkgs.runCommand "system-checks-pass-with-alloy-checkconfig" {
      checks = withCheckConfig.config.system.checks;
    } "echo OK > $out";

  # The option must stay optional: nixpkgs releases without it must evaluate.
  evaluates-on-a-nixpkgs-without-alloy-checkconfig =
    assert !(withoutCheckConfig.options.services.alloy ? checkConfig);
    pkgs.runCommand "evaluates-without-alloy-checkconfig" {
      checks = withoutCheckConfig.config.system.checks;
      etc = withoutCheckConfig.config.environment.etc."alloy/config.alloy".source;
    } "echo OK > $out";

  # Whatever the flake's own nixpkgs is today, with or without the option.
  system-checks-pass-on-the-main-nixpkgs = pkgs.runCommand "system-checks-pass-on-main-nixpkgs" {
    checks = onMainNixpkgs.config.system.checks;
  } "echo OK > $out";
}
