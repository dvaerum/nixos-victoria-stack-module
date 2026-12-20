# Restarts the units that read a secret file at start when that file changes
# (docs/decisions/0038). Every watcher in the module is built with mkUnits, so
# there is one implementation.
#
# Two triggers run the same helper: a path unit (fast, but sees only an
# in-place edit) and a timer (sees everything, including the symlink swap that
# sops-nix and agenix publish a rotation with). The timer's period
# (`secretCheckInterval`, secret-check-interval.nix) is the longest a replaced
# secret stays in use.
{
  lib,
  pkgs,
  config,
}:
let
  # How long the source files must hold still before a difference is acted on
  # (secret-restart.sh). A multi-file update is only as long as its gap, which is
  # normally well under a second.
  settleSeconds = 3;

  helper = pkgs.writeShellApplication {
    name = "secret-restart";
    runtimeInputs = [
      config.systemd.package
      pkgs.coreutils
      pkgs.diffutils
    ];
    text = builtins.readFile ./secret-restart.sh;
  };
in
{
  # Returns { service, timer, paths } for the caller to place at
  # systemd.services.${name}, systemd.timers.${name} and systemd.paths.
  # The callers' keys must not depend on this function's result: the module
  # system reads attribute names when it only wants `assertions` (docs tests).
  #
  # name:         the helper service (and its timer); the path units are named by
  #               the keys of `pathUnits`.
  # credentials:  [ { unit, id, path } ]: `id` is the LoadCredential= name `unit`
  #               loads the file at `path` under. `path` is the raw path.
  # pathUnits:    attrsOf { description, files }: `files` is one path or a list, specifier-escaped.
  # checkInterval: the timer's period, a systemd time span.
  # enable:       false drops every unit (the arguments are then not evaluated).
  # extraExecStart: more ExecStart= lines, run after the helper.
  mkUnits =
    {
      name,
      description,
      credentials,
      pathUnits,
      checkInterval,
      enable ? true,
      extraExecStart ? [ ],
    }:
    let
      spec = pkgs.writeText "${name}-credentials" (
        lib.concatMapStrings (c: "${c.unit} ${c.id} ${toString c.path}\n") credentials
      );
    in
    {
      service = lib.mkIf enable {
        inherit description;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = [ "${lib.getExe helper} ${toString settleSeconds} ${spec}" ] ++ extraExecStart;

          # Reads root-only secret files and the credential copies of other
          # units' (dynamic) users; asks systemd to restart over its socket.
          CapabilityBoundingSet = [ "CAP_DAC_READ_SEARCH" ];
          # No option that gives the helper its own mount namespace
          # (ProtectSystem, PrivateTmp, PrivateNetwork, ProtectKernel*, ...):
          # systemd then hides every other unit's /run/credentials/<unit>,
          # the very files this compares (measured with systemd-run).
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          NoNewPrivileges = true;
          ProtectClock = true;
          ProtectHostname = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
        };
      };

      # Same name as the service, so it starts it.
      timer = lib.mkIf enable {
        description = "Check ${name}'s secret files for a rotation";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # One check soon after boot starts the cycle; it is not the interval.
          OnBootSec = "1min";
          OnUnitInactiveSec = checkInterval;
          AccuracySec = "5s";
        };
      };

      paths = lib.mapAttrs (
        _: p:
        lib.mkIf enable {
          inherit (p) description;
          wantedBy = [ "multi-user.target" ];
          pathConfig = {
            PathChanged = p.files;
            Unit = "${name}.service";
          };
        }
      ) pathUnits;
    };
}
