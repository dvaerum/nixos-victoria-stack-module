# The one definition of `secretCheckInterval`, declared by both module trees
# (services.victoriaStack and services.victoriaCollector: the collector works
# without the stack) and handed to secret-restart.nix (docs/decisions/0038).
#
# The grammar is the one every other duration here uses (`90s`, `10m`, `1h30m`,
# no zero): systemd reads it as is.
{ lib }:
let
  duration = import ./victoriaStack/startup-timeout.nix { inherit lib; };
in
{
  default = "1m";

  # `units` names what the timer restarts, for the description.
  mkOption =
    { units }:
    lib.mkOption {
      type = duration.type;
      default = "1m";
      example = "10m";
      description = ''
        How often ${units} secret files are compared with the copy the running
        unit loaded, restarting the unit when they differ
        (docs/decisions/0038). It is the longest a replaced secret stays in use
        when the secrets manager publishes a rotation by swapping a symlink
        (sops-nix, agenix); an edit in place is noticed at once by a path unit,
        whatever this is set to.

        The timer exists only for a unit that has secret files, so a host with
        none runs nothing. On a host whose secrets are only ever edited in
        place, raise it (`"10m"`, `"1h"`): each run is one small oneshot of a
        few `cmp` calls. One check runs a minute after boot whatever this is.

        A difference is only acted on once the files have stopped changing for
        3 seconds, so a certificate and its key written one after the other
        restart the unit once, with both. A longer gap between the files is not
        covered.

        Format: one or more whole numbers with a unit of `s`, `m` or `h`
        (`90s`, `10m`, `1h30m`) of at most 6 digits each; zero is not allowed.
      '';
    };
}
