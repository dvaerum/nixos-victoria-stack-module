# 0039: The alloy checkConfig tests use nixpkgs commits pinned by rev

## Decision

The two guarantees of [0037](./0037-alloy-checkconfig-off-for-the-collector-config.md)
are tested against two test-only flake inputs pinned to a fixed nixpkgs commit each:

- `nixpkgs-without-alloy-checkconfig`: `c5d64412a99962491c3d5fc1adf0c506276a32cc`
- `nixpkgs-with-alloy-checkconfig`: `bf033066fef30cc67033f92ec7d98a9ede2ada72`

The second is the commit "nixos/alloy: add checkConfig option" (2026-11-22); the
first is its parent. The tests assert `options.services.alloy ? checkConfig` on each
(true / false), so a wrong pin fails loudly. A rev in the URL is not moved by
`nix flake update`, so the weekly bump cannot change either side.
The flake's own `nixpkgs` gets a plain evaluation (`system-checks-pass-on-the-main-nixpkgs`)
with no assertion about the option.

## Why

The first version used the main `nixpkgs` input as "has no checkConfig" and
`nixos-unstable-small` as "has it". That depended on channel contents: once
`nixos-unstable` received the option, `evaluates-on-a-nixpkgs-without-alloy-checkconfig`
failed on every weekly bump (CI run 46258197472) although the module was fine.
Pinning both sides to adjacent commits makes the result independent of channels,
and the only difference between them is the option, so a failure points at the guard
in `nixosModule/victoriaCollector/config.nix`. The "with" side is pinned too: a moving
branch would start failing if nixpkgs ever renames or drops the option.

## Proof

- `gh api repos/NixOS/nixpkgs/commits?path=nixos/modules/services/monitoring/alloy.nix`
  lists `bf03306` as the commit that added `checkConfig`; no earlier commit mentions it.
- `alloy.nix` at `c5d6441` has no `checkConfig`, at `bf03306` it has (`gh api
  repos/NixOS/nixpkgs/contents/...?ref=<rev>`), and the test asserts both at eval time.
- Mutation: deleting the `lib.optionalAttrs (options.services.alloy ? checkConfig)`
  guard makes the "without" check fail with "option `services.alloy.checkConfig` does
  not exist".

## Cost

The pinned revs are not channel heads, so nothing refreshes them; the
"with" test only covers the option as it was at that commit. Newer nixpkgs behaviour
is covered by the main-nixpkgs evaluation and every other check.
