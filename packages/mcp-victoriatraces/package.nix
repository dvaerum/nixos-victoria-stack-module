{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule (finalAttrs: {
  pname = "mcp-victoriatraces";
  version = "1.6.0";

  src = fetchFromGitHub {
    # The old VictoriaMetrics-Community owner path 301-redirects here.
    owner = "VictoriaMetrics";
    repo = "mcp-victoriatraces";
    tag = "v${finalAttrs.version}";
    hash = "sha256-4a8ilOa52n7YwG+bleRsi23ycTNAS5zwU50XTjTa4B0=";
  };

  vendorHash = null;

  subPackages = [ "cmd/mcp-victoriatraces" ];

  meta = {
    description = "Model Context Protocol (MCP) server for VictoriaTraces";
    homepage = "https://github.com/VictoriaMetrics/mcp-victoriatraces";
    license = lib.licenses.asl20;
    maintainers = [ ];
    mainProgram = "mcp-victoriatraces";
  };
})
