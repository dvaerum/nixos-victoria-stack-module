{
  description = "NixOS module: a from-scratch VictoriaMetrics/VictoriaLogs/VictoriaTraces stack with vmauth, optional Grafana/nginx/MCP wiring, and a separate fleet-wide collector agent.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Test-only, pinned to fixed revs on purpose (docs/decisions/0039): the two
    # nixpkgs commits either side of the one that added services.alloy.checkConfig.
    nixpkgs-without-alloy-checkconfig.url = "github:NixOS/nixpkgs/c5d64412a99962491c3d5fc1adf0c506276a32cc";
    nixpkgs-with-alloy-checkconfig.url = "github:NixOS/nixpkgs/bf033066fef30cc67033f92ec7d98a9ede2ada72";
    # Test-only: the real secret rotation (docs/decisions/0038), tests/secret-rotation.nix.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      utils,
      ... # nixpkgs-*-alloy-checkconfig, sops-nix: read through self.inputs by the tests
    }:
    {
      nixosModules = {
        default = { ... }: {
          imports = [ ./nixosModule ];
        };
        victoriaStack = ./nixosModule/victoriaStack;
        victoriaCollector = ./nixosModule/victoriaCollector;
      };
    }
    // utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };

        tests = import ./tests {
          inherit pkgs;
          nixosModule = self;
        };
      in
      {
        packages = {
          mcp-victoriametrics = pkgs.callPackage ./packages/mcp-victoriametrics/package.nix { };
          mcp-victorialogs = pkgs.callPackage ./packages/mcp-victorialogs/package.nix { };
          mcp-victoriatraces = pkgs.callPackage ./packages/mcp-victoriatraces/package.nix { };
          victoriametrics-cluster = pkgs.callPackage ./packages/victoriametrics-cluster/package.nix { };
          optionsDoc = import ./generate-doc.nix { inherit pkgs; };
        };

        apps.gate = {
          type = "app";
          program = nixpkgs.lib.getExe (
            pkgs.writeShellApplication {
              name = "gate";
              # `nix` itself comes from the caller's PATH, so it matches their daemon.
              runtimeInputs = [
                pkgs.coreutils
                pkgs.findutils
                pkgs.jq
                pkgs.nix-eval-jobs
                pkgs.openssh
              ];
              text = builtins.readFile ./scripts/gate.sh;
            }
          );
        };

        apps.update-durations = {
          type = "app";
          program = nixpkgs.lib.getExe (
            pkgs.writeShellApplication {
              name = "update-durations";
              runtimeInputs = [
                pkgs.coreutils
                pkgs.gnugrep
                pkgs.gnused
                pkgs.jq
              ];
              text = builtins.readFile ./scripts/update-durations.sh;
            }
          );
        };

        checks = tests.checks;
        testSections = tests.groups;

        formatter = pkgs.nixfmt-tree;
      }
    );
}
