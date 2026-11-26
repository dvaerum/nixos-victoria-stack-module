# 0038: A rotated secret is noticed by comparing content on a timer, not only by inotify

## Decision

Every unit that reads a secret file through `LoadCredential=` (vmauth, Grafana,
the storage units' syslog TLS files, the collector's write token) gets a small
helper, built by `nixosModule/secret-restart.nix` for all of them. The helper
compares each source file byte for byte with the copy the running unit loaded
(`/run/credentials/<unit>/<id>`) and runs `systemctl try-restart --no-block` on
the units where they differ. Two triggers run it:

- the existing path unit (`PathChanged=`), which reacts at once to an in-place
  edit;
- a timer, every minute (`OnUnitInactiveSec=1min`, accuracy 5 s), which also
  catches what inotify cannot see.

The timer's period is the longest a replaced secret stays in use. It is not an
option: nothing asked for a different value, and one can be added later without
a migration.

## Why

sops-nix and agenix do not edit a secret file in place. On each switch sops-nix
writes the secrets into a new generation directory (`/run/secrets.d/N`) and
atomically swaps a symlink (`atomicSymlink` in `sops-install-secrets`), so
inotify on the old inode is not a dependable signal. A path unit with
`PathChanged=` reliably saw an edit made with `printf > file`, which is what the
module's rotation tests did. A real rotation reached it only by chance: in the
VM test the sops-nix activation made some of the module's path units fire and
not others (Grafana's did not). A field report had vmauth keep accepting the
old read token (200) and refuse the new one (401) until
`vmauth-secret-restart.service` was started by hand.

The VM test `secret-rotation-rotation-by-symlink-swap-restarts-every-consumer`
uses real sops-nix and a `switch-to-configuration`. It stops the path units
before the switch, so only the timer can notice, and fails on the old design
with the old token still accepted.

Comparing against the unit's own credential copy needs no recorded state: the
copy is by definition what the unit loaded. A unit with no credentials directory
is not running, so the helper skips it and the existing rule stays: a unit
stopped on purpose is never started by a rotation.

Failing closed:

- A source file the helper cannot read counts as a difference. The restart then
  fails at `LoadCredential=` (or in vmauth's render script, as before), so the
  old secret is not kept in use; the unit does not come back until the file is
  usable.
- A file caught half-written is a difference too and restarts the unit into the
  same failure, as the path unit already did.
- A restart that fails leaves the unit failed, with no credentials directory, so
  the helper does not loop on it.

The helper keeps the `--no-block` of the old design: the path unit only re-arms
once the helper has finished.

## Rejected

- **Only the path unit (the previous design).** Blind to symlink swaps, silent
  about it.
- **Watching a stable parent directory.** Depends on how each secrets manager
  lays out its directories (`/run/secrets`, `/run/agenix`, a consumer's own), and
  the module takes plain file paths.
- **sops-nix `restartUnits` only.** Works, but only for consumers who know to
  set it for every secret and for sops-nix; a consumer who forgets gets the old
  secret in use with no sign of it. It can still be used for an immediate
  restart; the timer is the backstop.
- **`restartTriggers`.** They hash Nix values, and a secret's content is not in
  the Nix store.
- **Reloading in the process.** vmauth can re-read its auth file
  (`-configCheckInterval`), but the file is rendered by `ExecStartPre` from the
  credentials, so the render would have to run again; Grafana and the others
  cannot. A restart works for all of them, and unsent data waits in the
  collector's disk queue.
- **Recording a hash at start and comparing later.** Needs state that has to
  survive and match the unit's actual start; the credential copy is that state.

## Cost

One tiny oneshot per watched service per minute (a few `cmp` calls on small
files). The helper runs as root with only `CAP_DAC_READ_SEARCH`, because the
source files and the credential copies belong to other users.
