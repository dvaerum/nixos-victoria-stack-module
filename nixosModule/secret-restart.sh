# Restarts a unit whose LoadCredential= copy of a secret no longer matches the
# source file. Usage: secret-restart SPEC, where each SPEC line is
# "<unit> <credential id> <source path>" (the path is the rest of the line).
#
# This compares content instead of waiting for an inotify event: secrets
# managers such as sops-nix and agenix publish a rotation by swapping a symlink
# to a new directory, so no event ever reaches the file the path unit watches.
spec=$1
declare -A stale=()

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
  echo "$unit: credential $id differs from $path, restarting"
  stale[$unit]=1
done <"$spec"

# --no-block: the path unit only re-arms once this helper finishes, so waiting
# for the unit to come back would lose a file replaced in the meantime.
for unit in "${!stale[@]}"; do
  systemctl try-restart --no-block "$unit"
done
