# Restarts a unit whose LoadCredential= copy of a secret no longer matches the
# source file. Usage: secret-restart SETTLE_SECONDS SPEC, where each SPEC line is
# "<unit> <credential id> <source path>" (the path is the rest of the line).
#
# This compares content instead of waiting for an inotify event: secrets
# managers such as sops-nix and agenix publish a rotation by swapping a symlink
# to a new directory, so no event ever reaches the file the path unit watches.
#
# A difference is only acted on once the source files have stopped changing for
# SETTLE_SECONDS: an update of several files (a certificate, then its key) would
# otherwise restart the unit on the first one, into a pair it can only refuse.
settle=$1
spec=$2
declare -A stale=()
declare -A reasons=()

# Adds to `stale` (the units to restart) and `reasons` (one line per differing
# credential) what the files differ in now.
find_stale() {
  local line unit rest id path
  while IFS= read -r line; do
    unit=${line%% *}
    rest=${line#* }
    id=${rest%% *}
    path=${rest#* }

    # No credentials directory means the unit is not running (stopped on
    # purpose, or between two restart attempts): its next start reads the file
    # itself, and this helper must not start it.
    [ -d "/run/credentials/$unit" ] || continue

    # cmp exits 1 for a difference and 2 for a file it cannot read. Both restart:
    # an unreadable source has to fail the unit's start (fail closed), not leave
    # the old secret in use.
    if cmp -s -- "$path" "/run/credentials/$unit/$id"; then
      continue
    fi
    reasons["$unit: credential $id differs from $path, restarting"]=1
    stale[$unit]=1
  done <"$spec"
}

# One hash over every source file, so any of them changing shows. An unreadable
# file hashes as itself: that is a state too, and is settled like any other.
fingerprint() {
  local line rest path
  while IFS= read -r line; do
    rest=${line#* }
    path=${rest#* }
    sha256sum -- "$path" 2>/dev/null || echo "unreadable $path"
  done <"$spec" | sha256sum
}

find_stale
if [ "${#stale[@]}" -gt 0 ]; then
  seen=$(fingerprint)
  # Bounded: a file that never stops changing is restarted on after the last
  # round, as it would have been at once.
  for _ in 1 2 3 4 5; do
    sleep "$settle"
    now=$(fingerprint)
    [ "$now" = "$seen" ] && break
    seen=$now
  done
  # Look again for what changed meanwhile (a path event during the wait is lost,
  # as the path unit only re-arms once this helper is done), but keep every unit
  # that differed at the first look: systemd copies a unit's credentials again
  # for each process it starts (ExecStartPre included), so a unit restarted
  # during the wait can already hold the new copy while its rendered config is
  # still from the old one. Restarting it again is the safe side.
  find_stale
fi

for reason in "${!reasons[@]}"; do
  echo "$reason"
done

# --no-block: the path unit only re-arms once this helper finishes, so waiting
# for the unit to come back would lose a file replaced in the meantime.
for unit in "${!stale[@]}"; do
  systemctl try-restart --no-block "$unit"
done
