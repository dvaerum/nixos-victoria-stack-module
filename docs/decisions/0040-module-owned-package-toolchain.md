# 0040: Module-built packages use the module flake's nixpkgs, not the consumer's

## Decision

The packages the module builds itself (`mcp-victoriametrics`, `mcp-victorialogs`,
`mcp-victoriatraces`, `victoriametrics-cluster`) are listed once in
`packages/default.nix`. Through the flake, `nixosModules.default` and
`nixosModules.victoriaStack` set the module argument `victoriaStackOwnPackages`
to `self.packages.<system>`, built from the flake's own `nixpkgs-packages` input. The
`package` option defaults (`metrics.package`, `vmauth.package`, `*.mcp.package`)
read that argument and stay `mkDefault`, so any of them can still be overridden.
A module imported by path gets no such argument; the default in each file is
`import ../../packages`, which builds from the consumer's `pkgs` as before.
Packages that are in nixpkgs (`victorialogs`, `victoriatraces`, `grafana-alloy`)
keep coming from the consumer's `pkgs`.

## Why

Our weekly bump follows upstream, and upstream's `go.mod` moves to the newest Go
within days. A consumer on `nixos-26.05` (Go 1.26.10, `go_1_27` 1.27.3) failed with
`go.mod requires go >= 1.27.4 (running go 1.26.10; GOTOOLCHAIN=local)` for
`mcp-victorialogs` 1.11.0 and `mcp-victoriatraces` 1.6.0, while the module's own
unstable-based build was fine. Each bump would break every stable consumer again.

Options considered:

- Pin Go in the package (`GOTOOLCHAIN=auto`, a vendored Go): the build would
  download a toolchain, which the sandbox forbids, and nixpkgs avoids it.
- Hold back the bump until stable has the Go: makes the module lag upstream
  fixes by weeks and still races the next release.
- Ask consumers to follow our nixpkgs or add an overlay: pushes the problem
  onto every consumer.
- Build with the flake's own nixpkgs (first attempt): did not help the real
  consumer, which sets `inputs.<module>.inputs.nixpkgs.follows` to its stable
  nixpkgs, so the module's `nixpkgs` was stable again and Go 1.26.10 built the
  packages. Found by building that consumer's system, not by the unit test.
- A separate `nixpkgs-packages` input (chosen): used only to build these
  packages, so `nixpkgs.follows` on the module does not reach it. The module's
  CI builds them with the same toolchain, and no consumer action is needed.

## Cost

A consumer fetches a second nixpkgs source and its Go and stdenv, and builds the
four packages locally (they are not in a binary cache; that was already so). A
consumer who makes `nixpkgs-packages` follow its own nixpkgs gets the old failure
back; the README says not to. A system missing from
`eachDefaultSystem` falls back to the consumer's `pkgs`.

## Proof

`tests/module-packages.nix` evaluates the module on a different nixpkgs
(`nixpkgs-without-alloy-checkconfig`, [0039](./0039-alloy-checkconfig-tests-use-pinned-nixpkgs-revs.md))
and asserts that each of the five defaults has the same `drvPath` as
`self.packages.<system>.*`, that an override still wins, and that `nixpkgs-packages`
is a real root input in `flake.lock` (not a `follows`) that the packages are built from. Mutation: switching
`mcp.nix`'s default, or `vmauth.nix`'s, back to `pkgs.callPackage` fails the check
and names the options.
