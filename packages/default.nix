# The packages this module builds itself (docs/decisions/0040), from any `pkgs`.
pkgs: {
  mcp-victoriametrics = pkgs.callPackage ./mcp-victoriametrics/package.nix { };
  mcp-victorialogs = pkgs.callPackage ./mcp-victorialogs/package.nix { };
  mcp-victoriatraces = pkgs.callPackage ./mcp-victoriatraces/package.nix { };
  victoriametrics-cluster = pkgs.callPackage ./victoriametrics-cluster/package.nix { };
}
