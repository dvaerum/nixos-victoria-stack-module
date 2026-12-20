{ pkgs, nixosModule }:

let
  inherit (pkgs) lib;
  stackModule = nixosModule.nixosModules.victoriaStack;
  collectorModule = nixosModule.nixosModules.victoriaCollector;

  testLib = import ./lib.nix { inherit pkgs nixosModule; };
  # Shared eval harness (tests/lib.nix) used by every test group.
  inherit (testLib) evalWithCollector;

  writeTokensFixture = pkgs.writeText "collector-test-write-tokens.yaml" ''
    tokens:
      - token: collector-test-write-token # test fixture, not real
  '';

  # Own messages only -- the raw list also carries unrelated base-NixOS
  # assertions (root fs, bootloader) the bare eval harness never satisfies.
  ownFailed =
    evaluated:
    lib.filter (lib.hasInfix "services.victoriaCollector") (
      map (a: a.message) (builtins.filter (a: !a.assertion) evaluated.config.assertions)
    );

  writeTokenFixture = pkgs.writeText "collector-test-write-token" "collector-test-write-token";

  # Fixtures for the cross-container tests below (the older tests in this
  # file inline the equivalent).
  twoWriteTokensFixture = pkgs.writeText "collector-test-two-write-tokens.yaml" ''
    tokens:
      - token: collector-test-write-token-a # test fixture, not real
      - token: collector-test-write-token-b # test fixture, not real
  '';
  writeTokenAFixture = pkgs.writeText "collector-test-write-token-a" "collector-test-write-token-a";
  writeTokenBFixture = pkgs.writeText "collector-test-write-token-b" "collector-test-write-token-b";

  # A stand-in gateway: records every request's Authorization header (/tmp/auth.log)
  # and its path with the header (/tmp/requests.log), answers 200 so Alloy's exporter
  # is satisfied.
  fakeGatewayModule =
    { pkgs, ... }:
    {
      systemd.services.fake-gateway = {
        wantedBy = [ "multi-user.target" ];
        before = [ "alloy.service" ];
        serviceConfig.ExecStart = pkgs.writers.writePython3 "fake-gateway" { } ''
          from http.server import BaseHTTPRequestHandler, HTTPServer


          class H(BaseHTTPRequestHandler):
              def do_POST(self):
                  n = int(self.headers.get("Content-Length", 0))
                  self.rfile.read(n)
                  auth = self.headers.get("Authorization", "NONE")
                  with open("/tmp/auth.log", "a") as f:
                      f.write(auth + "\n")
                  with open("/tmp/requests.log", "a") as f:
                      f.write(self.path + " " + auth + "\n")
                  self.send_response(200)
                  self.send_header("Content-Length", "0")
                  self.end_headers()


          HTTPServer(("127.0.0.1", 4210), H).serve_forever()
        '';
      };
    };

  # SAN for the container hostname "stack": Alloy verifies the gateway's
  # certificate against this CA, so the name must match what the collector
  # dials.
  stackSelfSignedCert =
    pkgs.runCommand "collector-test-stack-self-signed-cert" { nativeBuildInputs = [ pkgs.openssl ]; }
      ''
        mkdir -p $out
        openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
          -subj "/CN=stack" -addext "subjectAltName=DNS:stack" \
          -keyout $out/key.pem -out $out/cert.pem
      '';

  # The stack side every new cross-container test needs: a gateway
  # reachable from the other containers, accepting the write tokens above.
  mkStackContainer =
    {
      services,
      tokensFile ? writeTokensFixture,
      extra ? { },
    }:
    {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = services // {
        vmauth = {
          writeTokensFile = "${tokensFile}";
          ipAddress = "0.0.0.0";
          port = 4204;
        };
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    }
    // extra;

  httpsEvaluated = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    inherit (pkgs) system;
    modules = [
      collectorModule
      {
        system.stateVersion = lib.trivial.release;
        services.victoriaCollector = {
          logs.enable = true;
          journaldWriteEndpoint = "https://victoria-stack.example.invalid:4204";
          hostType = "server";
        };
      }
    ];
  };
  # --- tenant write tokens (examples/tenant-fleet.nix) ---

  # Gateway-side token file: one write token per tenant host, one tenant-less.
  tenantWriteTokensFixture = pkgs.writeText "collector-test-tenant-write-tokens.yaml" ''
    tokens:
      - token: collector-test-tenant-a-write # gitleaks:allow
        tenant: a
      - token: collector-test-tenant-b-write # gitleaks:allow
        tenant: b
      - token: collector-test-plain-write # gitleaks:allow
  '';
  tenantReadTokensFixture = pkgs.writeText "collector-test-tenant-read-tokens.yaml" ''
    tokens:
      - token: collector-test-tenant-a-read # gitleaks:allow
        tenant: a
      - token: collector-test-tenant-b-read # gitleaks:allow
        tenant: b
      - token: collector-test-plain-read # gitleaks:allow
  '';
  tenantAWriteFile = pkgs.writeText "collector-test-tenant-a-write" "collector-test-tenant-a-write";
  tenantBWriteFile = pkgs.writeText "collector-test-tenant-b-write" "collector-test-tenant-b-write";

  mkTenantStack =
    { metrics }:
    {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        logs.enable = true;
        metrics.enable = metrics;
        tenants = {
          a.accountId = 1;
          b.accountId = 2;
        };
        vmauth = {
          writeTokensFile = "${tenantWriteTokensFixture}";
          readTokensFile = "${tenantReadTokensFixture}";
          ipAddress = "0.0.0.0";
          port = 4204;
        };
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

  # Rows of a logs query through vmauth's read tier with a given read token.
  tenantReadPython = ''
    import json
    import shlex


    def read_rows(token, query):
        out = stack.succeed(
            "curl -s -w '\\n%{http_code}' -X POST "
            f"-H {shlex.quote('Authorization: Bearer ' + token)} "
            f"--data-urlencode {shlex.quote('query=' + query)} "
            "http://127.0.0.1:4204/logs/select/logsql/query"
        )
        body, code = out.rsplit("\n", 1)
        assert code.strip() == "200", (token, code, body)
        return [json.loads(l)["_msg"] for l in body.splitlines() if l.strip()]
  '';

in
{
  # Two separate containers: one ships real telemetry over the network to the
  # other's vmauth gateway, end to end. nixpkgs' own containers.nix framework
  # self-test only proves container<->container networking in the abstract
  # (docs/decisions/0004).
  metrics-roundtrip-across-containers = pkgs.testers.nixosTest {
    name = "victoria-collector-metrics-roundtrip-across-containers";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        # vmauth's ipAddress defaults to loopback-only (a deliberate
        # security default, docs/architecture.md) -- a genuinely remote
        # collector (this test's whole point: two separate containers)
        # can never reach a loopback-bound vmauth at all: without this, every
        # export attempt times out with "context deadline exceeded" even though
        # ping and name resolution work.
        vmauth.ipAddress = "0.0.0.0";
        vmauth.port = 4204;
      };
      # This module never opens any firewall port itself (deliberately
      # infrastructure-agnostic, same reasoning as having no ACME/TLS
      # opinion) -- a real remote-collector deployment needs the
      # operator to open this themselves, so the test needs to too.
      # ipAddress alone is not enough: with the default firewall still
      # active the export still times out ("context deadline exceeded").
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(collector, "alloy.service")

      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")

      # Confirm basic reachability first (same pattern nixpkgs' own
      # framework self-test uses: hostname-based ping across containers
      # sharing a vlan).
      collector.wait_until_succeeds("ping -c 1 stack")

      # Alloy's own host-metrics scrape + OTLP export happens on its own
      # schedule (batch processor default interval) -- wait for the
      # collector's own host metric to actually arrive and become
      # queryable on the stack side, rather than assuming a fixed sleep
      # is enough. Queried directly against vmselect's loopback port (no
      # credential needed there -- only vmauth gates access; the metric reaching
      # the backend AT ALL through vmauth's authenticated write path is
      # the actual thing this test cares about).
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=120,
      )
    '';
  };

  # Same cross-container shape as metrics-roundtrip-across-containers,
  # for logs -- systemd-journal-upload (not Alloy) is the real client
  # here, carrying the write token via its own Header= drop-in
  # (config.nix), shipping the native systemd journal export wire
  # format, not jsonline/OTLP.
  logs-roundtrip-across-containers = pkgs.testers.nixosTest {
    name = "victoria-collector-logs-roundtrip-across-containers";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        logs.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        vmauth.ipAddress = "0.0.0.0";
        vmauth.port = 4204;
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "victorialogs.service")
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)

      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")

      collector.wait_until_succeeds("ping -c 1 stack")

      # A distinctive marker message, shipped through the real journal
      # (not synthesized at the HTTP layer) -- confirms the whole real
      # path: logger -> journald -> systemd-journal-upload (carrying the
      # write token) -> vmauth -> victorialogs.
      collector.succeed(
          "logger --tag victoria-collector-test 'victoria_stack_collector_logs_roundtrip_marker'"
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4202/select/logsql/query' "
          "-d 'query=victoria_stack_collector_logs_roundtrip_marker' "
          "| grep victoria_stack_collector_logs_roundtrip_marker > /dev/null",
          timeout=120,
      )
    '';
  };

  # systemd-journal-upload retries by design while the gateway is unreachable
  # (startLimitIntervalSec = 0), so a slow gateway must not look "broken" to
  # wait_active. The script starts vmauth only after the uploader has restarted
  # three times, which makes the flaky timing of the boot tests deterministic.
  logs-uploader-retries-until-gateway-is-up = pkgs.testers.nixosTest {
    name = "victoria-collector-logs-uploader-retries-until-gateway-is-up";

    containers.stack =
      { lib, ... }:
      {
        virtualisation.vlans = [ 1 ];
        imports = [
          stackModule
          testLib.testStartupTimeouts
        ];
        services.victoriaStack = {
          logs.enable = true;
          vmauth.writeTokensFile = "${writeTokensFixture}";
          vmauth.ipAddress = "0.0.0.0";
          vmauth.port = 4204;
        };
        networking.firewall.allowedTCPPorts = [ 4204 ];
        systemd.services.vmauth.wantedBy = lib.mkForce [ ]; # started by the test script, late
      };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()

      # Hold the gateway down until the uploader sits between two retries,
      # three restarts in -- the state the boot tests meet when they wait on
      # the stack first and the uploader has been retrying meanwhile.
      uploader = "systemd-journal-upload.service"
      collector.wait_until_succeeds(
          f"test \"$(systemctl show -p NRestarts --value {uploader})\" -ge 3 "
          f"&& test \"$(systemctl show -p SubState --value {uploader})\" = auto-restart",
          timeout=120,
      )
      stack.succeed("systemctl start --no-block vmauth.service")

      wait_active(collector, uploader, max_restarts=None)
      wait_active(stack, "vmauth.service")
    '';
  };

  # Same cross-container shape again, for traces -- Alloy's own local
  # OTLP receiver (config.alloy.nix, tied to traces.enable) is the real
  # ingress here: a real OTLP/HTTP payload sent to the collector's own
  # receiver port, forwarded by Alloy's configured exporter (carrying the
  # write token) to the stack's vmauth, landing in victoriatraces.
  traces-roundtrip-across-containers = pkgs.testers.nixosTest {
    name = "victoria-collector-traces-roundtrip-across-containers";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        traces.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        vmauth.ipAddress = "0.0.0.0";
        vmauth.port = 4204;
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        traces.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "victoriatraces.service")
      wait_active(collector, "alloy.service")
      collector.wait_for_open_port(4318)

      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")

      collector.wait_until_succeeds("ping -c 1 stack")

      collector.succeed(
          "now=$(date +%s%N); "
          "payload=$(cat <<JSON\n"
          "{\"resourceSpans\":[{\"resource\":{\"attributes\":["
          "{\"key\":\"service.name\",\"value\":{\"stringValue\":\"victoria_stack_collector_traces_roundtrip_service\"}}"
          "]},\"scopeSpans\":[{\"spans\":[{"
          "\"traceId\":\"00000000000000000000000000000004\","
          "\"spanId\":\"0000000000000004\","
          "\"name\":\"victoria_stack_collector_traces_roundtrip_span\","
          "\"kind\":1,"
          "\"startTimeUnixNano\":\"$now\","
          "\"endTimeUnixNano\":\"$now\""
          "}]}]}]}\nJSON\n); "
          "curl -sf -X POST -H 'Content-Type: application/json' --data-binary \"$payload\" "
          "'http://127.0.0.1:4318/v1/traces'"
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4203/select/jaeger/api/services' "
          "| grep victoria_stack_collector_traces_roundtrip_service > /dev/null",
          timeout=120,
      )
    '';
  };

  # A trailing slash on writeEndpoint must not build `//opentelemetry/...`
  # export paths; telemetry must arrive regardless.
  trailing-slash-write-endpoint-roundtrip = pkgs.testers.nixosTest {
    name = "victoria-collector-trailing-slash-write-endpoint";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        traces.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        vmauth.ipAddress = "0.0.0.0";
        vmauth.port = 4204;
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        traces.enable = true;
        writeEndpoint = "http://stack:4204/";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(stack, "victoriatraces.service")
      wait_active(collector, "alloy.service")
      collector.wait_for_open_port(4318)
      for m in (stack, collector):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")

      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      assert "//opentelemetry" not in config_text.replace("http://", ""), config_text

      collector.succeed(
          "now=$(date +%s%N); "
          "payload=$(cat <<JSON\n"
          "{\"resourceSpans\":[{\"resource\":{\"attributes\":["
          "{\"key\":\"service.name\",\"value\":{\"stringValue\":\"victoria_trailing_slash_service\"}}"
          "]},\"scopeSpans\":[{\"spans\":[{"
          "\"traceId\":\"00000000000000000000000000000005\","
          "\"spanId\":\"0000000000000005\","
          "\"name\":\"victoria_trailing_slash_span\","
          "\"kind\":1,"
          "\"startTimeUnixNano\":\"$now\","
          "\"endTimeUnixNano\":\"$now\""
          "}]}]}]}\nJSON\n); "
          "curl -sf -X POST -H 'Content-Type: application/json' --data-binary \"$payload\" "
          "'http://127.0.0.1:4318/v1/traces'"
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4203/select/jaeger/api/services' "
          "| grep victoria_trailing_slash_service > /dev/null",
          timeout=120,
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=120,
      )
    '';
  };

  # Eval-level: every consumer of writeEndpoint (both Alloy exporters and the
  # journal uploader) sees the same slash-free base.
  write-endpoint-trailing-slashes-are-normalised =
    pkgs.runCommand "collector-write-endpoint-normalised" { }
      (
        let
          render =
            endpoint:
            let
              evaluated = evalWithCollector {
                services.victoriaCollector = {
                  metrics.enable = true;
                  traces.enable = true;
                  logs.enable = true;
                  writeEndpoint = endpoint;
                  writeTokenFile = "${writeTokenFixture}";
                  hostType = "server";
                };
              };
            in
            {
              alloy = evaluated.config.environment.etc."alloy/config.alloy".text;
              uploadUrl = evaluated.config.services.journald.upload.settings.Upload.URL;
            };
          check =
            endpoint:
            let
              r = render endpoint;
            in
            lib.optional (
              !lib.hasInfix ''endpoint = "http://h:4204/opentelemetry"'' r.alloy
            ) "${endpoint}: metrics exporter endpoint"
            ++ lib.optional (
              !lib.hasInfix ''endpoint = "http://h:4204/insert/opentelemetry"'' r.alloy
            ) "${endpoint}: traces exporter endpoint"
            ++ lib.optional (
              r.uploadUrl != "http://h:4204/insert/journald"
            ) "${endpoint}: journal upload URL (${r.uploadUrl})";
          failures = lib.concatMap check [
            "http://h:4204"
            "http://h:4204/"
            "http://h:4204//"
          ];
        in
        if failures == [ ] then
          "echo OK > $out"
        else
          throw "writeEndpoint was not normalised for: ${builtins.toJSON failures}"
      );

  per-signal-toggles-independent = pkgs.testers.nixosTest {
    name = "victoria-collector-per-signal-toggles-independent";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        # metrics/traces deliberately left disabled.
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      # Alloy itself must not even be enabled when only logs is on
      # (needsAlloyOtlp = metrics.enable || traces.enable in config.nix).
      collector.fail("systemctl status alloy.service")
    '';
  };

  # needsAlloyOtlp is an OR across metrics/traces -- the check above only
  # exercises the "both off" side. This confirms traces alone is
  # sufficient on its own (not just in combination with metrics, as
  # metrics-roundtrip-across-containers happens to test).
  traces-alone-enables-alloy = pkgs.testers.nixosTest {
    name = "victoria-collector-traces-alone-enables-alloy";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        traces.enable = true;
        # metrics/logs deliberately left disabled.
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      assert "otlp" in config_text
      assert "traces" in config_text
    '';
  };

  # writeTokenFile is optional (only a gateway with requireAuthForWrites needs
  # it). An otelcol.auth.bearer block fed by an unset VICTORIA_WRITE_TOKEN
  # passes `alloy validate` but panics Alloy at its first export, so the block
  # and the exporters' `auth =` lines must exist only with a token file. A real
  # boot against an open gateway is the proof; validate alone hid the panic.
  alloy-without-a-write-token-survives-and-delivers = pkgs.testers.nixosTest {
    name = "victoria-collector-alloy-without-a-write-token";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        traces.enable = true;
        vmauth = {
          requireAuthForWrites = false;
          ipAddress = "0.0.0.0";
          port = 4204;
        };
      };
      networking.firewall.allowedTCPPorts = [ 4204 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        traces.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = null;
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(stack, "victoriatraces.service")
      wait_active(collector, "alloy.service")
      collector.wait_for_open_port(4318)

      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")

      collector.succeed(
          "now=$(date +%s%N); "
          "payload=$(cat <<JSON\n"
          "{\"resourceSpans\":[{\"resource\":{\"attributes\":["
          "{\"key\":\"service.name\",\"value\":{\"stringValue\":\"victoria_stack_collector_no_token_service\"}}"
          "]},\"scopeSpans\":[{\"spans\":[{"
          "\"traceId\":\"00000000000000000000000000000005\","
          "\"spanId\":\"0000000000000005\","
          "\"name\":\"victoria_stack_collector_no_token_span\","
          "\"kind\":1,"
          "\"startTimeUnixNano\":\"$now\","
          "\"endTimeUnixNano\":\"$now\""
          "}]}]}]}\nJSON\n); "
          "curl -sf -X POST -H 'Content-Type: application/json' --data-binary \"$payload\" "
          "'http://127.0.0.1:4318/v1/traces'"
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=180,
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4203/select/jaeger/api/services' "
          "| grep victoria_stack_collector_no_token_service > /dev/null",
          timeout=180,
      )
      # The panic kills the process, so a restart means it came back.
      wait_active(collector, "alloy.service", max_restarts=1)
      collector.succeed("test \"$(systemctl show -p NRestarts --value alloy.service)\" = 0")
      collector.fail("grep -q otelcol.auth.bearer /etc/alloy/config.alloy")
      collector.fail("grep -qE '^ *auth ' /etc/alloy/config.alloy")
    '';
  };

  # Counterpart to the boot test: the auth block and both `auth =` lines are
  # there exactly when a token file is configured.
  alloy-auth-block-follows-the-token-file =
    pkgs.runCommand "alloy-auth-block-follows-the-token-file" { }
      (
        let
          configFor =
            tokenFile:
            (evalWithCollector {
              services.victoriaCollector = {
                metrics.enable = true;
                traces.enable = true;
                writeEndpoint = "http://127.0.0.1:4204";
                writeTokenFile = tokenFile;
                hostType = "server";
              };
            }).config.environment.etc."alloy/config.alloy".text;
          count = needle: text: builtins.length (lib.splitString needle text) - 1;
          noToken = configFor null;
          withToken = configFor "/run/secrets/write-token";
        in
        if
          count "otelcol.auth.bearer" noToken == 0
          && count "otelcol.auth.bearer \"write_token\"" withToken == 1
          && count "otelcol.auth.bearer.write_token.handler" withToken == 2
        then
          "echo OK > $out"
        else
          throw "the auth block does not follow writeTokenFile"
      );

  # A scheme-less endpoint passes eval and dies in `alloy run`; a query string or
  # fragment lands in the middle of the request path. An unset one must give a
  # specific message, not NixOS's bare "accessed but has no value defined".
  write-endpoint-is-validated = pkgs.runCommand "write-endpoint-is-validated" { } (
    let
      failing =
        module:
        ownFailed (evalWithCollector {
          services.victoriaCollector = {
            hostType = "server";
          }
          // module;
        });
      fires = sub: module: lib.any (lib.hasInfix sub) (failing module);
      metrics = endpoint: {
        metrics.enable = true;
        writeEndpoint = endpoint;
      };
      logs = extra: { logs.enable = true; } // extra;

      mustFire = [
        (fires "writeEndpoint must start with" (metrics "host:8443"))
        (fires "writeEndpoint must start with" (metrics "ftp://host:8443"))
        (fires "writeEndpoint must start with" (metrics "//host:8443"))
        (fires "writeEndpoint must not contain" (metrics "http://host:1?x=1"))
        (fires "writeEndpoint must not contain" (metrics "http://host:1#frag"))
        (fires "journaldWriteEndpoint must start with" (logs {
          writeEndpoint = "http://host:1";
          journaldWriteEndpoint = "host:1";
        }))
        (fires "journaldWriteEndpoint must not contain" (logs {
          writeEndpoint = "http://host:1";
          journaldWriteEndpoint = "http://host:1?x=1";
        }))
        (fires "writeEndpoint is required" { metrics.enable = true; })
        (fires "writeEndpoint is required" { traces.enable = true; })
        (fires "writeEndpoint is required" (logs { }))
      ];
      mustNotFire = [
        (fires "writeEndpoint" (metrics "http://host:8443"))
        (fires "writeEndpoint" (metrics "https://host"))
        (fires "writeEndpoint" (metrics "HTTPS://host:8443/"))
        (fires "writeEndpoint" (metrics "http://host:8443/base/path"))
        # Logs alone only need the endpoint the uploader is pointed at.
        (fires "writeEndpoint" (logs {
          journaldWriteEndpoint = "http://host:1";
        }))
        # Nothing enabled: nothing needs an endpoint.
        (fires "writeEndpoint" { })
      ];
    in
    if lib.all (x: x) mustFire && !(lib.any (x: x) mustNotFire) then
      "echo OK > $out"
    else
      throw "writeEndpoint validation wrong: mustFire=${builtins.toJSON mustFire} mustNotFire=${builtins.toJSON mustNotFire}"
  );

  # A relative path makes both path units refuse to load ("path is not absolute")
  # and the credential is looked up in the credential store, so nothing starts the
  # consumers and nothing says why. `%` is a systemd specifier; `:` is legal
  # (LoadCredential= splits ID:PATH at the first colon).
  write-token-file-must-be-an-absolute-path =
    pkgs.runCommand "write-token-file-must-be-an-absolute-path" { }
      (
        let
          failing =
            value:
            ownFailed (evalWithCollector {
              services.victoriaCollector = {
                hostType = "server";
                writeTokenFile = value;
              };
            });
          fires =
            value: lib.any (lib.hasInfix "services.victoriaCollector.writeTokenFile must") (failing value);
          mustFire = map fires [
            "token"
            "./token"
            ""
            "/run/s/cert %h"
            "/run/secrets/a b"
            "/run/secrets/a\nb"
            "/run/secrets/a\tb"
          ];
          mustNotFire = map fires [
            null
            "/run/secrets/write-token"
            "/run/secrets/my_write-token.v2"
            # systemd splits LoadCredential=ID:PATH at the first colon only.
            "/run/secrets/a:b"
            "/run/secrets/a:b:c.token"
          ];
        in
        if lib.all (x: x) mustFire && !(lib.any (x: x) mustNotFire) then
          "echo OK > $out"
        else
          throw "writeTokenFile validation wrong: mustFire=${builtins.toJSON mustFire} mustNotFire=${builtins.toJSON mustNotFire}"
      );

  # Every other collector path option that reaches a systemd setting verbatim:
  # `%` is a specifier (LoadCredential, ReadWritePaths, tmpfiles `d`) and
  # whitespace splits those lists/rules; `:` is legal everywhere (LoadCredential=
  # splits ID:PATH at the first colon).
  collector-path-options-reject-systemd-special-characters =
    pkgs.runCommand "collector-path-options-reject-systemd-special-characters" { }
      (
        let
          options = [
            {
              name = "alloy.tlsCaFile";
              set = value: { alloy.tlsCaFile = value; };
            }
            {
              name = "trustedCertificateFile";
              set = value: { trustedCertificateFile = value; };
            }
            {
              name = "queue.directory";
              set = value: { queue.directory = value; };
            }
          ];
          fires =
            o: value:
            lib.any (lib.hasInfix "services.victoriaCollector.${o.name} must") (
              ownFailed (evalWithCollector {
                services.victoriaCollector = {
                  hostType = "server";
                }
                // o.set value;
              })
            );
          always = [
            "/run/s/cert %h"
            "/run/secrets/a b"
            "/run/secrets/a\nb"
            "/run/secrets/a\tb"
          ];
          rejected = _: always;
          accepted = _: [
            "/run/secrets/my_ca-bundle.v2.pem"
            "/var/lib/alloy"
            "/var/lib/alloy/queue"
            "/srv/data/nested/dir"
            "/srv/a:b"
            "/run/secrets/a:b:c.pem"
          ];
          wrongRejects = lib.concatMap (
            o: map (v: "${o.name} must reject ${builtins.toJSON v}") (lib.filter (v: !(fires o v)) (rejected o))
          ) options;
          wrongAccepts = lib.concatMap (
            o: map (v: "${o.name} must accept ${builtins.toJSON v}") (lib.filter (fires o) (accepted o))
          ) options;
          # An unset tlsCaFile is not a violation (the other two always have a value).
          wrongNull = lib.optional (fires (lib.head options) null) "alloy.tlsCaFile null must pass";
        in
        if wrongRejects == [ ] && wrongAccepts == [ ] && wrongNull == [ ] then
          "echo OK > $out"
        else
          throw "collector path-option validation wrong: ${
            builtins.toJSON (wrongRejects ++ wrongAccepts ++ wrongNull)
          }"
      );

  # Empty capability set everywhere, except the oneshot that changes a file's
  # group (a real boot proves it needs CAP_CHOWN: "" made it fail) and the restart
  # helper, which reads root-only files and other units' credential copies.
  collector-oneshots-drop-capabilities = pkgs.runCommand "collector-oneshots-drop-capabilities" { } (
    let
      units =
        (evalWithCollector {
          services.victoriaCollector = {
            logs.enable = true;
            metrics.enable = true;
            hostType = "server";
            writeEndpoint = "http://127.0.0.1:4204";
            writeTokenFile = "/run/secrets/token";
          };
        }).config.systemd.services;
      caps = n: units.${n}.serviceConfig.CapabilityBoundingSet;
      checks = {
        "token file start helper: none" = caps "victoria-collector-write-token-appeared" == "";
        "token file restart helper: only CAP_DAC_READ_SEARCH" =
          caps "victoria-collector-write-token-restart" == [ "CAP_DAC_READ_SEARCH" ];
        "journal-upload token oneshot: only CAP_CHOWN" =
          caps "victoria-collector-journal-upload-token" == [ "CAP_CHOWN" ];
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "collector oneshot capabilities wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # Pure eval, no container boot needed: confirms the https:// branch of
  # journaldWriteEndpoint actually renders the client-cert-disabling + CA-bundle
  # settings it's supposed to (the roundtrip test above only ever uses a
  # plain http:// writeEndpoint).
  journal-upload-https-disables-client-cert =
    pkgs.runCommand "journal-upload-https-disables-client-cert" { }
      (
        let
          upload = httpsEvaluated.config.services.journald.upload.settings.Upload;
          checks = [
            (upload.ServerKeyFile == "-")
            (upload.ServerCertificateFile == "-")
            # The CA bundle reaches the DynamicUser unit as a credential,
            # not as a path whose ownership/permissions matter.
            (upload.TrustedCertificateFile == "/run/credentials/systemd-journal-upload.service/trusted-ca")
            (lib.elem "trusted-ca:/etc/ssl/certs/ca-certificates.crt" httpsEvaluated.config.systemd.services.systemd-journal-upload.serviceConfig.LoadCredential)
            (upload.URL == "https://victoria-stack.example.invalid:4204/insert/journald")
          ];
        in
        if builtins.all (x: x) checks then
          "echo OK > $out"
        else
          throw "journal-upload https:// branch did not render the expected settings: ${builtins.toJSON upload}"
      );

  # hostType is only needed where an Alloy pipeline exists to attach the
  # label (metrics/traces) -- logs-only must evaluate with it omitted.
  hostType-may-be-omitted-for-logs-only =
    pkgs.runCommand "hostType-may-be-omitted-for-logs-only" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              logs.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              writeTokenFile = "${writeTokenFixture}";
            };
          };
          failed = ownFailed evaluated;
          # Forcing the unit set proves the module's config evaluates with
          # hostType unset (the toplevel itself can't be forced: the bare
          # harness never satisfies base-NixOS root-fs/bootloader asserts).
          units = builtins.attrNames evaluated.config.systemd.services;
        in
        if failed == [ ] && units != [ ] then
          "echo OK > $out"
        else
          throw "logs-only collector without hostType should evaluate cleanly, got: ${builtins.toJSON failed}"
      );

  hostType-required-assertion-fires-for-metrics-and-traces =
    pkgs.runCommand "hostType-required-assertion-fires" { }
      (
        let
          failedFor =
            signal:
            ownFailed (evalWithCollector {
              services.victoriaCollector = {
                ${signal}.enable = true;
                writeEndpoint = "http://127.0.0.1:4204";
                writeTokenFile = "${writeTokenFixture}";
              };
            });
          fires =
            signal: lib.any (lib.hasInfix "services.victoriaCollector.hostType is required") (failedFor signal);
        in
        if fires "metrics" && fires "traces" then
          "echo OK > $out"
        else
          throw "expected the hostType-required assertion for metrics and traces; metrics=${builtins.toJSON (failedFor "metrics")} traces=${builtins.toJSON (failedFor "traces")}"
      );

  hostType-rejects-a-value-that-would-break-generated-alloy-syntax =
    pkgs.runCommand "hostType-rejects-unsafe-characters" { }
      (
        let
          hostTypeType = httpsEvaluated.options.services.victoriaCollector.hostType.type;
          # A double-quote would break out of the generated Alloy string
          # literal (value = "${cfg.hostType}"). A plain alphanumeric-ish
          # value must still be accepted.
          rejectsUnsafe = !(hostTypeType.check ''rack-1"infra'');
          acceptsSafe = hostTypeType.check "server";
        in
        if rejectsUnsafe && acceptsSafe then
          "echo OK > $out"
        else
          throw ''
            hostType must reject values containing characters that break
            generated Alloy syntax (e.g. a double-quote) while still
            accepting ordinary labels. rejectsUnsafe=${builtins.toJSON rejectsUnsafe}
            acceptsSafe=${builtins.toJSON acceptsSafe}
          ''
      );

  hostType-attribute-applies-to-traces-not-only-metrics =
    pkgs.runCommand "hostType-applies-to-traces" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              traces.enable = true;
              # metrics/logs deliberately left disabled -- isolates the
              # traces-only rendering path.
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          configText = evaluated.config.environment.etc."alloy/config.alloy".text;
        in
        if lib.hasInfix ''key    = "host_type"'' configText then
          "echo OK > $out"
        else
          throw ''
            hostType's own option doc promises a fleet-identification label
            that isn't scoped to metrics only -- but the traces-only
            rendered Alloy config has no host_type attribute anywhere.
          ''
      );

  # hostType's own option doc is explicit that this is NOT applied to
  # logs (intentional design -- that path goes through
  # systemd-journal-upload directly, with no Alloy pipeline to attach the
  # label in; config.nix's renderJournalUploadTokenHeader only ever renders
  # the Authorization bearer token). Checks both that no Alloy config is
  # rendered for a logs-only host (needsAlloyOtlp = metrics.enable
  # || traces.enable, config.nix) and that hostType has no other
  # mechanism to reach logs.
  hostType-is-genuinely-absent-for-logs-only =
    pkgs.runCommand "hostType-is-genuinely-absent-for-logs-only" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              logs.enable = true;
              # metrics/traces deliberately left disabled.
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          hasAlloyConfig = evaluated.config.environment.etc ? "alloy/config.alloy";
        in
        if !hasAlloyConfig then
          "echo OK > $out"
        else
          throw ''
            Expected no Alloy config to be rendered at all for a
            logs-only host (needsAlloyOtlp = metrics.enable ||
            traces.enable) -- hostType has no mechanism to reach logs,
            by design, so there should be nothing here for it to have
            reached.
          ''
      );

  alloy-tls-and-retry-options-are-inert-unless-configured =
    pkgs.runCommand "alloy-tls-and-retry-inert-unless-configured" { }
      (
        let
          unset = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              traces.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          set = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              traces.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
              alloy = {
                tlsCaFile = ./lib.nix; # in-repo fixture, content irrelevant
                tlsInsecureSkipVerify = true;
                retryOnFailure = {
                  initialInterval = "1s";
                  maxInterval = "10s";
                  maxElapsedTime = "1m";
                };
              };
            };
          };
          textUnset = unset.config.environment.etc."alloy/config.alloy".text;
          textSet = set.config.environment.etc."alloy/config.alloy".text;
          # How many of the 2 exporters (metrics + traces) actually got the
          # block -- counts occurrences rather than guessing exact
          # whitespace/formatting.
          countOccurrences = needle: haystack: (lib.length (lib.splitString needle haystack)) - 1;
          checks = {
            "no tls block when unset" = !(lib.hasInfix "tls {" textUnset);
            # A batch is retried for 12 h by default (the disk queue holds the data
            # meanwhile), so the block exists with ONLY that.
            "unset: retry block holds only max_elapsed_time = 12h" =
              lib.hasInfix "retry_on_failure {" textUnset
              && lib.hasInfix ''max_elapsed_time = "12h"'' textUnset
              && !(lib.hasInfix "initial_interval" textUnset)
              && !(lib.hasInfix "max_interval" textUnset);
            "insecure_skip_verify set on both exporters" =
              countOccurrences "insecure_skip_verify = true" textSet == 2;
            "ca_file set on both exporters" = countOccurrences "ca_file" textSet == 2;
            "ca_file points at alloy's credential, not the original path" =
              lib.hasInfix "/run/credentials/alloy.service/tls-ca" textSet && !(lib.hasInfix "lib.nix" textSet);
            "tlsCaFile staged via LoadCredential on alloy.service" = lib.any (lib.hasPrefix "tls-ca:") (
              set.config.systemd.services.alloy.serviceConfig.LoadCredential or [ ]
            );
            "no alloy credential when tlsCaFile is unset" =
              !(lib.any (lib.hasPrefix "tls-ca:") (
                unset.config.systemd.services.alloy.serviceConfig.LoadCredential or [ ]
              ));
            "initial_interval set on both exporters" =
              countOccurrences ''initial_interval = "1s"'' textSet == 2;
            "max_interval set on both exporters" = countOccurrences ''max_interval = "10s"'' textSet == 2;
            "max_elapsed_time set on both exporters" =
              countOccurrences ''max_elapsed_time = "1m"'' textSet == 2;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "alloy tls/retry_on_failure options broken: ${builtins.toJSON (builtins.attrNames failed)}\n${textSet}"
      );

  queue-directory-outside-statedir-gets-readwritepaths =
    pkgs.runCommand "queue-directory-outside-statedir-gets-readwritepaths" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
              queue.directory = "/mnt/bigdisk/alloy-queue";
            };
          };
          rwp = evaluated.config.systemd.services.alloy.serviceConfig.ReadWritePaths or [ ];
        in
        if lib.elem "/mnt/bigdisk/alloy-queue" rwp then
          "echo OK > $out"
        else
          throw ''
            queue.directory set outside alloy's own StateDirectory
            (/var/lib/alloy) must be added to ReadWritePaths -- DynamicUser
            implies ProtectSystem=strict, which blocks writes anywhere not
            explicitly allow-listed. ReadWritePaths was: ${builtins.toJSON rwp}
          ''
      );

  # The StateDirectory itself (with or without a trailing slash) is inside;
  # prefix look-alikes are outside.
  queue-directory-statedir-boundary = pkgs.runCommand "queue-directory-statedir-boundary" { } (
    let
      probe =
        dir: dynamicUser:
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
              queue.directory = dir;
              alloy.dynamicUser = dynamicUser;
            };
          };
          cfg = evaluated.config;
        in
        {
          warned = lib.any (lib.hasInfix "queue.directory") cfg.warnings;
          rwp = cfg.systemd.services.alloy.serviceConfig.ReadWritePaths or [ ];
          tmpfiles = lib.filter (lib.hasInfix "alloy") cfg.systemd.tmpfiles.rules;
        };
      inside = [
        "/var/lib/alloy"
        "/var/lib/alloy/"
        "/var/lib/alloy/queue"
      ];
      outside = [
        "/var/lib/alloyx"
        "/var/lib/alloy-other"
        "/srv/queue"
      ];
      insideOk =
        dir:
        let
          d = probe dir true;
          s = probe dir false;
        in
        !d.warned && d.rwp == [ ] && !s.warned && s.rwp == [ ] && s.tmpfiles == [ ];
      outsideOk =
        dir:
        let
          d = probe dir true;
          s = probe dir false;
        in
        d.warned && d.rwp != [ ] && s.rwp != [ ] && s.tmpfiles != [ ];
      bad = lib.filter (d: !insideOk d) inside ++ lib.filter (d: !outsideOk d) outside;
    in
    if bad == [ ] then
      "echo OK > $out"
    else
      throw "queue.directory StateDirectory boundary wrong for: ${builtins.toJSON bad}"
  );

  write-token-file-is-a-plain-string-not-a-nix-path =
    pkgs.runCommand "collector-write-token-file-is-a-plain-string" { }
      (
        let
          # Same bug class as vmauth's adminPasswordFile/readTokensFile/
          # writeTokensFile (tests/vmauth.nix) -- the identical
          # LoadCredential="write-token:${cfg.writeTokenFile}" interpolation
          # shape exists twice in config.nix (alloy.service and journal-upload's
          # oneshot). See docs/decisions/0020 (path -> str interpolation).
          actualType =
            httpsEvaluated.options.services.victoriaCollector.writeTokenFile.type.nestedTypes.elemType.name;
        in
        if actualType == "str" then
          "echo OK > $out"
        else
          throw ''
            victoriaCollector.writeTokenFile must be types.str, not
            types.path (actual type: ${actualType}) -- same eval-crash/
            Nix-store-secret-leak risk as vmauth's equivalent options.
          ''
      );

  # The journal-upload token oneshot renders a config drop-in directory,
  # which systemd treats as optional -- without an explicit `requires`,
  # systemd-journal-upload.service would start anyway on a failed render,
  # silently uploading unauthenticated.
  journal-upload-service-requires-its-token-render-oneshot =
    pkgs.runCommand "journal-upload-service-requires-its-token-render-oneshot" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              logs.enable = true;
              writeTokenFile = "${writeTokenFixture}";
              hostType = "server";
            };
          };
          requires = evaluated.config.systemd.services.systemd-journal-upload.requires or [ ];
        in
        if lib.elem "victoria-collector-journal-upload-token.service" requires then
          "echo OK > $out"
        else
          throw ''
            systemd-journal-upload.service must `requires` its own
            token-render oneshot -- a drop-in config directory under
            /run/systemd/<unit>.conf.d/ is optional to systemd (it does not
            fail the unit's start when absent), so a failed render would
            otherwise let the consuming unit start anyway, silently
            uploading unauthenticated.
          ''
      );

  # Alloy's web UI shows a component's evaluated arguments to any local user
  # unless they are secret-typed; otelcol.auth.headers' `value` is a plain
  # string, otelcol.auth.bearer's `token` is a secret.
  alloy-write-token-auth-is-secret-typed =
    pkgs.runCommand "alloy-write-token-auth-is-secret-typed" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              traces.enable = true;
              writeEndpoint = "http://stack:4204";
              writeTokenFile = "${writeTokenFixture}";
              hostType = "server";
            };
          };
          text = evaluated.config.environment.etc."alloy/config.alloy".text;
          handlerUses =
            lib.length (lib.splitString "auth     = otelcol.auth.bearer.write_token.handler" text) - 1;
        in
        if
          lib.hasInfix ''otelcol.auth.bearer "write_token"'' text
          && !(lib.hasInfix "otelcol.auth.headers" text)
          && handlerUses == 2
        then
          "echo OK > $out"
        else
          throw ''
            the write token must be handed to Alloy through otelcol.auth.bearer
            (secret-typed, shown as "(secret)" in the web UI) and BOTH exporters
            must use it; otelcol.auth.headers prints "Bearer <token>" to any
            local user. handler uses found: ${toString handlerUses}
          ''
      );

  # The token reaches Alloy as a systemd credential it reads itself; nothing renders
  # an EnvironmentFile for it, and path units (not a unit dependency) deal with the
  # file appearing late or changing.
  write-token-delivery-unit-shapes =
    let
      evalFor =
        module:
        (evalWithCollector {
          services.victoriaCollector = {
            writeEndpoint = "http://127.0.0.1:4204";
            writeTokenFile = "/run/secrets/write-token";
            hostType = "server";
          }
          // module;
        }).config;
      both = evalFor {
        metrics.enable = true;
        logs.enable = true;
      };
      metricsOnly = evalFor { metrics.enable = true; };
      logsOnly = evalFor { logs.enable = true; };
      noToken =
        (evalWithCollector {
          services.victoriaCollector = {
            metrics.enable = true;
            logs.enable = true;
            writeEndpoint = "http://127.0.0.1:4204";
            hostType = "server";
          };
        }).config;
      alloy = both.systemd.services.alloy;
      appeared = both.systemd.services.victoria-collector-write-token-appeared.serviceConfig;
      restarter = both.systemd.services.victoria-collector-write-token-restart.serviceConfig;
      startOf = c: c.systemd.services.victoria-collector-write-token-appeared.serviceConfig.ExecStart;
      restartOf = c: c.systemd.services.victoria-collector-write-token-restart.serviceConfig.ExecStart;
      systemctl = "${both.systemd.package}/bin/systemctl";
      text = both.environment.etc."alloy/config.alloy".text;
      mentions = lib.hasInfix;
      checks = {
        "alloy loads the token as a credential" =
          lib.elem "write-token:/run/secrets/write-token" alloy.serviceConfig.LoadCredential;
        "alloy has no EnvironmentFile" = !(alloy.serviceConfig ? EnvironmentFile);
        "alloy does not depend on a render oneshot" =
          !(lib.any (mentions "write-token") (
            (alloy.requires or [ ]) ++ (alloy.wants or [ ]) ++ (alloy.after or [ ])
          ));
        "no alloy render oneshot exists" = !(both.systemd.services ? victoria-collector-alloy-write-token);
        "alloy validates the file before starting" = lib.length alloy.serviceConfig.ExecStartPre == 1;
        "alloy start is skipped while the file is missing" =
          alloy.unitConfig.ConditionPathExists == "/run/secrets/write-token";
        "the config reads the credential, secret-typed" =
          mentions ''filename  = "/run/credentials/alloy.service/write-token"'' text
          && mentions "is_secret = true" text
          && !(mentions "sys.env" text);
        "start helper: path exists" =
          both.systemd.paths.victoria-collector-write-token-appeared.pathConfig.PathExists
          == "/run/secrets/write-token";
        "start helper: stays active, so the path unit does not re-trigger" =
          appeared.RemainAfterExit == true;
        "start helper: starts both consumers without blocking" =
          startOf both == "${systemctl} start --no-block alloy.service systemd-journal-upload.service";
        "restart watcher: path changed" =
          both.systemd.paths.victoria-collector-write-token-watch.pathConfig.PathChanged
          == "/run/secrets/write-token";
        "restart helper: starts the uploader when its token render failed" =
          lib.length (lib.toList restarter.ExecStart) == 2
          && lib.length (lib.toList (restartOf metricsOnly)) == 1;
        "metrics only: only alloy is started" =
          startOf metricsOnly == "${systemctl} start --no-block alloy.service";
        "logs only: only the uploader is started" =
          startOf logsOnly == "${systemctl} start --no-block systemd-journal-upload.service"
          && lib.length (lib.toList (restartOf logsOnly)) == 2;
        "a timer runs the restart helper" =
          both.systemd.timers.victoria-collector-write-token-restart.wantedBy == [ "timers.target" ];
        "no token file: no path units, no check" =
          !(noToken.systemd.paths ? victoria-collector-write-token-appeared)
          && !(noToken.systemd.paths ? victoria-collector-write-token-watch)
          && (noToken.systemd.services.alloy.serviceConfig.ExecStartPre or [ ]) == [ ]
          && !(noToken.systemd.services.alloy.unitConfig ? ConditionPathExists)
          && !(noToken.systemd.services ? victoria-collector-write-token-appeared);
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    pkgs.runCommand "write-token-delivery-unit-shapes" { } (
      if failed == { } then
        "echo OK > $out"
      else
        throw "write-token delivery unit shapes wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
    );

  # Which units the restart helper compares the token for: what loads it.
  write-token-restart-specs =
    let
      specFor =
        module:
        (evalWithCollector {
          services.victoriaCollector = {
            writeEndpoint = "http://127.0.0.1:4204";
            writeTokenFile = "/run/secrets/write-token";
            hostType = "server";
          }
          // module;
        }).config.systemd.services.victoria-collector-write-token-restart.serviceConfig;
      alloyLine = "alloy.service write-token /run/secrets/write-token";
      uploaderLine = "victoria-collector-journal-upload-token.service write-token /run/secrets/write-token";
    in
    pkgs.linkFarm "write-token-restart-specs" {
      both =
        testLib.mkSecretSpecCheck "restart-spec-both"
          (specFor {
            metrics.enable = true;
            logs.enable = true;
          })
          [
            alloyLine
            uploaderLine
          ];
      metrics-only = testLib.mkSecretSpecCheck "restart-spec-metrics" (specFor {
        metrics.enable = true;
      }) [ alloyLine ];
      logs-only = testLib.mkSecretSpecCheck "restart-spec-logs" (specFor {
        logs.enable = true;
      }) [ uploaderLine ];
    };

  alloy-web-ui-does-not-expose-the-write-token = pkgs.testers.nixosTest {
    name = "victoria-collector-alloy-ui-hides-token";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      wait_active(collector, "alloy.service")
      collector.wait_until_succeeds("curl -sf http://127.0.0.1:12345/-/ready")
      # The gateway still receives the credential (auth must not be dropped).
      collector.wait_until_succeeds(
          "grep -qx 'Bearer collector-test-write-token' /tmp/auth.log", timeout=120  # gitleaks:allow
      )
      # An unprivileged local user sees every component's evaluated arguments.
      ui = collector.succeed(
          "su nobody -s /bin/sh -c 'curl -sf http://127.0.0.1:12345/api/v0/web/components'"
      )
      assert "write_token" in ui, ui
      assert "collector-test-write-token" not in ui, ui  # gitleaks:allow
      for comp in [
          "otelcol.auth.bearer.write_token",
          # Negative guard: the module no longer uses otelcol.auth.headers (plain-string
          # value); a component by that name must not exist or leak the token.
          "otelcol.auth.headers.write_token",
          "local.file.write_token",
      ]:
          detail = collector.succeed(
              f"su nobody -s /bin/sh -c 'curl -s http://127.0.0.1:12345/api/v0/web/components/{comp}'"
          )
          assert "collector-test-write-token" not in detail, detail  # gitleaks:allow
      # The file component really is in the pipeline (its content shows as a secret).
      assert "(secret)" in collector.succeed(
          "su nobody -s /bin/sh -c 'curl -s http://127.0.0.1:12345/api/v0/web/components/local.file.write_token'"
      )
      # Not in the process arguments either, readable by any local user.
      pid = collector.succeed("systemctl show -p MainPID --value alloy.service").strip()
      cmdline = collector.succeed(f"su nobody -s /bin/sh -c 'cat /proc/{pid}/cmdline'")
      assert "collector-test-write-token" not in cmdline, cmdline  # gitleaks:allow
    '';
  };

  # Rotation is a restart, not a live swap: LoadCredential= hands each unit a copy
  # taken at its start. The path unit must notice an in-place write, a rename, and a
  # second replacement landing while the first restart is still running.
  alloy-picks-up-a-rotated-write-token = pkgs.testers.nixosTest {
    name = "victoria-collector-alloy-token-rotation";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/token 0600 root root - rotation-token-one\\n" # gitleaks:allow
      ];
      # Keeps the first restart in progress long enough to replace the file again.
      systemd.services.alloy.serviceConfig.ExecStartPre = lib.mkAfter [
        "${pkgs.coreutils}/bin/sleep 8"
      ];
      services.victoriaCollector = {
        metrics.enable = true;
        # Each token is waited for in a delivered scrape; Alloy's default 60 s
        # interval made that two ~50 s waits.
        metrics.scrapeInterval = "5s";
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "/var/lib/rotation/token";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      wait_active(collector, "alloy.service")
      wait_active(collector, "systemd-journal-upload.service", timeout=120, max_restarts=None)
      collector.wait_for_unit("victoria-collector-write-token-watch.path")

      def wait_delivered(path_prefix, token):
          # The uploader only sends when there is something new to send.
          collector.wait_until_succeeds(
              f"logger -t rotation-test tick; grep -q '^{path_prefix}.* Bearer {token}$' /tmp/requests.log",
              timeout=120,
          )

      wait_delivered("/opentelemetry/v1/metrics", "rotation-token-one")  # gitleaks:allow
      wait_delivered("/insert/journald", "rotation-token-one")  # gitleaks:allow

      def invocation():
          return collector.succeed("systemctl show -p InvocationID --value alloy.service").strip()

      first = invocation()
      # In place, the way a secret manager that rewrites its file does it.
      collector.succeed("printf 'rotation-token-two\\n' > /var/lib/rotation/token")  # gitleaks:allow
      collector.wait_until_succeeds(
          "systemctl show -p ActiveState --value alloy.service | grep -x activating > /dev/null", timeout=60
      )
      assert invocation() != first, "Alloy was not restarted by the in-place write"
      # The first restart is still running: replace by rename (a second generation).
      collector.succeed(
          "printf 'rotation-token-three\\n' > /var/lib/rotation/token.new"  # gitleaks:allow
          " && mv /var/lib/rotation/token.new /var/lib/rotation/token"
      )
      # Not wait_active: this second restart stops Alloy while it is still starting,
      # and systemd shows `failed (signal)` for an instant before the new start,
      # which wait_active takes for a crash loop. A real one fails the deliveries below.
      collector.wait_until_succeeds("systemctl is-active alloy.service", timeout=120)
      collector.succeed("rm /tmp/requests.log")
      wait_delivered("/opentelemetry/v1/metrics", "rotation-token-three")  # gitleaks:allow
      wait_delivered("/insert/journald", "rotation-token-three")  # gitleaks:allow
      # The last file written wins everywhere; nothing still sends an older one.
      collector.fail("grep -E 'rotation-token-(one|two)' /tmp/requests.log")
    '';
  };

  # The pre-start check, through the real unit: an unusable token file fails the start
  # with a message naming the option (and never the content), and a corrected file
  # heals it through the path unit.
  invalid-write-token-file-fails-alloy-start-clearly = pkgs.testers.nixosTest {
    name = "victoria-collector-invalid-write-token-file";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/invalid 0700 root root -"
        "f /var/lib/invalid/token 0600 root root - tokens:\\n  - token: invalid-token-one\\n" # gitleaks:allow
      ];
      services.victoriaCollector = {
        metrics.enable = true;
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "/var/lib/invalid/token";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      collector.wait_until_succeeds(
          "journalctl -b -u alloy.service --no-pager | grep 'services.victoriaCollector.writeTokenFile must hold exactly one line' > /dev/null",
          timeout=60,
      )
      collector.sleep(10)
      collector.fail("systemctl is-active alloy.service")
      # The message names the option and never the file's content.
      collector.fail("journalctl -b --no-pager | grep invalid-token-one > /dev/null")  # gitleaks:allow

      # Alloy retries the failed start (nixpkgs: Restart=always) until the file is
      # fixed; the watcher's try-restart reaches it between retries.
      collector.succeed("printf 'invalid-token-two\\n' > /var/lib/invalid/token")  # gitleaks:allow
      wait_active(collector, "alloy.service", timeout=120, max_restarts=None)
      collector.wait_until_succeeds("grep -q 'Bearer invalid-token-two' /tmp/auth.log", timeout=120)  # gitleaks:allow
      # The uploader's render oneshot failed too, which left the uploader dead
      # ("dependency failed", no Restart=): the restart helper brings it back.
      wait_active(collector, "systemd-journal-upload.service", timeout=120, max_restarts=None)
      collector.wait_until_succeeds(
          "logger -t invalid-test tick; grep -q '^/insert/journald.* Bearer invalid-token-two$' /tmp/requests.log",  # gitleaks:allow
          timeout=120,
      )
    '';
  };

  # Logs only, no Alloy: a token file that exists but is unusable at boot fails the
  # render oneshot, so the uploader never starts. Only the restart helper can heal
  # that (the start helper already ran); a unit stopped on purpose must stay stopped.
  logs-uploader-heals-after-a-bad-token-file = pkgs.testers.nixosTest {
    name = "victoria-collector-uploader-heals-bad-token";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/heal 0700 root root -"
        "f /var/lib/heal/token 0600 root root - tokens:\\n  - token: bad\\n" # gitleaks:allow
      ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "/var/lib/heal/token";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      collector.wait_for_unit("victoria-collector-write-token-watch.path")
      collector.wait_until_succeeds(
          "systemctl show -p ActiveState --value victoria-collector-journal-upload-token.service | grep -x failed > /dev/null",
          timeout=60,
      )
      collector.fail("systemctl is-active systemd-journal-upload.service")

      collector.succeed("printf 'heal-token-one\\n' > /var/lib/heal/token")  # gitleaks:allow
      wait_active(collector, "systemd-journal-upload.service", timeout=120, max_restarts=None)
      collector.wait_until_succeeds(
          "logger -t heal-test tick; grep -q '^/insert/journald.* Bearer heal-token-one$' /tmp/requests.log",  # gitleaks:allow
          timeout=120,
      )

      # Stopped on purpose (inactive, not failed): a later file change leaves it stopped.
      restarter = "victoria-collector-write-token-restart.service"
      collector.succeed("systemctl stop systemd-journal-upload.service")
      collector.succeed("printf 'heal-token-two\\n' > /var/lib/heal/token")  # gitleaks:allow
      collector.wait_until_succeeds(f"systemctl show -p ActiveState --value {restarter} | grep -x inactive > /dev/null")
      collector.sleep(5)
      state = collector.succeed("systemctl show -p ActiveState --value systemd-journal-upload.service").strip()
      assert state == "inactive", f"the uploader was started again after a file change: {state}"
    '';
  };

  # A unit the operator stopped on purpose is not the path units' to start again:
  # the file watcher only restarts what is already running (try-restart), and the
  # start helper is a RemainAfterExit oneshot, so an existing file never re-triggers it.
  deliberate-stop-survives-token-file-changes = pkgs.testers.nixosTest {
    name = "victoria-collector-deliberate-stop-survives-token-changes";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/token 0600 root root - stop-token-one\\n" # gitleaks:allow
      ];
      services.victoriaCollector = {
        metrics.enable = true;
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "/var/lib/rotation/token";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      wait_active(collector, "alloy.service", timeout=120)
      wait_active(collector, "systemd-journal-upload.service", timeout=120, max_restarts=None)
      collector.wait_for_unit("victoria-collector-write-token-watch.path")
      collector.wait_for_unit("victoria-collector-write-token-appeared.path")

      def prop(unit, name):
          return collector.succeed(f"systemctl show -p {name} --value {unit}").strip()

      appeared = "victoria-collector-write-token-appeared.service"
      restarter = "victoria-collector-write-token-restart.service"
      appeared_invocation = prop(appeared, "InvocationID")

      collector.succeed("systemctl stop alloy.service systemd-journal-upload.service")

      # Every kind of change: in place, rename, delete and recreate.
      collector.succeed("printf 'stop-token-two\\n' > /var/lib/rotation/token")  # gitleaks:allow
      collector.wait_until_succeeds(f"test -n \"$(systemctl show -p InvocationID --value {restarter})\"")
      collector.succeed(
          "printf 'stop-token-three\\n' > /var/lib/rotation/token.new"  # gitleaks:allow
          " && mv /var/lib/rotation/token.new /var/lib/rotation/token"
      )
      collector.succeed("rm /var/lib/rotation/token")
      collector.succeed("printf 'stop-token-four\\n' > /var/lib/rotation/token")  # gitleaks:allow
      # Let the watcher settle: its helper has to finish after the last change.
      collector.wait_until_succeeds(f"systemctl show -p ActiveState --value {restarter} | grep -x inactive > /dev/null")
      collector.sleep(5)
      for unit in ["alloy.service", "systemd-journal-upload.service"]:
          state = prop(unit, "ActiveState")
          assert state == "inactive", f"{unit} was started again after a file change: {state}"
      assert prop(appeared, "InvocationID") == appeared_invocation, (
          "the start helper ran again although the file existed all along"
      )
    '';
  };

  # The secret manager delivers the file after boot: Alloy's start is skipped by
  # ConditionPathExists and the uploader's render oneshot fails once; the path unit
  # then starts them, without polling and without a restart loop. Start attempts
  # are counted from the journal.
  late-write-token-starts-alloy-and-the-uploader = pkgs.testers.nixosTest {
    name = "victoria-collector-late-write-token";

    containers.collector = {
      imports = [
        collectorModule
        fakeGatewayModule
      ];
      systemd.tmpfiles.rules = [ "d /var/lib/late 0700 root root -" ];
      services.victoriaCollector = {
        metrics.enable = true;
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4210";
        writeTokenFile = "/var/lib/late/token";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      collector.wait_for_unit("fake-gateway.service")
      # About ten seconds after boot the file appears.
      collector.sleep(10)
      collector.fail("systemctl is-active alloy.service")
      collector.fail("systemctl is-active systemd-journal-upload.service")
      # Alloy's start is skipped (nixpkgs' Restart=always would otherwise retry
      # every couple of seconds), the uploader's token render failed once.
      collector.succeed("test \"$(systemctl show -p ConditionResult --value alloy.service)\" = no")
      starts = lambda unit: int(collector.succeed(
          f"journalctl -b -u {unit} -o cat --no-pager | awk '/^(Started|Finished|Failed to start) /{{n++}} END{{print n+0}}'"
      ))
      assert starts("alloy.service") == 0, "Alloy was started without its token file"
      assert starts("victoria-collector-journal-upload-token.service") == 1
      collector.succeed("printf 'late-token-one\\n' > /var/lib/late/token")  # gitleaks:allow

      wait_active(collector, "alloy.service", timeout=120, max_restarts=None)
      wait_active(collector, "systemd-journal-upload.service", timeout=120, max_restarts=None)
      def wait_delivered(path_prefix, token):
          # The uploader only sends when there is something new to send.
          try:
              collector.wait_until_succeeds(
                  f"logger -t late-test tick; grep -q '^{path_prefix}.* Bearer {token}$' /tmp/requests.log",
                  timeout=120,
              )
          except Exception:
              print(collector.execute("sort /tmp/requests.log | uniq -c | head -20")[1])
              raise

      wait_delivered("/opentelemetry/v1/metrics", "late-token-one")  # gitleaks:allow
      wait_delivered("/insert/journald", "late-token-one")  # gitleaks:allow

      # No loop: completed start attempts per unit (journal "Started"/"Finished"/"Failed to start" lines) stay small.
      for unit in ["alloy.service", "systemd-journal-upload.service"]:
          n = starts(unit)
          print(f"start attempts of {unit}: {n}")
          assert n <= 3, f"{unit} was started {n} times"
      assert starts("victoria-collector-journal-upload-token.service") <= 3
    '';
  };

  queue-option-takes-effect = pkgs.testers.nixosTest {
    name = "victoria-collector-queue-option";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
        queue = {
          maxSizeBytes = 123456789;
          directory = "/var/lib/alloy/custom-queue";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      assert "123456789" in config_text
      assert "/var/lib/alloy/custom-queue" in config_text
    '';
  };

  # Each queue option must work on its own, the other keeping its default, and
  # queue.maxSizeBytes must reach the traces exporter's own sending_queue block
  # (config.alloy.nix renders one per exporter).
  queue-max-size-bytes-alone-takes-effect = pkgs.testers.nixosTest {
    name = "victoria-collector-queue-max-size-bytes-alone";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
        queue.maxSizeBytes = 999999999;
        # queue.directory left at its default.
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      assert "999999999" in config_text
      assert "/var/lib/alloy/queue" in config_text, (
          "expected queue.directory's default to still render when only "
          "maxSizeBytes is overridden"
      )
    '';
  };

  queue-directory-alone-takes-effect = pkgs.testers.nixosTest {
    name = "victoria-collector-queue-directory-alone";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
        queue.directory = "/var/lib/alloy/directory-only-queue";
        # queue.maxSizeBytes left at its default (1GiB).
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      assert "/var/lib/alloy/directory-only-queue" in config_text
      assert "1073741824" in config_text, (
          "expected queue.maxSizeBytes's default (1GiB) to still render "
          "when only directory is overridden"
      )
    '';
  };

  queue-option-applies-to-traces-exporter-too = pkgs.testers.nixosTest {
    name = "victoria-collector-queue-option-traces-exporter";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        traces.enable = true;
        writeEndpoint = "http://127.0.0.1:4204";
        hostType = "server";
        queue.maxSizeBytes = 555555555;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      config_text = collector.succeed("cat /etc/alloy/config.alloy")
      # Both exporters render their own sending_queue block from the same
      # cfg.queue.maxSizeBytes -- with only traces enabled, this confirms
      # the traces exporter's own occurrence picks it up too, not just
      # the metrics one exercised by the tests above.
      assert config_text.count("555555555") >= 1, (
          "expected the traces exporter's sending_queue to render the "
          "overridden queue.maxSizeBytes"
      )
      assert 'otelcol.exporter.otlphttp "traces"' in config_text
    '';
  };

  # Same-host ordering: both services that export to a
  # (possibly co-located) vmauth gateway carry after/wants on it.
  # A plain unit name is a safe no-op on a collector-only host where
  # vmauth.service doesn't exist at all (systemd silently ignores an
  # After=/Wants= target with no matching unit).
  journal-upload-and-alloy-order-after-vmauth =
    pkgs.runCommand "journal-upload-and-alloy-order-after-vmauth" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              logs.enable = true;
              metrics.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          journalUpload = evaluated.config.systemd.services.systemd-journal-upload;
          alloy = evaluated.config.systemd.services.alloy;
          checks = {
            "journal-upload after vmauth" = lib.elem "vmauth.service" journalUpload.after;
            "journal-upload wants vmauth" = lib.elem "vmauth.service" journalUpload.wants;
            "alloy after vmauth" = lib.elem "vmauth.service" alloy.after;
            "alloy wants vmauth" = lib.elem "vmauth.service" alloy.wants;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "missing same-host ordering: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # Cross-host: a collector with an intermittent network
  # (e.g. a laptop) must retry systemd-journal-upload forever, never hit
  # a permanent start-limit stop requiring a manual `systemctl
  # reset-failed`. startLimitIntervalSec = 0 disables that ceiling
  # entirely (systemd.service(5)).
  journal-upload-start-limit-disabled = pkgs.runCommand "journal-upload-start-limit-disabled" { } (
    let
      evaluated = evalWithCollector {
        services.victoriaCollector = {
          logs.enable = true;
          writeEndpoint = "http://127.0.0.1:4204";
          hostType = "server";
        };
      };
      startLimit = evaluated.config.systemd.services.systemd-journal-upload.startLimitIntervalSec;
    in
    if startLimit == 0 then
      "echo OK > $out"
    else
      throw "expected systemd-journal-upload.service's startLimitIntervalSec to be 0 (disabled), got ${toString startLimit}"
  );

  # An explicit restartTriggers on
  # alloy.service, set to the SAME content nixpkgs' own alloy module
  # already tracks via its own reloadTriggers (nixos/modules/services/
  # monitoring/alloy.nix, wired to ExecReload = kill -SIGHUP), shadowed
  # that lighter mechanism and forced a full stop+start on every
  # collector config change instead. A hard restart drops the local OTLP receiver
  # (4317/4318) and host-metrics scraping for the duration, for a change
  # Alloy's own module is specifically designed to reload in place
  # instead. Uses nodes.machine (a real VM, not a container) --
  # specialisation + switch-to-configuration needs a full boot, the
  # mechanism nspawn containers don't support the same way.
  config-change-reloads-alloy-in-place-not-a-full-restart = pkgs.testers.nixosTest {
    name = "victoria-collector-alloy-reload-not-restart";

    nodes.machine =
      { lib, ... }:
      {
        imports = [ collectorModule ];
        services.victoriaCollector = {
          metrics.enable = true;
          writeEndpoint = "http://127.0.0.1:4204";
          hostType = "server-a";
        };
        specialisation.b.configuration = {
          services.victoriaCollector.hostType = lib.mkForce "server-b";
        };
      };

    testScript = ''
      ${testLib.waitActivePython}
      machine.start()
      wait_active(machine, "alloy.service")
      # "active" only means systemd forked the process: a SIGHUP (the
      # reload) before Alloy has installed its handler kills it outright,
      # which is what made this test flake under load. Wait until Alloy
      # itself reports ready.
      machine.wait_until_succeeds("curl -sf http://127.0.0.1:12345/-/ready")
      pid_before = machine.succeed("systemctl show -p MainPID --value alloy.service").strip()

      machine.succeed(
          "/run/current-system/specialisation/b/bin/switch-to-configuration test 2>&1"
      )
      machine.sleep(2)
      pid_after = machine.succeed("systemctl show -p MainPID --value alloy.service").strip()

      assert pid_before == pid_after, (
          f"expected alloy.service to reload in place (same MainPID) across "
          f"a hostType-only config change, not restart -- before={pid_before!r}, "
          f"after={pid_after!r}"
      )
    '';
  };

  # switch-to-configuration re-runs a RemainAfterExit oneshot whose unit file
  # changed (e.g. a nixpkgs bump changing the systemctl store path); for the
  # token start helper that must not start a unit the operator stopped.
  switch-keeps-deliberate-stop = pkgs.testers.nixosTest {
    name = "victoria-collector-switch-keeps-deliberate-stop";

    nodes.machine =
      { lib, ... }:
      {
        imports = [ collectorModule ];
        services.victoriaCollector = {
          metrics.enable = true;
          writeEndpoint = "http://127.0.0.1:4204";
          writeTokenFile = "${writeTokenFixture}";
          hostType = "server";
        };
        # Every switch also runs `systemctl start` on the active targets
        # (switch-to-configuration-ng), which starts a stopped alloy that
        # multi-user.target wants; the test would then pass only when the switch
        # lands before boot reaches multi-user.target. Dropping that want makes
        # the helper alloy's only starter, which is what the test isolates.
        systemd.services.alloy.wantedBy = lib.mkForce [ ];
        specialisation.changed-helper.configuration = {
          systemd.services.victoria-collector-write-token-appeared.environment.PROBE = "1";
        };
      };

    testScript = ''
      ${testLib.waitActivePython}
      machine.start()
      # Only the helper starts alloy here, so an active alloy means the helper's
      # start was already queued and cannot land after the stop below.
      wait_active(machine, "alloy.service")
      helper = "victoria-collector-write-token-appeared.service"
      machine.wait_for_unit(helper)
      show = lambda unit, prop: machine.succeed(f"systemctl show -p {prop} --value {unit}").strip()
      before = show(helper, "InvocationID")

      machine.succeed("systemctl stop alloy.service")
      machine.succeed(
          "/run/current-system/specialisation/changed-helper/bin/switch-to-configuration test 2>&1"
      )
      # A start the switch queued shows up as a job; none left means all settled.
      machine.wait_until_succeeds("test -z \"$(systemctl list-jobs --no-legend)\"")

      state = show("alloy.service", "ActiveState")
      assert state == "inactive", f"alloy.service was started by the switch although it was stopped on purpose: {state}"
      assert show(helper, "InvocationID") == before, "the start helper was re-run by the switch"
    '';
  };

  # Alloy's tls.ca_file / https:// path, for real: the gateway sits behind
  # a TLS-terminating nginx and the collector verifies it against the CA
  # (the existing alloy-tls-and-retry-options-are-inert-unless-configured
  # only string-matches the rendered config).
  metrics-roundtrip-over-verified-tls = pkgs.testers.nixosTest {
    name = "victoria-collector-metrics-roundtrip-over-verified-tls";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        # vmauth stays on its loopback default: only nginx is reachable.
      };
      services.nginx = {
        enable = true;
        virtualHosts."stack" = {
          onlySSL = true;
          sslCertificate = "${stackSelfSignedCert}/cert.pem";
          sslCertificateKey = "${stackSelfSignedCert}/key.pem";
          locations."/".proxyPass = "http://127.0.0.1:4204";
        };
      };
      networking.firewall.allowedTCPPorts = [ 443 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "https://stack";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
        alloy.tlsCaFile = "${stackSelfSignedCert}/cert.pem";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "nginx.service")
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(collector, "alloy.service")
      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")
      # network-online.target can be reached although the collector's own
      # address unit failed to start; the ping fails early and clearly
      # instead of the test timing out later.
      collector.wait_until_succeeds("ping -c 1 stack")

      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=120,
      )
      # The data really arrived over TLS, through nginx.
      stack.succeed("grep -q 'POST /opentelemetry/v1/metrics' /var/log/nginx/access.log")
    '';
  };

  # queue.directory outside alloy's own StateDirectory: Alloy must really
  # write its queue there (not just have the path in ReadWritePaths). The path
  # carries a colon: tmpfiles, ReadWritePaths= and Alloy all take it verbatim.
  queue-directory-outside-statedir-is-really-written = pkgs.testers.nixosTest {
    name = "victoria-collector-queue-directory-outside-statedir";

    containers.stack = mkStackContainer { services.metrics.enable = true; };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
        queue.directory = "/run/alloy-q:ueue-test";
        # A dynamic user cannot write outside its StateDirectory (nothing owns the
        # directory for it); a static user plus the module's tmpfiles rule can.
        alloy.dynamicUser = false;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(collector, "alloy.service")
      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")

      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=120,
      )
      collector.succeed("test -n \"$(ls -A /run/alloy-q:ueue-test)\"")
      # Owned by the static user, not world-writable.
      assert collector.succeed("stat -c '%U %a' /run/alloy-q:ueue-test").strip() == "alloy 750"
      # The sandbox a dynamic user would have implied is still in force.
      assert collector.succeed("systemctl show -p ProtectSystem --value alloy.service").strip() == "strict"
    '';
  };

  # All three signals on ONE collector, each with a real roundtrip.
  three-signals-roundtrip-from-one-collector = pkgs.testers.nixosTest {
    name = "victoria-collector-three-signals-one-collector";

    containers.stack = mkStackContainer {
      services = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
      };
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        metrics.scrapeInterval = "15s";
        logs.enable = true;
        traces.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
      # Stays "activating" for good: a notify service that never notifies.
      # Not wantedBy anything, so it cannot hold up boot.
      systemd.services.test-activating.serviceConfig = {
        Type = "notify";
        ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
        TimeoutStartSec = "infinity";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(stack, "victorialogs.service")
      wait_active(stack, "victoriatraces.service")
      wait_active(collector, "alloy.service")
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      collector.succeed("systemctl start --no-block test-activating.service")
      collector.wait_for_open_port(4318)
      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")

      collector.succeed("logger --tag victoria-collector-test 'victoria_stack_three_signals_log_marker'")
      collector.succeed(
          "now=$(date +%s%N); "
          "payload=$(cat <<JSON\n"
          "{\"resourceSpans\":[{\"resource\":{\"attributes\":["
          "{\"key\":\"service.name\",\"value\":{\"stringValue\":\"victoria_stack_three_signals_service\"}}"
          "]},\"scopeSpans\":[{\"spans\":[{"
          "\"traceId\":\"00000000000000000000000000000006\","
          "\"spanId\":\"0000000000000006\","
          "\"name\":\"victoria_stack_three_signals_span\","
          "\"kind\":1,"
          "\"startTimeUnixNano\":\"$now\","
          "\"endTimeUnixNano\":\"$now\""
          "}]}]}]}\nJSON\n); "
          "curl -sf -X POST -H 'Content-Type: application/json' --data-binary \"$payload\" "
          "'http://127.0.0.1:4318/v1/traces'"
      )

      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up' | grep '\"value\"' > /dev/null",
          timeout=120,
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4202/select/logsql/query' "
          "-d 'query=victoria_stack_three_signals_log_marker' "
          "| grep victoria_stack_three_signals_log_marker > /dev/null",
          timeout=120,
      )
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4203/select/jaeger/api/services' "
          "| grep victoria_stack_three_signals_service > /dev/null",
          timeout=120,
      )

      import json
      import time


      def poll(fn, what, timeout=240):
          deadline = time.time() + timeout
          last = None
          while time.time() < deadline:
              try:
                  last = fn()
                  if last:
                      return last
              except json.JSONDecodeError as e:  # half-written or not yet shipped: keep polling
                  last = repr(e)
              time.sleep(3)
          raise Exception(f"timed out waiting for {what}: last = {last!r}")


      def instant(query):
          rc, out = stack.execute(
              f"curl -sf -G http://127.0.0.1:4201/select/0/prometheus/api/v1/query --data-urlencode 'query={query}'"
          )
          assert rc == 0, out
          return json.loads(out)["data"]["result"]


      # node_systemd_unit_state is one-hot upstream (5 series per unit); the
      # pipeline must keep the one true datapoint, as a number, without the
      # `state` label. alloy.service is active (0), the notify unit activating (1).
      def one_series(unit, code):
          def check():
              series = instant(f'node_systemd_unit_state{{name="{unit}"}}')
              if len(series) != 1:
                  return None
              m = series[0]["metric"]
              assert "state" not in m, series
              assert m.get("host_type") == "server", series
              assert series[0]["value"][1] == str(code), f"{unit}: {series}"
              return series

          return check


      poll(one_series("alloy.service", 0), "alloy.service state series")
      poll(one_series("test-activating.service", 1), "activating state series")

      # Prometheus's scrape meta-metrics are renamed with an alloy_ prefix.
      for meta in (
          "up",
          "scrape_duration_seconds",
          "scrape_samples_scraped",
          "scrape_samples_post_metric_relabeling",
          "scrape_series_added",
      ):
          poll(lambda meta=meta: instant(f"alloy_{meta}"), f"alloy_{meta}")


      # host_type must land on the stored span, checked through the Jaeger API.
      def span_host_type():
          rc, out = stack.execute(
              "curl -sf http://127.0.0.1:4203/select/jaeger/api/traces/00000000000000000000000000000006"
          )
          if rc != 0:  # the span has not been stored yet: keep polling
              return False

          def walk(node):
              if isinstance(node, dict):
                  if node.get("key") == "host_type":
                      yield node.get("value")
                  for v in node.values():
                      yield from walk(v)
              elif isinstance(node, list):
                  for v in node:
                      yield from walk(v)

          return list(walk(json.loads(out))) == ["server"]


      poll(span_host_type, "host_type=server on the stored span")
    '';
  };

  # A fleet: two collectors with distinct hostType and distinct write
  # tokens shipping concurrently to one gateway.
  two-collectors-ship-distinguishable-series-concurrently = pkgs.testers.nixosTest {
    name = "victoria-collector-two-collector-fleet";

    containers.stack = mkStackContainer {
      services.metrics.enable = true;
      tokensFile = twoWriteTokensFixture;
    };

    containers.collector-a = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenAFixture}";
        hostType = "server";
      };
    };

    containers.collector-b = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenBFixture}";
        hostType = "edge-device";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      for c in (collector_a, collector_b):
          wait_active(c, "alloy.service")
      for m in (stack, collector_a, collector_b):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      # Fail early if a collector never got its address (first ping note
      # above, in the single-collector tests).
      for c in (collector_a, collector_b):
          c.wait_until_succeeds("ping -c 1 stack")

      # The hostType label lands on VictoriaMetrics as `host_type`, the plain
      # selector below matching what options.nix documents (not `host.type`,
      # which only a quoted selector could match).
      for host_type in ("server", "edge-device"):
          stack.wait_until_succeeds(
              "curl -sfG 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query' "
              f"--data-urlencode 'query=alloy_up{{host_type=\"{host_type}\"}}' "
              "| grep '\"value\"' > /dev/null",
              timeout=120,
          )

      # Both hosts' series are present side by side and distinguishable.
      hosts = stack.succeed(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=alloy_up'"
      )
      assert "collector-a" in hosts and "collector-b" in hosts, hosts
    '';
  };

  # examples/fleet.nix is documentation operators copy from -- evaluate it
  # (gateway + two collectors with distinct labels/tokens) so it can't
  # drift from the real option set.
  fleet-example-evaluates = pkgs.runCommand "fleet-example-evaluates" { } (
    let
      fleet = import ../examples/fleet.nix { };
      gateway = testLib.evalWith {
        imports = [ fleet.gateway ];
        services.victoriaStack.vmauth.writeTokensFile = lib.mkForce "${twoWriteTokensFixture}";
      };
      collectorOf =
        hostType: tokenFile:
        evalWithCollector {
          imports = [
            (fleet.collector {
              inherit hostType;
              writeTokenFile = "${tokenFile}";
            })
          ];
        };
      a = collectorOf "server" writeTokenAFixture;
      b = collectorOf "edge-device" writeTokenBFixture;
      ownFailed' =
        e:
        lib.filter (lib.hasInfix "services.victoria") (
          map (x: x.message) (builtins.filter (x: !x.assertion) e.config.assertions)
        );
      checks = {
        "gateway: vmauth has a public HTTPS door and keeps its internal listener on loopback" =
          gateway.config.services.victoriaStack.vmauth.https.enable
          && gateway.config.services.victoriaStack.vmauth.ipAddress == "127.0.0.1";
        "gateway: no failed assertions" = ownFailed' gateway == [ ];
        "collectors: no failed assertions" = ownFailed' a == [ ] && ownFailed' b == [ ];
        "collectors: distinct hostType" =
          a.config.services.victoriaCollector.hostType != b.config.services.victoriaCollector.hostType;
        "collectors: distinct token files" =
          a.config.services.victoriaCollector.writeTokenFile
          != b.config.services.victoriaCollector.writeTokenFile;
        "collectors: endpoint is not loopback" =
          !(lib.hasInfix "127.0.0.1" a.config.services.victoriaCollector.writeEndpoint);
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "examples/fleet.nix broken: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # --- metrics customization (extraCollectors / disabledCollectors / scrapeInterval) ---

  metrics-customization-options-are-inert-by-default =
    pkgs.runCommand "metrics-customization-inert-by-default" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          text = evaluated.config.environment.etc."alloy/config.alloy".text;
          checks = {
            "enable_collectors is exactly today's hardcoded list" =
              lib.hasInfix ''enable_collectors = ["systemd"]'' text;
            "no disable_collectors line" = !(lib.hasInfix "disable_collectors" text);
            "no scrape_interval line" = !(lib.hasInfix "scrape_interval" text);
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "defaults changed the rendered config: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  metrics-customization-options-render-when-set =
    pkgs.runCommand "metrics-customization-renders-when-set" { }
      (
        let
          evaluated = evalWithCollector {
            services.victoriaCollector = {
              metrics = {
                enable = true;
                extraCollectors = [
                  "processes"
                  "textfile"
                ];
                disabledCollectors = [
                  "loadavg"
                  "hwmon"
                ];
                scrapeInterval = "30s";
              };
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          };
          text = evaluated.config.environment.etc."alloy/config.alloy".text;
          checks = {
            "enable_collectors keeps systemd and adds the extras" =
              lib.hasInfix ''enable_collectors = ["systemd", "processes", "textfile"]'' text;
            "disable_collectors" = lib.hasInfix ''disable_collectors = ["loadavg", "hwmon"]'' text;
            "scrape_interval" = lib.hasInfix ''scrape_interval = "30s"'' text;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "metrics customization did not render: ${builtins.toJSON (builtins.attrNames failed)}\n${text}"
      );

  metrics-customization-rejects-values-that-would-break-alloy-syntax =
    pkgs.runCommand "metrics-customization-rejects-unsafe-values" { }
      (
        let
          opts = httpsEvaluated.options.services.victoriaCollector.metrics;
          checks = {
            "collector name with a quote" = !(opts.extraCollectors.type.nestedTypes.elemType.check ''a"b'');
            "disabled collector with a quote" =
              !(opts.disabledCollectors.type.nestedTypes.elemType.check ''a"b'');
            "scrapeInterval with a quote" = !(opts.scrapeInterval.type.check ''30s"'');
            "ordinary names and durations are accepted" =
              opts.extraCollectors.type.nestedTypes.elemType.check "processes"
              && opts.scrapeInterval.type.check "30s"
              && opts.scrapeInterval.type.check "1m30s";
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "unsafe values accepted (or safe ones rejected): ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # Alloy takes a misspelt collector name without complaint; the option text is
  # the only place the operator is told to check the metrics arrive.
  extra-collectors-option-warns-that-unknown-names-are-ignored =
    pkgs.runCommand "extra-collectors-docs-unknown-names" { }
      (
        let
          description =
            (evalWithCollector { }).options.services.victoriaCollector.metrics.extraCollectors.description;
        in
        if lib.hasInfix "without an error" description then
          "echo OK > $out"
        else
          throw "extraCollectors does not say unknown names are ignored silently: ${description}"
      );

  # Real behavior, not rendered text: an extra collector's metric lands at
  # the gateway, and a disabled default collector's does NOT while the
  # others still do.
  metrics-customization-changes-what-actually-ships = pkgs.testers.nixosTest {
    name = "victoria-collector-metrics-customization";

    containers.stack = mkStackContainer { services.metrics.enable = true; };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics = {
          enable = true;
          extraCollectors = [ "processes" ];
          disabledCollectors = [ "loadavg" ];
        };
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "vmauth.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(collector, "alloy.service")
      stack.systemctl("start network-online.target")
      collector.systemctl("start network-online.target")
      stack.wait_for_unit("network-online.target")
      collector.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")

      def has(metric):
          return stack.succeed(
              f"curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=count({metric})'"
          )

      # Enabled by default, so a pipeline that works at all ships these...
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=node_cpu_seconds_total' | grep '\"value\"' > /dev/null",
          timeout=180,
      )
      # ...the extra collector's metric arrives...
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=node_processes_pids' | grep '\"value\"' > /dev/null",
          timeout=180,
      )
      # ...and the disabled collector's does not (node_load1 is shipped by
      # default, so its absence is the behavior change).
      assert '"result":[]' in has("node_load1"), has("node_load1")
    '';
  };

  # The label name is part of the documented contract: host_type with an
  # underscore, so a plain `{host_type="server"}` selector works. A dotted
  # `host.type` can only be matched with a quoted selector.
  host-type-label-is-spelled-with-an-underscore-for-metrics-and-traces =
    pkgs.runCommand "host-type-label-spelling" { }
      (
        let
          textFor =
            m:
            (evalWithCollector {
              services.victoriaCollector = {
                writeEndpoint = "http://127.0.0.1:4204";
                hostType = "server";
              }
              // m;
            }).config.environment.etc."alloy/config.alloy".text;
          metrics = textFor { metrics.enable = true; };
          traces = textFor { traces.enable = true; };
          checks = {
            "metrics: host_type key with the configured value" =
              lib.hasInfix ''key    = "host_type"'' metrics && lib.hasInfix ''value  = "server"'' metrics;
            "traces: host_type key with the configured value" =
              lib.hasInfix ''key    = "host_type"'' traces && lib.hasInfix ''value  = "server"'' traces;
            "metrics: no dotted host.type left" = !(lib.hasInfix "host.type" metrics);
            "traces: no dotted host.type left" = !(lib.hasInfix "host.type" traces);
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "host_type label spelling broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # A real boot is the check: a mistyped or
  # misplaced flag crashes Alloy, and the flag must appear on the running
  # process's own command line.
  alloy-extra-flags-reach-the-running-process = pkgs.testers.nixosTest {
    name = "victoria-collector-alloy-extra-flags";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        # Nothing listens here; only the process's own flags matter.
        writeEndpoint = "http://127.0.0.1:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
        alloy.extraFlags = [ "--disable-reporting" ];
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      collector.wait_until_succeeds("curl -sf http://127.0.0.1:12345/-/ready")
      pid = collector.succeed("systemctl show -p MainPID --value alloy.service").strip()
      cmdline = collector.succeed(f"tr '\\0' ' ' < /proc/{pid}/cmdline")
      assert "--disable-reporting" in cmdline, cmdline
      # Still the module's own flag as well: extraFlags adds to it, never replaces.
      assert "--stability.level=public-preview" in cmdline, cmdline
    '';
  };

  # trustedCertificateFile was only exercised inside the maximal test. Logs over
  # verified TLS, with a negative control: a collector that does NOT trust the
  # gateway's CA must deliver nothing (so the pass above is verification at
  # work, not a gateway that accepts anything).
  journal-upload-https-verifies-the-gateway = pkgs.testers.nixosTest {
    name = "victoria-collector-journal-upload-https-verifies-the-gateway";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        logs.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        # vmauth stays on its loopback default: only nginx is reachable.
      };
      services.nginx = {
        enable = true;
        virtualHosts."stack" = {
          onlySSL = true;
          sslCertificate = "${stackSelfSignedCert}/cert.pem";
          sslCertificateKey = "${stackSelfSignedCert}/key.pem";
          locations."/".proxyPass = "http://127.0.0.1:4204";
        };
      };
      networking.firewall.allowedTCPPorts = [ 443 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        # Explicit port: systemd-journal-upload does not default https to 443.
        writeEndpoint = "https://stack:443";
        writeTokenFile = "${writeTokenFixture}";
        trustedCertificateFile = "${stackSelfSignedCert}/cert.pem";
      };
    };

    containers.collector-untrusted = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "https://stack:443";
        writeTokenFile = "${writeTokenFixture}";
        # trustedCertificateFile left at the system bundle, which does not
        # contain the test CA.
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "nginx.service")
      wait_active(stack, "vmauth.service")
      wait_active(stack, "victorialogs.service")
      # Only the trusted uploader is awaited: the untrusted one is SUPPOSED to
      # fail verification and restart-loop, so it never settles as "active".
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      for m in (stack, collector, collector_untrusted):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      for c in (collector, collector_untrusted):
          c.wait_until_succeeds("ping -c 1 stack")

      # The token drop-in is owner/group-only.
      assert collector.succeed(
          "stat -c '%a %G' /run/systemd/journal-upload.conf.d/50-write-token.conf"
      ).strip() == "640 systemd-journal"
      # ...and its directory stays traversable for the uploader's dynamic user.
      assert collector.succeed(
          "stat -c '%a %U' /run/systemd/journal-upload.conf.d"
      ).strip() == "755 root"

      collector.succeed("logger --tag tls-test 'victoria_tls_trusted_marker'")
      collector_untrusted.succeed("logger --tag tls-test 'victoria_tls_untrusted_marker'")

      def query(marker):
          return (
              "curl -sf 'http://127.0.0.1:4202/select/logsql/query' "
              f"-d 'query={marker}' | grep {marker} > /dev/null"
          )

      stack.wait_until_succeeds(query("victoria_tls_trusted_marker"), timeout=120)
      # By now the untrusted one has had as long as the trusted one to deliver.
      stack.fail(query("victoria_tls_untrusted_marker"))
      # ...and it failed for the right reason (it could not verify/connect), not
      # because it never tried.
      collector_untrusted.wait_until_succeeds(
          "journalctl -u systemd-journal-upload.service --no-pager "
          "| grep -iE 'certificate|verif|ssl|tls|could not connect|failed'",
          timeout=60,
      )
    '';
  };

  # --- Alloy config generation: scrape timeout, types, escaping, defaults ---

  scrape-timeout-follows-the-interval = pkgs.runCommand "scrape-timeout-follows-the-interval" { } (
    let
      textFor =
        interval:
        (evalWithCollector {
          services.victoriaCollector = {
            metrics = {
              enable = true;
              scrapeInterval = interval;
            };
            writeEndpoint = "http://127.0.0.1:4204";
            hostType = "server";
          };
        }).config.environment.etc."alloy/config.alloy".text;
      hasTimeout = interval: lib.hasInfix "scrape_timeout" (textFor interval);
      timeoutIs = interval: lib.hasInfix ''scrape_timeout = "${interval}"'' (textFor interval);
      checks = {
        # Alloy's own scrape_timeout default is 10s and it exits at start when
        # that is GREATER than the interval ("scrape_timeout (10s) greater than
        # scrape_interval (5s)"); `alloy validate` does not notice.
        "5s -> timeout 5s" = timeoutIs "5s";
        "500ms -> timeout 500ms" = timeoutIs "500ms";
        "9s999ms (combined form) -> timeout 9s999ms" = timeoutIs "9s999ms";
        "1s -> timeout 1s" = timeoutIs "1s";
        "10s needs none" = !(hasTimeout "10s");
        "30s needs none" = !(hasTimeout "30s");
        "1m30s needs none" = !(hasTimeout "1m30s");
        # A bare minute is 60s, not 6s: a wrong unit constant would add a timeout.
        "1m needs none" = !(hasTimeout "1m");
        "1h needs none" = !(hasTimeout "1h");
        "null needs none" = !(hasTimeout null);
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "scrape_timeout wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # The rendered OTLP exporter blocks, whole. `sizer = "items"` would read the
  # byte cap as a count of queue items and nothing else in the suite looks at it.
  otlp-exporter-blocks-render-exactly = pkgs.runCommand "otlp-exporter-blocks-render-exactly" { } (
    let
      text =
        (evalWithCollector {
          services.victoriaCollector = {
            metrics.enable = true;
            traces.enable = true;
            writeEndpoint = "http://127.0.0.1:4204";
            writeTokenFile = "/run/secrets/write-token";
            hostType = "server";
          };
        }).config.environment.etc."alloy/config.alloy".text;
      lines = map lib.trim (lib.filter (l: lib.trim l != "") (lib.splitString "\n" text));
      blockFrom =
        header: n:
        let
          start = lib.lists.findFirstIndex (l: l == header) null lines;
        in
        if start == null then [ ] else lib.sublist start n lines;
      expectedBlock = signal: path: [
        ''otelcol.exporter.otlphttp "${signal}" {''
        "client {"
        ''endpoint = "http://127.0.0.1:4204${path}"''
        "auth     = otelcol.auth.bearer.write_token.handler"
        "}"
        "sending_queue {"
        "storage    = otelcol.storage.file.queue.handler"
        ''sizer      = "bytes"''
        "queue_size = 1073741824"
        "}"
        "retry_on_failure {"
        ''max_elapsed_time = "12h"''
        "}"
        "}"
      ];
      expected = {
        metrics = expectedBlock "metrics" "/opentelemetry";
        traces = expectedBlock "traces" "/insert/opentelemetry";
      };
      got = lib.mapAttrs (
        signal: block: blockFrom ''otelcol.exporter.otlphttp "${signal}" {'' (lib.length block)
      ) expected;
    in
    if got == expected then
      "echo OK > $out"
    else
      throw "exporter blocks differ.\nexpected: ${builtins.toJSON expected}\ngot: ${builtins.toJSON got}"
  );

  # The 10s boundary only sees the small units; every unit constant is pinned
  # here, since a wrong h or m still lands on the same side of 10s.
  duration-units-convert-to-exact-nanoseconds =
    pkgs.runCommand "duration-units-convert-to-exact-nanoseconds" { }
      (
        let
          inherit (import "${nixosModule}/nixosModule/victoriaCollector/common.nix" { inherit lib; })
            durationNs
            ;
          expected = {
            "1ns" = 1;
            "1us" = 1000;
            "1ms" = 1000000;
            "1s" = 1000000000;
            "1m" = 60000000000;
            "1h" = 3600000000000;
            "10s" = 10000000000;
            "1h1m1s1ms1us1ns" = 3661001001001;
            "01s" = 1000000000;
            "9s999ms" = 9999000000;
          };
          wrong = lib.filterAttrs (d: ns: durationNs d != ns) expected;
        in
        if wrong == { } then
          "echo OK > $out"
        else
          throw "durationNs wrong for: ${builtins.toJSON (builtins.attrNames wrong)}"
      );

  # A zero-length interval fails at run time as well.
  zero-scrape-interval-is-rejected = pkgs.runCommand "zero-scrape-interval-rejected" { } (
    let
      fires =
        interval:
        lib.any (lib.hasInfix "scrapeInterval") (
          ownFailed (evalWithCollector {
            services.victoriaCollector = {
              metrics = {
                enable = true;
                scrapeInterval = interval;
              };
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            };
          })
        );
    in
    if fires "0s" && fires "0ms" && fires "0m0s" && !(fires "1s") && !(fires null) then
      "echo OK > $out"
    else
      throw "zero scrapeInterval handling wrong"
  );

  # REAL boot: validate passes on the broken config (verified), so a validate-only
  # test would hide the crash loop.
  scrape-interval-below-ten-seconds-really-boots = pkgs.testers.nixosTest {
    name = "victoria-collector-scrape-interval-below-ten-seconds";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics = {
          enable = true;
          scrapeInterval = "5s";
        };
        # Nothing listens here; the exporter just retries.
        writeEndpoint = "http://127.0.0.1:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      collector.wait_until_succeeds("curl -sf http://127.0.0.1:12345/-/ready")
      collector.sleep(12)
      collector.succeed("systemctl is-active alloy.service")
      journal = collector.succeed("journalctl -u alloy.service --no-pager")
      assert "greater than scrape_interval" not in journal, journal[-800:]
    '';
  };

  alloy-option-types-reject-values-alloy-cannot-run = pkgs.runCommand "alloy-option-types" { } (
    let
      opts = (evalWithCollector { }).options.services.victoriaCollector;
      retry = opts.alloy.retryOnFailure;
      queueSize = opts.queue.maxSizeBytes.type;
      dur = o: o.type.nestedTypes.elemType;
      checks = {
        "queue size 1 accepted" = queueSize.check 1;
        "queue size 0 rejected (alloy run: queue_size must be greater than zero)" = !(queueSize.check 0);
        "queue size -5 rejected" = !(queueSize.check (-5));
        "initialInterval 5s accepted" = (dur retry.initialInterval).check "5s";
        "initialInterval abc rejected" = !((dur retry.initialInterval).check "abc");
        "maxInterval with a quote rejected" = !((dur retry.maxInterval).check ''5s"'');
        "maxElapsedTime 1m30s accepted" = (dur retry.maxElapsedTime).check "1m30s";
        "maxElapsedTime five seconds rejected" = !((dur retry.maxElapsedTime).check "five seconds");
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "alloy option types wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # Interpolated options must reach the generated config escaped: a quote in
  # writeEndpoint or queue.directory must not break the syntax. The real alloy binary is the
  # judge, with a control proving the check can fail.
  hostile-config-values-render-valid-alloy =
    let
      textFor =
        m:
        (evalWithCollector {
          services.victoriaCollector = {
            metrics.enable = true;
            traces.enable = true;
            hostType = "server";
            writeEndpoint = "http://127.0.0.1:4204";
          }
          // m;
        }).config.environment.etc."alloy/config.alloy".text;
      cases = {
        quote-in-endpoint = textFor { writeEndpoint = ''http://h"x''; };
        quote-in-queue-dir = textFor { queue.directory = ''/var/lib/alloy/q"x''; };
        newline-in-queue-dir = textFor { queue.directory = "/var/lib/alloy/q\nx"; };
        backslash-in-endpoint = textFor { writeEndpoint = ''http://h\x''; };
      };
    in
    pkgs.runCommand "hostile-config-values-render-valid-alloy"
      { nativeBuildInputs = [ pkgs.grafana-alloy ]; }
      ''
        export HOME=$TMPDIR
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (name: text: ''
            cat > ${name}.alloy <<'ALLOY_EOF'
            ${text}
            ALLOY_EOF
            alloy validate --stability.level=public-preview ${name}.alloy \
              || { echo "alloy rejects the config rendered for ${name}" >&2; exit 1; }
          '') cases
        )}
        # Control: the same hostile value interpolated RAW (what the generator used
        # to do) must be rejected, or this check proves nothing.
        cat > control.alloy <<'ALLOY_EOF'
        otelcol.exporter.otlphttp "m" {
          client {
            endpoint = "http://h"x/opentelemetry"
          }
        }
        ALLOY_EOF
        if alloy validate --stability.level=public-preview control.alloy 2>/dev/null; then
          echo "the control (raw interpolation) was accepted: this test cannot fail" >&2
          exit 1
        fi
        echo OK > $out
      '';

  # nixosModule/victoriaCollector/config.nix switches off nixpkgs' own build-time
  # `alloy validate` (it cannot pass --stability.level); this is the replacement,
  # over the config as rendered for the main option combinations.
  default-rendered-config-validates-with-stability-flag =
    let
      textFor =
        m:
        (evalWithCollector {
          services.victoriaCollector = {
            hostType = "server";
            writeEndpoint = "http://127.0.0.1:4204";
          }
          // m;
        }).config.environment.etc."alloy/config.alloy".text;
      cases = {
        metrics = textFor { metrics.enable = true; };
        traces = textFor { traces.enable = true; };
        metrics-traces = textFor {
          metrics.enable = true;
          traces.enable = true;
        };
        metrics-logs = textFor {
          metrics.enable = true;
          logs.enable = true;
        };
        metrics-token = textFor {
          metrics.enable = true;
          writeTokenFile = "${writeTokenFixture}";
        };
        metrics-traces-token = textFor {
          metrics.enable = true;
          traces.enable = true;
          writeTokenFile = "${writeTokenFixture}";
        };
        metrics-https-ca = textFor {
          metrics.enable = true;
          traces.enable = true;
          writeEndpoint = "https://gateway.example.com";
          writeTokenFile = "${writeTokenFixture}";
          alloy.tlsCaFile = "/etc/ssl/gateway-ca.pem";
        };
        metrics-https-insecure = textFor {
          metrics.enable = true;
          writeEndpoint = "https://gateway.example.com";
          alloy.tlsInsecureSkipVerify = true;
        };
      };
    in
    pkgs.runCommand "default-rendered-config-validates" { nativeBuildInputs = [ pkgs.grafana-alloy ]; }
      ''
        export HOME=$TMPDIR
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (name: text: ''
            cat > ${name}.alloy <<'ALLOY_EOF'
            ${text}
            ALLOY_EOF
            alloy validate --stability.level=public-preview ${name}.alloy \
              || { echo "alloy rejects the default config rendered for ${name}" >&2; exit 1; }
          '') cases
        )}
        # Control: without the flag the same config must be rejected, i.e. the
        # flag is what these checks rely on.
        if alloy validate metrics-traces.alloy 2>/dev/null; then
          echo "alloy accepted the config without --stability.level: the flag is no longer needed (drop it from config.nix and this test)" >&2
          exit 1
        fi
        echo OK > $out
      '';

  queue-directory-with-dotdot-is-rejected = pkgs.runCommand "queue-directory-dotdot" { } (
    let
      fires =
        dir:
        lib.any (lib.hasInfix "queue.directory") (
          ownFailed (evalWithCollector {
            services.victoriaCollector = {
              metrics.enable = true;
              hostType = "server";
              writeEndpoint = "http://127.0.0.1:4204";
              queue.directory = dir;
            };
          })
        );
    in
    if
      fires "/var/lib/alloy/../etc/q"
      && fires "/var/lib/alloy/q/.."
      && !(fires "/var/lib/alloy/queue")
      && !(fires "/srv/bigdisk/alloy.queue")
    then
      "echo OK > $out"
    else
      throw "queue.directory .. guard wrong"
  );

  retry-for-12h-is-the-default-and-the-operator-can-override =
    pkgs.runCommand "retry-12h-default" { }
      (
        let
          textFor =
            m:
            (evalWithCollector {
              services.victoriaCollector = {
                metrics.enable = true;
                hostType = "server";
                writeEndpoint = "http://127.0.0.1:4204";
                alloy.retryOnFailure = m;
              };
            }).config.environment.etc."alloy/config.alloy".text;
          checks = {
            "default retries for 12h on both exporters" =
              lib.length (lib.splitString ''max_elapsed_time = "12h"'' (textFor { })) == 2;
            # "0s" is how an operator asks for never dropping a batch.
            "0s is rendered as given: never give up" = lib.hasInfix ''max_elapsed_time = "0s"'' (textFor {
              maxElapsedTime = "0s";
            });
            "null omits the setting (Alloy's own 5m)" =
              !(lib.hasInfix "max_elapsed_time" (textFor {
                maxElapsedTime = null;
              }));
            "an operator value wins" =
              lib.hasInfix ''max_elapsed_time = "5m"'' (textFor {
                maxElapsedTime = "5m";
              })
              && !(lib.hasInfix ''max_elapsed_time = "12h"'' (textFor {
                maxElapsedTime = "5m";
              }));
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "retry default wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  otlp-receiver-ports-are-configurable = pkgs.runCommand "otlp-receiver-ports" { } (
    let
      textFor =
        m:
        (evalWithCollector {
          services.victoriaCollector = {
            traces = {
              enable = true;
            }
            // m;
            hostType = "server";
            writeEndpoint = "http://127.0.0.1:4204";
          };
        }).config.environment.etc."alloy/config.alloy".text;
      checks = {
        "defaults unchanged" =
          lib.hasInfix ''endpoint = "127.0.0.1:4317"'' (textFor { })
          && lib.hasInfix ''endpoint = "127.0.0.1:4318"'' (textFor { });
        "custom ports render" =
          lib.hasInfix ''endpoint = "127.0.0.1:14317"'' (textFor {
            receiver = {
              grpcPort = 14317;
              httpPort = 14318;
            };
          })
          && lib.hasInfix ''endpoint = "127.0.0.1:14318"'' (textFor {
            receiver = {
              grpcPort = 14317;
              httpPort = 14318;
            };
          });
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "receiver ports wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  otlp-receiver-listens-on-custom-ports = pkgs.testers.nixosTest {
    name = "victoria-collector-custom-otlp-receiver-ports";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        traces = {
          enable = true;
          receiver = {
            grpcPort = 14317;
            httpPort = 14318;
          };
        };
        writeEndpoint = "http://127.0.0.1:4204";
        writeTokenFile = "${writeTokenFixture}";
        hostType = "server";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "alloy.service")
      collector.wait_for_open_port(14317)
      collector.wait_for_open_port(14318)
      listeners = collector.succeed("ss -Hltn")
      assert ":4317" not in listeners and ":4318" not in listeners, listeners
    '';
  };

  # --- Alloy's user: dynamic by default, static on request (mirrors the storage
  # services' dynamicUser / manageTmpfiles / suppressDynamicUserWarning) ---

  alloy-static-user-wiring = pkgs.runCommand "alloy-static-user-wiring" { } (
    let
      evalFor =
        m:
        evalWithCollector {
          services.victoriaCollector = {
            metrics.enable = true;
            hostType = "server";
            writeEndpoint = "http://127.0.0.1:4204";
          }
          // m;
        };
      unit = e: e.config.systemd.services.alloy.serviceConfig;
      warnsAbout =
        e:
        lib.any (lib.hasInfix "dynamicUser") (
          lib.filter (lib.hasInfix "services.victoriaCollector") e.config.warnings
        );
      custom = {
        queue.directory = "/srv/alloy-queue";
      };
      dynamicDefault = evalFor { };
      dynamicCustom = evalFor custom;
      staticCustom = evalFor (custom // { alloy.dynamicUser = false; });
      staticNoTmpfiles = evalFor (
        custom
        // {
          alloy = {
            dynamicUser = false;
            manageTmpfiles = false;
          };
        }
      );
      suppressed = evalFor (custom // { alloy.suppressDynamicUserWarning = true; });
      staticDefaultDir = evalFor { alloy.dynamicUser = false; };
      checks = {
        "default: dynamic user, nothing changed" =
          (unit dynamicDefault).DynamicUser == true
          && !((unit dynamicDefault) ? User)
          && !(dynamicDefault.config.users.users ? alloy);
        "default dir with a dynamic user: no warning" = !(warnsAbout dynamicDefault);
        "dynamic user + a queue dir outside /var/lib/alloy: WARNING" = warnsAbout dynamicCustom;
        "the warning can be suppressed" = !(warnsAbout suppressed);
        "static user: no warning" = !(warnsAbout staticCustom);
        "static: DynamicUser forced off, user and group alloy" =
          (unit staticCustom).DynamicUser == false
          && (unit staticCustom).User == "alloy"
          && (unit staticCustom).Group == "alloy"
          && staticCustom.config.users.users.alloy.isSystemUser
          && staticCustom.config.users.groups ? alloy;
        "static: the journal-reading group from nixpkgs is kept" =
          lib.elem "systemd-journal" (unit staticCustom).SupplementaryGroups;
        "static: the queue directory is created for the user" =
          lib.elem "d /srv/alloy-queue 0750 alloy alloy - -" staticCustom.config.systemd.tmpfiles.rules;
        "manageTmpfiles = false: no rule" =
          !(lib.any (lib.hasInfix "/srv/alloy-queue") staticNoTmpfiles.config.systemd.tmpfiles.rules);
        # DynamicUser=yes implied these; DynamicUser=false drops them, so they
        # are set explicitly.
        "static: the implied sandbox is re-added" =
          (unit staticCustom).ProtectSystem == "strict"
          && (unit staticCustom).ProtectHome == "read-only"
          && (unit staticCustom).PrivateTmp == true
          && (unit staticCustom).RemoveIPC == true
          && (unit staticCustom).NoNewPrivileges == true
          && (unit staticCustom).RestrictSUIDSGID == true;
        # The default queue directory is inside alloy's own StateDirectory, which
        # systemd creates for the user: a tmpfiles rule would fight it, and
        # ReadWritePaths is unnecessary.
        "static + default queue dir: no tmpfiles rule, no extra ReadWritePaths" =
          !(lib.any (lib.hasInfix "/var/lib/alloy") staticDefaultDir.config.systemd.tmpfiles.rules)
          && (unit staticDefaultDir).ReadWritePaths == [ ];
        "the queue dir is writable under ProtectSystem=strict" =
          lib.elem "/srv/alloy-queue" (unit staticCustom).ReadWritePaths;
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "alloy user wiring wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # The package option has to reach the unit, not just exist.
  alloy-package-override-takes-effect = pkgs.runCommand "alloy-package-override-takes-effect" { } (
    let
      overridePackage = pkgs.hello; # any derivation with a /bin: only the store path is checked
      e = evalWithCollector {
        services.victoriaCollector = {
          metrics.enable = true;
          hostType = "server";
          writeEndpoint = "http://127.0.0.1:4204";
          alloy.package = overridePackage;
        };
      };
    in
    if
      e.config.services.alloy.package == overridePackage
      && lib.hasInfix (builtins.unsafeDiscardStringContext "${overridePackage}") (
        builtins.unsafeDiscardStringContext e.config.systemd.services.alloy.serviceConfig.ExecStart
      )
    then
      "echo OK > $out"
    else
      throw "alloy.package did not reach services.alloy / the unit's ExecStart"
  );

  # systemd-journal-upload does not follow the https=443 / http=80 convention: it
  # only recognises a port when a ":" appears somewhere after the scheme, and
  # otherwise appends its OWN default port after the URL's path
  # ("https://gw/insert/journald:19532/upload", answered with a 400). A standard
  # port-less endpoint is still a valid URL for Alloy, so this is a WARNING that
  # explains the quirk, never an error and never a rewrite of the URL.
  journald-endpoint-without-a-port-warns = pkgs.runCommand "journald-endpoint-port-warning" { } (
    let
      evalFor =
        m:
        evalWithCollector {
          services.victoriaCollector = {
            logs.enable = true;
            writeTokenFile = "${writeTokenFixture}";
          }
          // m;
        };
      warns =
        m:
        lib.any (lib.hasInfix "explicit port") (
          lib.filter (lib.hasInfix "services.victoriaCollector") (evalFor m).config.warnings
        );
      checks = {
        "https without a port" = warns { writeEndpoint = "https://stack"; };
        "http without a port" = warns { writeEndpoint = "http://stack"; };
        "a path but no port" = warns { writeEndpoint = "https://stack/victoria"; };
        "an explicit port" = !(warns { writeEndpoint = "https://stack:443"; });
        "a port and a path" = !(warns { writeEndpoint = "https://stack:443/victoria"; });
        "an IPv4 address with a port" = !(warns { writeEndpoint = "http://127.0.0.1:4204"; });
        # The uploader sees a ":" inside an IPv6 literal or a path: it works.
        "a bracketed IPv6 literal" = !(warns { writeEndpoint = "https://[::1]/pfx"; });
        "a colon in the path" = !(warns { writeEndpoint = "https://gw/a:b"; });
        "journaldWriteEndpoint is what counts (without a port)" = warns {
          writeEndpoint = "https://stack:8443";
          journaldWriteEndpoint = "https://stack";
        };
        "journaldWriteEndpoint is what counts (with a port)" =
          !(warns {
            writeEndpoint = "https://stack";
            journaldWriteEndpoint = "https://stack:443";
          });
        "never an assertion: the build proceeds" =
          ownFailed (evalFor {
            writeEndpoint = "https://stack";
          }) == [ ];
        "no warning when logs are not shipped" =
          !(lib.any (lib.hasInfix "explicit port") (
            (evalWithCollector {
              services.victoriaCollector = {
                metrics.enable = true;
                hostType = "server";
                writeEndpoint = "https://stack";
                writeTokenFile = "${writeTokenFixture}";
              };
            }).config.warnings
          ));
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "journald port warning wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # nixpkgs' journald-upload module wires no restart trigger, so a rebuild that
  # changed only the endpoint or the CA rewrote /etc/systemd/journal-upload.conf and
  # left the running uploader on the old URL until reboot.
  journal-upload-restarts-when-its-config-changes =
    pkgs.runCommand "journal-upload-restart-trigger" { }
      (
        let
          e = evalWithCollector {
            services.victoriaCollector = {
              logs.enable = true;
              writeEndpoint = "http://127.0.0.1:4204";
              writeTokenFile = "${writeTokenFixture}";
            };
          };
          triggers = e.config.systemd.services.systemd-journal-upload.restartTriggers;
        in
        if lib.elem e.config.environment.etc."systemd/journal-upload.conf".source triggers then
          "echo OK > $out"
        else
          throw "systemd-journal-upload has no restart trigger on its config"
      );

  # The write-token drop-in holds a secret, so it must never be world-readable at
  # any moment: not between its creation and the chgrp/chmod that follow, and the
  # directory must stay traversable for the uploader's DynamicUser (755).
  # Runs the REAL script against a scratch /run/systemd, under umask 022 because the
  # unit sets no UMask=. The chgrp shim records the file's mode at the moment chgrp
  # runs, which is the deterministic stand-in for the microsecond window a boot test
  # cannot observe. The final 640 systemd-journal state is asserted in the real-boot
  # TLS test (journal-upload-https-verifies-the-gateway), since chgrp to that group
  # cannot work in a build sandbox.
  journal-upload-token-dropin-is-never-world-readable =
    let
      e = evalWithCollector {
        services.victoriaCollector = {
          logs.enable = true;
          writeEndpoint = "http://127.0.0.1:4204";
          writeTokenFile = "${writeTokenFixture}";
        };
      };
      unit = e.config.systemd.services.victoria-collector-journal-upload-token;
      script = unit.serviceConfig.ExecStart;
    in
    assert !(unit.serviceConfig ? UMask); # the umask 022 simulated below is the real one
    pkgs.runCommand "journal-upload-token-dropin-modes" { } /* bash */ ''
      root=$PWD/root
      mkdir -p "$root/run/systemd" shims creds
      chmod 755 "$root/run/systemd"
      printf '%s' 'fixture-write-token' > creds/write-token # gitleaks:allow

      grep -q '/run/systemd/journal-upload.conf.d' ${script} \
        || { echo "script no longer names the drop-in directory; update this test" >&2; exit 1; }
      sed "s|/run/systemd|$root/run/systemd|g" ${script} > script.sh
      chmod +x script.sh

      # chgrp to systemd-journal cannot succeed here; record the mode instead.
      cat > shims/chgrp <<EOF
      #!${pkgs.runtimeShell}
      stat -c %a "\$2" > $PWD/mode-at-chgrp
      EOF
      chmod +x shims/chgrp

      umask 022
      PATH=$PWD/shims:$PATH CREDENTIALS_DIRECTORY=$PWD/creds ./script.sh

      conf=$root/run/systemd/journal-upload.conf.d/50-write-token.conf
      dir=$root/run/systemd/journal-upload.conf.d
      fail() { echo "$1" >&2; exit 1; }

      at_chgrp=$(cat mode-at-chgrp)
      [ "''${at_chgrp: -1}" = 0 ] || fail "drop-in had world bits ($at_chgrp) before chgrp ran"
      [ "$(stat -c %a "$dir")" = 755 ] || fail "drop-in directory is $(stat -c %a "$dir"), the uploader cannot traverse it"
      [ "$(stat -c %a "$conf")" = 640 ] || fail "final drop-in mode is $(stat -c %a "$conf"), want 640"
      grep -qx 'Header=Authorization: Bearer fixture-write-token' "$conf" || fail "drop-in content wrong"
      echo OK > $out
    '';

  # An empty token file must not give Alloy an empty token, and a pasted YAML tokens
  # file must not render `Header=Authorization: Bearer tokens:\n  - token: ...`.
  # Alloy's pre-start check and the uploader's render oneshot refuse both. Runs the
  # real scripts.
  token-render-oneshots-validate-the-token-file =
    let
      e = evalWithCollector {
        services.victoriaCollector = {
          metrics.enable = true;
          logs.enable = true;
          writeEndpoint = "http://127.0.0.1:4204";
          writeTokenFile = "/run/secrets/write-token";
          hostType = "server";
        };
      };
      alloyScript = builtins.head e.config.systemd.services.alloy.serviceConfig.ExecStartPre;
      journalScript =
        e.config.systemd.services.victoria-collector-journal-upload-token.serviceConfig.ExecStart;
    in
    pkgs.runCommand "token-render-oneshots-validate-the-token-file" { } /* bash */ ''
            fail() { echo "$1" >&2; exit 1; }
            mkdir -p shims creds root/run/systemd
            chmod 755 root/run/systemd
            # chgrp to systemd-journal cannot succeed in the sandbox.
            printf '#!${pkgs.runtimeShell}\nexit 0\n' > shims/chgrp
            chmod +x shims/chgrp

            cp ${alloyScript} alloy.sh
            sed "s|/run/systemd|$PWD/root/run/systemd|g" ${journalScript} > journal.sh
            chmod +x alloy.sh journal.sh

            journal_out=root/run/systemd/journal-upload.conf.d/50-write-token.conf

            # run <kind> <printf-format content>: leaves rc and err behind.
            run() {
              rm -f "$journal_out" err
              printf "$2" > creds/write-token
              set +e
              PATH=$PWD/shims:$PATH CREDENTIALS_DIRECTORY=$PWD/creds ./$1.sh 2> err
              rc=$?
              set -e
            }
            ok() { # kind content expected-token
              run "$1" "$2"
              [ "$rc" = 0 ] || fail "$1: content '$2' was rejected: $(cat err)"
              # The Alloy check reads the file in place; only the uploader renders.
              if [ "$1" = journal ]; then
                want="[Upload]
      Header=Authorization: Bearer $3"; got=$(cat "$journal_out")
                [ "$got" = "$want" ] || fail "$1: content '$2' rendered '$got', want '$want'"
              fi
            }
            bad() { # kind content
              run "$1" "$2"
              [ "$rc" != 0 ] || fail "$1: content '$2' was accepted"
              grep -q 'services.victoriaCollector.writeTokenFile' err || fail "$1: message does not name the option: $(cat err)"
              ! grep -q 'secret-token-one' err || fail "$1: message leaks the token"
              [ ! -e "$journal_out" ] || fail "$1: an output was written for '$2'"
            }

            for kind in alloy journal; do
              ok $kind 'secret-token-one\n' secret-token-one # gitleaks:allow
              ok $kind 'secret-token-one' secret-token-one # gitleaks:allow
              bad $kind ""
              bad $kind '\n'
              bad $kind 'tokens:\n  - token: secret-token-one\n' # gitleaks:allow
              bad $kind 'secret-token-one\n\n' # gitleaks:allow
              bad $kind 'secret-token-one\nsecret-token-two' # gitleaks:allow
            done
            echo OK > $out
    '';

  # One metrics batch measured 0.32-0.51 MB in a minimal test VM (60000 and
  # 400000 delivered nothing, 1000000 delivered): a cap below one batch drops
  # everything without a word, so a cap under the floor draws a build warning.
  queue-max-size-below-one-batch-warns = pkgs.runCommand "queue-max-size-below-one-batch-warns" { } (
    let
      warns =
        module:
        lib.any (lib.hasInfix "services.victoriaCollector.queue.maxSizeBytes") (
          (evalWithCollector {
            services.victoriaCollector = {
              writeEndpoint = "http://127.0.0.1:4204";
              hostType = "server";
            }
            // module;
          }).config.warnings
        );
      withCap = size: {
        metrics.enable = true;
        queue.maxSizeBytes = size;
      };
    in
    if
      warns (withCap 60000)
      && warns (withCap 1000000)
      && warns (withCap 4194303)
      && warns {
        traces.enable = true;
        queue.maxSizeBytes = 1000;
      }
      && !(warns (withCap 4194304))
      && !(warns { metrics.enable = true; })
      # Logs alone never touch Alloy's queue.
      && !(warns {
        logs.enable = true;
        queue.maxSizeBytes = 1000;
      })
    then
      "echo OK > $out"
    else
      throw "queue.maxSizeBytes warning wrong"
  );

  # The oneshot is RemainAfterExit, so without an ExecStop the drop-in holding
  # the write token outlived its unit (removal, logs/writeTokenFile turned off)
  # until reboot.
  journal-upload-token-dropin-is-removed-with-its-unit = pkgs.testers.nixosTest {
    name = "victoria-collector-journal-upload-token-dropin-removed-on-stop";

    containers.collector = {
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://127.0.0.1:4204";
        writeTokenFile = "${writeTokenFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      conf = "/run/systemd/journal-upload.conf.d/50-write-token.conf"
      collector.succeed(f"test -f {conf}")

      collector.succeed("systemctl stop victoria-collector-journal-upload-token.service")
      collector.fail(f"test -e {conf}")

      collector.succeed("systemctl start victoria-collector-journal-upload-token.service")
      assert collector.succeed(f"stat -c '%a %U:%G' {conf}").strip() == "640 root:systemd-journal"
      assert collector.succeed(
          "stat -c '%a %U' /run/systemd/journal-upload.conf.d"
      ).strip() == "755 root"
    '';
  };

  # The module sets no EnvironmentFile (the token is a credential), so an
  # operator's own cannot conflict.
  alloy-environment-file-merges-with-the-operators =
    pkgs.runCommand "alloy-environment-file-merges-with-the-operators" { }
      (
        let
          evalFor =
            extra:
            (evalWithCollector {
              imports = [
                {
                  services.victoriaCollector = {
                    metrics.enable = true;
                    writeEndpoint = "http://127.0.0.1:4204";
                    writeTokenFile = "/run/secrets/write-token";
                    hostType = "server";
                  };
                }
                extra
              ];
            }).config.systemd.services.alloy.serviceConfig.EnvironmentFile or [ ];
          both = evalFor { services.alloy.environmentFile = "/run/operator/alloy.env"; };
          alone = evalFor { };
          noToken =
            (evalWithCollector {
              services.victoriaCollector = {
                metrics.enable = true;
                writeEndpoint = "http://127.0.0.1:4204";
                hostType = "server";
              };
            }).config.systemd.services.alloy.serviceConfig.EnvironmentFile or [ ];
        in
        if both == [ "/run/operator/alloy.env" ] && alone == [ ] && noToken == [ ] then
          "echo OK > $out"
        else
          throw "EnvironmentFile wrong: both=${builtins.toJSON both} alone=${builtins.toJSON alone} noToken=${builtins.toJSON noToken}"
      );

  # URL schemes are case-insensitive, and a trailing slash on the endpoint
  # must not turn the uploader's URL into `//insert/journald`; a case-sensitive
  # `lib.hasPrefix "https"` would skip the TLS settings and CA credential for
  # HTTPS://.
  journal-upload-scheme-case-and-trailing-slash =
    pkgs.runCommand "journal-upload-scheme-case-and-trailing-slash" { }
      (
        let
          evalFor =
            endpoint:
            evalWithCollector {
              services.victoriaCollector = {
                logs.enable = true;
                writeEndpoint = endpoint;
                hostType = "server";
              };
            };
          upload = endpoint: (evalFor endpoint).config.services.journald.upload.settings.Upload;
          credential =
            endpoint:
            (evalFor endpoint).config.systemd.services.systemd-journal-upload.serviceConfig.LoadCredential;
          hasTls =
            endpoint:
            (upload endpoint).ServerKeyFile or null == "-"
            && (upload endpoint).ServerCertificateFile or null == "-"
            &&
              (upload endpoint).TrustedCertificateFile or null
              == "/run/credentials/systemd-journal-upload.service/trusted-ca"
            && lib.any (lib.hasPrefix "trusted-ca:") (credential endpoint);
          warnsPort =
            endpoint:
            lib.any (lib.hasInfix "explicit port") (
              lib.filter (lib.hasInfix "services.victoriaCollector") (evalFor endpoint).config.warnings
            );
          checks = {
            "HTTPS:// gets the TLS settings and the CA credential" =
              hasTls "HTTPS://stack.example.invalid:8443";
            "mixed-case scheme gets them too" = hasTls "HtTpS://stack.example.invalid:8443";
            "https:// still does" = hasTls "https://stack.example.invalid:8443";
            "http:// does not (positive control)" =
              (upload "http://stack.example.invalid:8443").ServerKeyFile or null != "-"
              && !(lib.any (lib.hasPrefix "trusted-ca:") (credential "http://stack.example.invalid:8443"));
            "HTTP:// does not either" =
              (upload "HTTP://stack.example.invalid:8443").ServerKeyFile or null != "-";
            # systemd-journal-upload only recognises a lower-case scheme: given
            # HTTPS://stack it dials "https://HTTPS://stack" (boot test below).
            "an upper-case scheme reaches the uploader lower-cased" =
              (upload "HTTPS://stack.example.invalid:8443").URL
              == "https://stack.example.invalid:8443/insert/journald";
            "the host keeps its case" =
              (upload "HTTPS://Stack.Example.invalid:8443/Pfx").URL
              == "https://Stack.Example.invalid:8443/Pfx/insert/journald";
            "a trailing slash gives a single slash" =
              (upload "https://stack.example.invalid:8443/").URL
              == "https://stack.example.invalid:8443/insert/journald";
            "several trailing slashes too" =
              (upload "https://stack.example.invalid:8443///").URL
              == "https://stack.example.invalid:8443/insert/journald";
            "a path prefix with a trailing slash" =
              (upload "https://stack.example.invalid:8443/pfx/").URL
              == "https://stack.example.invalid:8443/pfx/insert/journald";
            "no trailing slash is unchanged" =
              (upload "https://stack.example.invalid:8443").URL
              == "https://stack.example.invalid:8443/insert/journald";
            "port warning: upper-case scheme without a port" = warnsPort "HTTPS://stack";
            "port warning: upper-case scheme with a port" = !(warnsPort "HTTPS://stack:443");
            "port warning: trailing slash does not hide a missing port" = warnsPort "https://stack/";
            "port warning: trailing slash after a port" = !(warnsPort "https://stack:443/");
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "journald endpoint scheme/slash handling wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # For real: the same TLS delivery as journal-upload-https-verifies-the-gateway,
  # but through an upper-case scheme and a trailing slash. Delivery proves the
  # CA was staged (verification passed) and the URL is one curl accepts.
  journal-upload-uppercase-scheme-and-trailing-slash-delivers = pkgs.testers.nixosTest {
    name = "victoria-collector-journal-upload-uppercase-scheme-trailing-slash";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        stackModule
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        logs.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
      };
      services.nginx = {
        enable = true;
        virtualHosts."stack" = {
          onlySSL = true;
          sslCertificate = "${stackSelfSignedCert}/cert.pem";
          sslCertificateKey = "${stackSelfSignedCert}/key.pem";
          locations."/".proxyPass = "http://127.0.0.1:4204";
        };
      };
      networking.firewall.allowedTCPPorts = [ 443 ];
    };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "HTTPS://stack:443/";
        writeTokenFile = "${writeTokenFixture}";
        trustedCertificateFile = "${stackSelfSignedCert}/cert.pem";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(stack, "nginx.service")
      wait_active(stack, "vmauth.service")
      wait_active(stack, "victorialogs.service")
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      for m in (stack, collector):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")

      collector.succeed("logger --tag case-test 'victoria_case_marker'")
      stack.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4202/select/logsql/query' "
          "-d 'query=victoria_case_marker' | grep victoria_case_marker > /dev/null",
          timeout=120,
      )
    '';
  };

  # examples/tenant-fleet.nix is operator documentation: evaluate it with the
  # test's token files so it cannot drift from the option set.
  tenant-fleet-example-evaluates = pkgs.runCommand "tenant-fleet-example-evaluates" { } (
    let
      fleet = import ../examples/tenant-fleet.nix { };
      gateway = testLib.evalWith {
        imports = [ fleet.gateway ];
        services.victoriaStack.vmauth = {
          writeTokensFile = lib.mkForce "${tenantWriteTokensFixture}";
          readTokensFile = lib.mkForce "${tenantReadTokensFixture}";
        };
      };
      a = evalWithCollector {
        imports = [
          (fleet.collector {
            hostType = "server";
            writeTokenFile = "${tenantAWriteFile}";
          })
        ];
      };
      b = evalWithCollector {
        imports = [
          (fleet.collector {
            hostType = "server";
            writeTokenFile = "${tenantBWriteFile}";
            traces = true;
          })
        ];
      };
      ownFailed' =
        e:
        lib.filter (lib.hasInfix "services.victoria") (
          map (x: x.message) (builtins.filter (x: !x.assertion) e.config.assertions)
        );
      logsOnly =
        e:
        e.config.services.victoriaCollector.logs.enable
        && !e.config.services.victoriaCollector.metrics.enable;
      checks = {
        "gateway: two tenants declared" =
          lib.attrNames gateway.config.services.victoriaStack.tenants == [
            "acme"
            "globex"
          ];
        "gateway: no failed assertions" = ownFailed' gateway == [ ];
        "collectors: no failed assertions" = ownFailed' a == [ ] && ownFailed' b == [ ];
        "collectors: logs on, metrics off" = logsOnly a && logsOnly b;
        "collectors: only the second ships traces" =
          !a.config.services.victoriaCollector.traces.enable
          && b.config.services.victoriaCollector.traces.enable;
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "examples/tenant-fleet.nix broken: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # A collector host's tenant is the write token it uses: each host's journal,
  # shipped through the real journal-upload path, lands in its own tenant and is
  # visible only to that tenant's read token.
  tenant-write-token-lands-logs-in-that-tenant = pkgs.testers.nixosTest {
    name = "victoria-collector-tenant-write-token-lands-logs-in-that-tenant";

    containers.stack = mkTenantStack { metrics = false; };

    containers.collector-a = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${tenantAWriteFile}";
        hostType = "server";
      };
    };

    containers.collector-b = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        logs.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${tenantBWriteFile}";
        hostType = "server";
      };
    };

    testScript = ''
      import time
      ${testLib.waitActivePython}
      ${tenantReadPython}

      start_all()
      wait_active(stack, "victorialogs.service")
      wait_active(stack, "vmauth.service")
      for c in (collector_a, collector_b):
          wait_active(c, "systemd-journal-upload.service", max_restarts=None)
      for m in (stack, collector_a, collector_b):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      for c in (collector_a, collector_b):
          c.wait_until_succeeds("ping -c 1 stack")
          # Answers with a 401 once vmauth listens (curl without -f exits 0 on any
          # HTTP answer, 7 on a refused connection). The markers below are only
          # written after that, so an upload cannot race the gateway's startup.
          c.wait_until_succeeds("curl -s -o /dev/null http://stack:4204/")

      MARK_A = "tenant_fleet_marker_from_a"
      MARK_B = "tenant_fleet_marker_from_b"
      collector_a.succeed(f"logger --tag tenant-fleet {MARK_A}")
      collector_b.succeed(f"logger --tag tenant-fleet {MARK_B}")


      def diagnose():
          # read_rows asserts HTTP 200 on every poll, so a timeout means the entry
          # never arrived: record where it stopped (uploader, local journal, stack).
          out = []
          for name, c in (("collector-a", collector_a), ("collector-b", collector_b)):
              out.append(f"--- {name}: uploader\n" + c.execute(
                  "systemctl show -p ActiveState,SubState,NRestarts,Result systemd-journal-upload.service 2>&1;"
                  " journalctl -u systemd-journal-upload --no-pager -n 25 2>&1")[1])
              out.append(f"--- {name}: the marker in its own journal\n" + c.execute(
                  "journalctl -t tenant-fleet --no-pager -o cat -n 5 2>&1")[1])
          for unit in ("vmauth", "victorialogs"):
              out.append(f"--- stack: {unit}\n" + stack.execute(f"journalctl -u {unit} --no-pager -n 20 2>&1")[1])
          for tok in ("a", "b"):
              rows = read_rows(f"collector-test-tenant-{tok}-read", "_time:30m")
              out.append(f"--- tenant {tok}: {len(rows)} rows in the last 30 min; fleet rows: "
                         + str([m for m in rows if "tenant_fleet" in m][:3]))
          return "\n".join(out)


      def poll_until(token, marker, timeout=180):
          # Delivery is asynchronous (uploader batches, retries): poll.
          deadline = time.monotonic() + timeout
          while time.monotonic() < deadline:
              if any(marker in m for m in read_rows(token, marker)):
                  return
              time.sleep(2)
          raise AssertionError(f"{marker} never became readable with {token}\n{diagnose()}")


      poll_until("collector-test-tenant-a-read", MARK_A)
      poll_until("collector-test-tenant-b-read", MARK_B)

      # Both markers have arrived, so a marker absent from the other tenant is
      # isolation, not slow delivery.
      assert not any(MARK_B in m for m in read_rows("collector-test-tenant-a-read", MARK_B))
      assert not any(MARK_A in m for m in read_rows("collector-test-tenant-b-read", MARK_A))
      # Nothing leaked into the default tenant 0:0 either.
      for mark in (MARK_A, MARK_B):
          assert not any(mark in m for m in read_rows("collector-test-plain-read", mark)), mark
    '';
  };

  # A tenant host with metrics.enable = true: vmauth puts its write token's tenant
  # into the metrics path, so the host's metrics land in that tenant only.
  tenant-write-token-metrics-push-lands-in-the-tenant = pkgs.testers.nixosTest {
    name = "victoria-collector-tenant-write-token-metrics-push-lands-in-the-tenant";

    containers.stack = mkTenantStack { metrics = true; };

    containers.collector = {
      virtualisation.vlans = [ 1 ];
      imports = [ collectorModule ];
      services.victoriaCollector = {
        metrics.enable = true;
        logs.enable = true;
        writeEndpoint = "http://stack:4204";
        writeTokenFile = "${tenantAWriteFile}";
        hostType = "server";
      };
    };

    testScript = ''
      import time
      import urllib.parse
      ${testLib.waitActivePython}
      ${tenantReadPython}

      start_all()
      wait_active(stack, "victorialogs.service")
      wait_active(stack, "vmstorage.service")
      wait_active(stack, "vminsert.service")
      wait_active(stack, "vmselect.service")
      wait_active(stack, "vmauth.service")
      wait_active(collector, "alloy.service")
      wait_active(collector, "systemd-journal-upload.service", max_restarts=None)
      for m in (stack, collector):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      collector.wait_until_succeeds("ping -c 1 stack")


      def metric_names(token):
          q = urllib.parse.quote('{__name__=~".+"}', safe="")
          out = stack.succeed(
              "curl -sfg -H " + shlex.quote("Authorization: Bearer " + token) + " "
              f"'http://127.0.0.1:4204/metrics/api/v1/label/__name__/values?match[]={q}&start={int(time.time()) - 3600}'"
          )
          return json.loads(out)["data"]


      # Alloy's host metrics arrive in the token's tenant (a), and only there.
      deadline = time.monotonic() + 300
      while not metric_names("collector-test-tenant-a-read"):
          assert time.monotonic() < deadline, "the host's metrics never arrived in tenant a"
          time.sleep(3)
      assert metric_names("collector-test-tenant-b-read") == []

      # ...and the logs of the same host still arrive in the tenant.
      collector.succeed("logger --tag tenant-fleet tenant_fleet_metrics_host_marker")
      deadline = time.monotonic() + 180
      while not any(
          "tenant_fleet_metrics_host_marker" in m
          for m in read_rows("collector-test-tenant-a-read", "tenant_fleet_metrics_host_marker")
      ):
          assert time.monotonic() < deadline, "tenant logs never arrived"
          time.sleep(2)
    '';
  };
}
