{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule (finalAttrs: {
  pname = "mcp-victorialogs";
  version = "1.11.0";

  src = fetchFromGitHub {
    owner = "VictoriaMetrics";
    repo = "mcp-victorialogs";
    tag = "v${finalAttrs.version}";
    hash = "sha256-F61g7Br7sR8b9Bbi/ZBbBE3ZfeogXyY5lxpa/0ayHFI=";
  };

  vendorHash = null;

  subPackages = [ "cmd/mcp-victorialogs" ];

  meta = {
    description = "Model Context Protocol (MCP) server for VictoriaLogs";
    homepage = "https://github.com/VictoriaMetrics/mcp-victorialogs";
    license = lib.licenses.asl20;
    maintainers = [ ];
    mainProgram = "mcp-victorialogs";
  };
})
