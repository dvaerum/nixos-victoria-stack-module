{ pkgs, nixosModule }:

let
  inherit (pkgs) lib;

  module = nixosModule.nixosModules.victoriaStack;

  testLib = import ./lib.nix { inherit pkgs nixosModule; };
  inherit (testLib)
    mkNoAssertionsFireCheck
    mkWarningFiresCheck
    mkNoWarningsCheck
    evalWith
    probeAndStartSeconds
    otlpMetricGenerator
    otlpTestPython
    httpTestPython
    ;
  otlpMetric = "${otlpMetricGenerator}/bin/gen-otlp-metric";

  mkTableCheck =
    name: checks:
    pkgs.runCommand name { } (
      let
        failed = lib.filterAttrs (_: ok: !ok) checks;
      in
      if failed == { } then
        "echo OK > $out"
      else
        throw "${name} wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
    );

  # Plain test fixtures -- not sops-rendered (this module's own options are
  # secrets-backend-agnostic, see docs/decisions/0008; sops-nix integration
  # is a consumer concern, not something to bring into the test harness).
  writeTokensFixture = pkgs.writeText "write-tokens.yaml" ''
    tokens:
      - token: write-token-one # collector-host-a
      - token: write-token-two # collector-host-b
  '';

  readTokensFixture = pkgs.writeText "read-tokens.yaml" ''
    tokens:
      - token: read-token-one # ai-client-a
  '';

  # The newline an editor or `echo` leaves: every `-u admin:admin-password-value`
  # in this file only works if the render script strips it.
  adminPasswordFixture = pkgs.writeText "admin-password" "admin-password-value\n";

  # Per-token scoping: a token may carry `backends`, restricting it to those
  # backends' own routes (raw API + that signal's MCP route for the read
  # tier; the signal's ingest door for the write tier).
  scopedReadTokensFixture = pkgs.writeText "scoped-read-tokens.yaml" ''
    tokens:
      - token: scoped-read-traces-only
        backends: ["traces"]
      - token: unscoped-read-token
  '';
  scopedWriteTokensFixture = pkgs.writeText "scoped-write-tokens.yaml" ''
    tokens:
      - token: scoped-write-metrics-only
        backends: ["metrics"]
      - token: unscoped-write-token
  '';

  # One container-boot test per malformed token file: vmauth must fail
  # closed with a message naming the file and what was wrong.
  mkBadTokensFileTest =
    {
      name,
      tier, # "read" | "write"
      yaml,
      expectInJournal,
      # Further fragments that must all appear (each its own grep).
      alsoExpectInJournal ? [ ],
      # Secrets must never reach the journal: the file holds them.
      expectNotInJournal ? null,
      # Content for the OTHER tier's file, for cross-file checks.
      otherYaml ? null,
      backends ? {
        metrics.enable = true;
      },
    }:
    pkgs.testers.nixosTest {
      name = "victoria-stack-vmauth-${name}";

      containers.machine = {
        imports = [
          module
          testLib.testStartupTimeouts
        ];
        services.victoriaStack = backends // {
          vmauth = {
            "${tier}TokensFile" = "${pkgs.writeText "bad-${tier}-tokens.yaml" yaml}";
          }
          // lib.optionalAttrs (otherYaml != null) {
            "${if tier == "read" then "write" else "read"}TokensFile" =
              "${pkgs.writeText "other-tokens.yaml" otherYaml}";
          };
        };
      };

      testScript = ''
        start_all()
        machine.fail("systemctl is-active vmauth.service")
        machine.succeed(
            "journalctl -u vmauth.service --no-pager | grep -F ${lib.escapeShellArg expectInJournal} > /dev/null"
        )
        ${lib.concatMapStrings (frag: ''
          machine.succeed(
              "journalctl -u vmauth.service --no-pager | grep -F ${lib.escapeShellArg frag} > /dev/null"
          )
        '') alsoExpectInJournal}
        ${lib.optionalString (expectNotInJournal != null) ''
          machine.fail(
              "journalctl -u vmauth.service --no-pager | grep -F ${lib.escapeShellArg expectNotInJournal} > /dev/null"
          )
        ''}
      '';
    };

  # Throwaway server cert for vmauth's own TLS listener.
  selfSignedCert =
    pkgs.runCommand "vmauth-test-self-signed-cert" { nativeBuildInputs = [ pkgs.openssl ]; }
      ''
        mkdir -p $out
        openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
          -subj "/CN=vmauth-test" -addext "subjectAltName=IP:127.0.0.1" \
          -keyout $out/key.pem -out $out/cert.pem
      '';

  # One of the 3 url_map JSON files vmauth's unit points at via its
  # Environment (READ_URL_MAP_FILE / WRITE_URL_MAP_FILE /
  # OPEN_INGEST_PATHS_FILE), parsed.
  urlMapFile =
    prefix: evaluated:
    let
      v =
        lib.findFirst (lib.hasPrefix "${prefix}=") null
          evaluated.config.systemd.services.vmauth.serviceConfig.Environment;
    in
    builtins.fromJSON (builtins.readFile (lib.removePrefix "${prefix}=" v));
in
{
  # --- eval-only ---

  vmauth-hardening-profile = pkgs.runCommand "vmauth-hardening-profile" { } (
    let
      evaluated = evalWith { services.victoriaStack.metrics.enable = true; };
      sc = evaluated.config.systemd.services.vmauth.serviceConfig;
      # The storage services' profile, whole (LimitNOFILE and the readiness
      # probe are separate concerns, see docs/decisions/0015).
      hardeningChecks = {
        "full hardening profile (differs in: ${builtins.toJSON (testLib.hardeningDiff sc)})" =
          testLib.hardeningDiff sc == [ ];
      };
      failed = lib.filterAttrs (_: ok: !ok) hardeningChecks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "vmauth's serviceConfig is missing expected hardening: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # Same wildcard handling as the storage services and the MCP servers: a
  # wildcard ipAddress is not a destination, so the TCP readiness probe
  # must dial loopback.
  vmauth-wildcard-listen-address-readiness-substitutes-loopback =
    pkgs.runCommand "vmauth-wildcard-readiness-substitutes-loopback" { }
      (
        let
          execStartPost =
            ipAddress: port:
            (evalWith {
              services.victoriaStack = {
                metrics.enable = true;
                vmauth = { inherit ipAddress port; };
              };
            }).config.systemd.services.vmauth.serviceConfig.ExecStartPost;
          checks = {
            "IPv4 wildcard" = lib.hasInfix " tcp 127.0.0.1:4204" (execStartPost "0.0.0.0" 4204);
            "IPv6 wildcard" = lib.hasInfix " tcp 127.0.0.1:4204" (execStartPost "::" 4204);
            "specific address is probed as-is" = lib.hasInfix " tcp 10.1.2.3:4204" (
              execStartPost "10.1.2.3" 4204
            );
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "vmauth wildcard readiness substitution broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # The readiness probe (90s deadline) must not expire together with systemd's
  # default start timeout; TimeoutStartSec sits a minute above it, as for the
  # storage services.
  vmauth-start-timeout-leaves-a-minute-above-the-readiness-probe =
    pkgs.runCommand "vmauth-start-timeout-margin" { }
      (
        let
          t = probeAndStartSeconds (
            (evalWith { services.victoriaStack.metrics.enable = true; }).config.systemd.services.vmauth
          );
          checks = {
            "readiness waits up to 90s" = t.probe == 90;
            "TimeoutStartSec is set, in whole seconds" = t.start != null;
            "TimeoutStartSec is the probe plus 60s" = t.start == t.probe + 60;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "vmauth start timeout wrong for: ${builtins.toJSON (builtins.attrNames failed)} (${builtins.toJSON t})"
      );

  write-tier-tokens-use-auto-derived-ingest-map-regardless-of-override =
    pkgs.runCommand "vmauth-write-tier-ignores-openingestpaths-override" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              # Overriding this to [] must NOT also starve authenticated
              # write-tier tokens -- it only ever sizes the unauthenticated/open
              # door. See docs/decisions/0014.
              vmauth.openIngestPaths = [ ];
              vmauth.writeTokensFile = "${writeTokensFixture}";
            };
          };
          envVars = evaluated.config.systemd.services.vmauth.serviceConfig.Environment;
          writeUrlMapVar = lib.findFirst (lib.hasPrefix "WRITE_URL_MAP_FILE=") null envVars;
          parsed =
            if writeUrlMapVar == null then
              null
            else
              builtins.fromJSON (builtins.readFile (lib.removePrefix "WRITE_URL_MAP_FILE=" writeUrlMapVar));
        in
        if writeUrlMapVar != null && parsed != [ ] then
          "echo OK > $out"
        else
          throw ''
            write-tier bearer tokens must route via an always-on ingest map
            derived from autoOpenIngestPaths, independent of
            services.victoriaStack.vmauth.openIngestPaths's own override --
            WRITE_URL_MAP_FILE was ${
              if writeUrlMapVar == null then "missing entirely" else "empty despite metrics.enable = true"
            }, even though openIngestPaths was overridden to [] in this test.
          ''
      );

  concurrency-limits-are-inert-unless-configured =
    pkgs.runCommand "vmauth-concurrency-limits-inert-unless-configured" { }
      (
        let
          unset = evalWith { services.victoriaStack.metrics.enable = true; };
          set = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth = {
                maxConcurrentRequests = 100;
                maxConcurrentPerUserRequests = 10;
              };
            };
          };
          execStartUnset = unset.config.systemd.services.vmauth.serviceConfig.ExecStart;
          execStartSet = set.config.systemd.services.vmauth.serviceConfig.ExecStart;
          checks = {
            "flags absent when unset" =
              !(lib.hasInfix "maxConcurrentRequests" execStartUnset)
              && !(lib.hasInfix "maxConcurrentPerUserRequests" execStartUnset);
            "flags present when set" =
              lib.hasInfix "-maxConcurrentRequests=100" execStartSet
              && lib.hasInfix "-maxConcurrentPerUserRequests=10" execStartSet;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "concurrency-limit options broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # idleConnTimeout always renders (it has a non-null default, unlike the
  # inert-unless-configured options above) -- an override
  # must reach ExecStart; the default's propagation to nginx is tested in
  # tests/nginx.nix.
  idle-conn-timeout-override-reaches-execstart =
    pkgs.runCommand "vmauth-idle-conn-timeout-override-reaches-execstart" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth.idleConnTimeout = "45s";
            };
          };
          execStart = evaluated.config.systemd.services.vmauth.serviceConfig.ExecStart;
        in
        if lib.hasInfix "-http.idleConnTimeout=45s" execStart then
          "echo OK > $out"
        else
          throw "vmauth's idleConnTimeout override did not reach ExecStart: ${execStart}"
      );

  backend-tls-options-are-inert-unless-configured =
    pkgs.runCommand "vmauth-backend-tls-inert-unless-configured" { }
      (
        let
          unset = evalWith { services.victoriaStack.metrics.enable = true; };
          set = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth.backendTls = {
                insecureSkipVerify = true;
                # A path inside the flake source: one outside it (e.g.
                # /etc/ssl/certs/ca-certificates.crt) hits pure-eval's
                # "path outside the flake" restriction. Content is irrelevant.
                caFile = ./lib.nix;
                certFile = "${writeTokensFixture}"; # any string fixture, content irrelevant here
                keyFile = "${readTokensFixture}";
              };
            };
          };
          execStartUnset = unset.config.systemd.services.vmauth.serviceConfig.ExecStart;
          execStartSet = set.config.systemd.services.vmauth.serviceConfig.ExecStart;
          loadCredentialSet = set.config.systemd.services.vmauth.serviceConfig.LoadCredential;
          checks = {
            "flags absent when unset" = !(lib.hasInfix "backend.tls" execStartUnset);
            "insecureSkipVerify flag present" = lib.hasInfix "-backend.tlsInsecureSkipVerify=true" execStartSet;
            "caFile references %d (LoadCredential), not a literal path" =
              lib.hasInfix "-backend.TLSCAFile=%d/backend-tls-ca" execStartSet;
            "caFile staged via LoadCredential" = lib.any (lib.hasPrefix "backend-tls-ca:") loadCredentialSet;
            "certFile/keyFile reference %d (LoadCredential), not a literal path" =
              lib.hasInfix "-backend.TLSCertFile=%d/backend-tls-cert" execStartSet
              && lib.hasInfix "-backend.TLSKeyFile=%d/backend-tls-key" execStartSet;
            "certFile/keyFile staged via LoadCredential" =
              lib.any (lib.hasPrefix "backend-tls-cert:") loadCredentialSet
              && lib.any (lib.hasPrefix "backend-tls-key:") loadCredentialSet;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "backendTls options broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  extra-headers-are-inert-unless-configured =
    pkgs.runCommand "vmauth-extra-headers-inert-unless-configured" { }
      (
        let
          unset = evalWith { services.victoriaStack.metrics.enable = true; };
          set = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth = {
                extraRequestHeaders = [ "TenantID: foobar" ];
                extraResponseHeaders = [ "Server:" ];
              };
            };
          };
          envVar =
            evaluated:
            let
              readUrlMapVar =
                lib.findFirst (lib.hasPrefix "READ_URL_MAP_FILE=") null
                  evaluated.config.systemd.services.vmauth.serviceConfig.Environment;
            in
            builtins.fromJSON (builtins.readFile (lib.removePrefix "READ_URL_MAP_FILE=" readUrlMapVar));
          unsetMap = envVar unset;
          setMap = envVar set;
          # Every url_map file the module builds must carry the headers --
          # including a user-overridden openIngestPaths, which must
          # not bypass withExtraHeaders (it is not applied only to the default).
          fileVar =
            prefix: evaluated:
            let
              v =
                lib.findFirst (lib.hasPrefix "${prefix}=") null
                  evaluated.config.systemd.services.vmauth.serviceConfig.Environment;
            in
            builtins.fromJSON (builtins.readFile (lib.removePrefix "${prefix}=" v));
          withHeaders = lib.all (
            e:
            (e.headers or [ ]) == [
              "Authorization:"
              "TenantID: foobar"
            ]
            && (e.response_headers or [ ]) == [ "Server:" ]
          );
          overridden = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              logs.enable = true;
              vmauth = {
                extraRequestHeaders = [ "TenantID: foobar" ];
                extraResponseHeaders = [ "Server:" ];
                openIngestPaths = [
                  {
                    src_paths = [ "/opentelemetry.*" ];
                    url_prefix = "http://127.0.0.1:8428/";
                  }
                ];
              };
            };
          };
          checks = {
            "headers present in WRITE_URL_MAP_FILE when set" =
              fileVar "WRITE_URL_MAP_FILE" set != [ ] && withHeaders (fileVar "WRITE_URL_MAP_FILE" set);
            "headers present in default OPEN_INGEST_PATHS_FILE (not duplicated by double-wrapping)" =
              fileVar "OPEN_INGEST_PATHS_FILE" set != [ ] && withHeaders (fileVar "OPEN_INGEST_PATHS_FILE" set);
            "headers present in an overridden OPEN_INGEST_PATHS_FILE" =
              builtins.length (fileVar "OPEN_INGEST_PATHS_FILE" overridden) == 1
              && withHeaders (fileVar "OPEN_INGEST_PATHS_FILE" overridden);
            "only the Authorization strip when nothing is configured" = lib.all (
              e: (e.headers or [ ]) == [ "Authorization:" ] && !(e ? response_headers)
            ) unsetMap;
            "headers key present on every entry when set" =
              setMap != [ ]
              && lib.all (
                e:
                (e.headers or [ ]) == [
                  "Authorization:"
                  "TenantID: foobar"
                ]
                && (e.response_headers or [ ]) == [ "Server:" ]
              ) setMap;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "extraRequestHeaders/extraResponseHeaders broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # extraReadUrlMap (the escape hatch for arbitrary extra read routes).
  # Covers both: the route itself reaches READ_URL_MAP_FILE, and
  # a route-specific `headers` entry survives combination with a module-wide
  # extraRequestHeaders default instead of being silently overwritten by `//`.
  extra-read-url-map-entry-headers-combine-with-module-default =
    pkgs.runCommand "vmauth-extra-read-url-map-headers-combine" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth = {
                extraRequestHeaders = [ "TenantID: global-default" ];
                extraResponseHeaders = [ "X-Frame-Options: module-default" ];
                extraReadUrlMap = [
                  {
                    src_paths = [ "/custom-route/.*" ];
                    url_prefix = "http://127.0.0.1:9999/";
                    headers = [ "X-Custom-Route: yes" ];
                    response_headers = [ "X-Frame-Options: route-own" ];
                  }
                ];
              };
            };
          };
          readUrlMapVar =
            lib.findFirst (lib.hasPrefix "READ_URL_MAP_FILE=") null
              evaluated.config.systemd.services.vmauth.serviceConfig.Environment;
          readUrlMap = builtins.fromJSON (
            builtins.readFile (lib.removePrefix "READ_URL_MAP_FILE=" readUrlMapVar)
          );
          customEntry = lib.findFirst (e: e.src_paths == [ "/custom-route/.*" ]) null readUrlMap;
          checks = {
            "custom route reaches READ_URL_MAP_FILE at all" = customEntry != null;
            "custom route's own header survives" = lib.elem "X-Custom-Route: yes" (customEntry.headers or [ ]);
            "module-wide default header is also present (combined, not replaced)" =
              lib.elem "TenantID: global-default"
                (customEntry.headers or [ ]);
            # Order is semantics: for a header both name, vmauth takes the last
            # value, so the route's own must come after the module-wide default.
            "request headers: strip, module default, route's own" =
              customEntry.headers == [
                "Authorization:"
                "TenantID: global-default"
                "X-Custom-Route: yes"
              ];
            "response headers: module default, then route's own" =
              customEntry.response_headers == [
                "X-Frame-Options: module-default"
                "X-Frame-Options: route-own"
              ];
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "extraReadUrlMap header combination broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  secret-options-are-plain-strings-not-nix-paths =
    pkgs.runCommand "vmauth-secret-options-are-plain-strings-not-nix-paths" { }
      (
        let
          evaluated = evalWith { };
          # types.path coerces at option-definition time and a restricted-eval
          # abort is not catchable, so builtins.tryEval cannot observe the
          # crash. Asserting the type itself targets the root cause
          # (docs/decisions/0020): an eval-time crash or a Nix-store secret
          # leak, depending on whether the path exists on the build machine.
          actualType =
            name: evaluated.options.services.victoriaStack.vmauth.${name}.type.nestedTypes.elemType.name;
          wrongTypes = builtins.filter (name: actualType name != "str") [
            "adminPasswordFile"
            "readTokensFile"
            "writeTokensFile"
          ];
        in
        if wrongTypes == [ ] then
          "echo OK > $out"
        else
          throw ''
            vmauth's ${builtins.concatStringsSep ", " wrongTypes} must be
            types.str, not types.path -- interpolating a Nix path forces a
            store copy at eval time (crash if the secret doesn't exist yet
            on the build machine, the normal LoadCredential= case per
            docs/decisions/0008; a plaintext secret leak into the Nix store
            if it does). See docs/decisions/0020.
          ''
      );

  vmauth-auto-enables-when-backend-on = mkNoAssertionsFireCheck {
    name = "vmauth-auto-enables-when-backend-on";
    module = {
      services.victoriaStack.metrics.enable = true;
      # vmauth.enable deliberately left unset -- must auto-default to true
      # via mkDefault (docs/decisions/0002); the
      # combination with nginx (which asserts vmauth.enable) is covered by
      # valid-configuration-no-assertions (tests/assertions.nix), so this check
      # confirms the auto-enabled value directly.
    };
  };

  redundant-write-token-while-writes-already-open-warns = mkWarningFiresCheck {
    name = "redundant-write-token-while-writes-already-open-warns";
    expectMessageSubstring = "writeTokensFile";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          requireAuthForWrites = false;
          writeTokensFile = "${writeTokensFixture}";
        };
      };
    };
  };

  # Control: writeTokensFile alone (requireAuthForWrites left at its true
  # default) is the normal, non-redundant configuration -- must NOT warn.
  write-token-without-open-writes-does-not-warn = mkNoWarningsCheck {
    name = "write-token-without-open-writes-does-not-warn";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
      };
    };
  };

  # --- container-boot ---

  # The string tests above only compare the rendered flags; the binaries bind
  # IPv4 only unless started with -enableTCP6 (an IPv6 -httpListenAddr is a
  # fatal startup error otherwise), so this boots them and talks IPv6.
  ipv6-listeners-serve-over-ipv6 = pkgs.testers.nixosTest {
    name = "victoria-stack-ipv6-listeners-serve-over-ipv6";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        testLib.mcpWithoutDocs
      ];
      services.victoriaStack = {
        metrics = {
          enable = true;
          ipAddress = "::1";
          port = 4201;
          mcp = {
            enable = true;
            ipAddress = "::1";
            port = 4205;
          };
        };
        vmauth = {
          ipAddress = "::1";
          port = 4204;
          pages.ipAddress = "::1";
          pages.port = 4208;
          # The IPv6 wildcard: dual-stack once -enableTCP6 is passed.
          http = {
            enable = true;
            ipAddress = "::";
            port = 8080;
          };
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmstorage.service")
      wait_active(machine, "vminsert.service")
      wait_active(machine, "vmselect.service")
      wait_active(machine, "vmauth.service")
      wait_active(machine, "mcp-victoriametrics.service")

      machine.succeed("curl -sf 'http://[::1]:4201/health'")
      machine.succeed("curl -sf 'http://[::1]:4208/health'")
      machine.succeed("curl -sf 'http://[::1]:4205/health/readiness'")
      # No credential: vmauth answers 401 itself, which is all that is asserted here.
      for url in ("http://[::1]:4204/", "http://[::1]:8080/", "http://127.0.0.1:8080/"):
          code = machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' '{url}'").strip()
          assert code == "401", f"{url} answered {code!r}, expected vmauth's 401"
    '';
  };

  write-paths-open-when-auth-disabled = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-paths-open-when-auth-disabled";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.requireAuthForWrites = false;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      # Open write path -- no credential at all, confirming
      # requireAuthForWrites = false genuinely leaves it unauthenticated.
      # Real OTLP protobuf and wait_until_succeeds, not succeed: see
      # otlpMetricGenerator in tests/lib.nix.
      machine.succeed(
          "${otlpMetric} victoria_stack_vmauth_test_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -X POST -H 'Content-Type: application/x-protobuf' "
          "--data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=victoria_stack_vmauth_test_metric' "
          "| grep victoria_stack_vmauth_test_metric > /dev/null"
      )

      # accessLog is off here, yet the anonymous door always logs: a write
      # nobody authenticated for must leave a trace of where it came from.
      machine.wait_until_succeeds(
          "journalctl -u vmauth.service --no-pager -o cat | grep -F opentelemetry/v1/metrics"
      )
    '';
  };

  write-paths-can-be-closed-entirely-even-with-auth-disabled = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-paths-closed-via-empty-open-ingest-paths";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.requireAuthForWrites = false;
        # Overriding the auto-derived default to [] must close every
        # write path entirely, even with requireAuthForWrites = false --
        # this is the one guard (vmauth.nix's "($openmap[0] | length) > 0"
        # check).
        vmauth.openIngestPaths = [ ];
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      code, body = otlp_status(machine, "http://127.0.0.1:4204/opentelemetry/v1/metrics")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      # vmauth must not even have an unauthenticated user configured: an
      # empty one answers 400 "missing route" instead and hides a regression.
      import json
      cfg = json.loads(machine.succeed("cat /run/vmauth/config.json"))
      assert "unauthorized_user" not in cfg, cfg
    '';
  };

  write-paths-require-write-token-by-default = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-paths-require-write-token-by-default";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        # requireAuthForWrites left at its true default.
        vmauth.writeTokensFile = "${writeTokensFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      # No credential: the write path must reject the request (default
      # requireAuthForWrites = true).
      code, body = otlp_status(machine, "http://127.0.0.1:4204/opentelemetry/v1/metrics")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)

      # With a valid write-tier bearer token: must succeed.
      machine.succeed(
          "${otlpMetric} victoria_stack_vmauth_write_token_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -X POST -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          "-H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=victoria_stack_vmauth_write_token_metric' "
          "| grep victoria_stack_vmauth_write_token_metric > /dev/null"
      )
    '';
  };

  write_token_cannot_read = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-token-cannot-read";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
        vmauth.readTokensFile = "${readTokensFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      # A write-tier token must NOT grant read access -- the whole point
      # of splitting the two tiers (docs/decisions/0003). It is a known user
      # with no read route, so vmauth answers 400 "missing route", not 401.
      code, body = http(
          machine,
          "http://127.0.0.1:4204/metrics/api/v1/query?query=up",
          "-H 'Authorization: Bearer write-token-one'",  # gitleaks:allow
      )
      assert code == "400" and "missing route" in body, (code, body)

      # A read-tier token must succeed on the same read path.
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer read-token-one' "  # gitleaks:allow
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
    '';
  };

  read-path-requires-admin-password-or-token = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-read-path-requires-credential";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.adminPasswordFile = "${adminPasswordFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      # No credential at all: vmauth's own 401, before any backend is asked.
      code, body = http(machine, "http://127.0.0.1:4204/metrics/api/v1/query?query=up")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)

      # A wrong password is a different 401.
      code, body = http(
          machine,
          "http://127.0.0.1:4204/metrics/api/v1/query?query=up",
          "-u admin:not-the-password",  # gitleaks:allow
      )
      assert code == "401" and body.strip() == "Unauthorized", (code, body)

      # Basic Auth with the admin password: must succeed.
      machine.succeed(
          "curl -sf -u admin:admin-password-value "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
    '';
  };

  # A secret replaced while the restart helper is still running must not be
  # lost: the path unit only re-arms once the helper it triggered has finished, so
  # a helper that waits for vmauth to come back leaves a window in which a second
  # replacement is never noticed and vmauth keeps serving a stale copy. vmauth is
  # made slow to start here so the second replacement lands inside that window.
  token-file-replaced-during-a-restart-is-not-lost = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-token-replaced-during-restart";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/read.yaml 0600 root root - tokens:\\n  - token: token-generation-one\\n"
      ];
      # Widens the window in which the first restart is still in progress.
      systemd.services.vmauth.serviceConfig.ExecStartPre = lib.mkAfter [
        "${pkgs.coreutils}/bin/sleep 8"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.readTokensFile = "/var/lib/rotation/read.yaml";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_unit("vmauth-secret-watch-read-tokens.path")

      def status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' "
              "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
          ).strip()

      assert status("token-generation-one") == "200"

      machine.succeed("printf 'tokens:\\n  - token: token-generation-two\\n' > /var/lib/rotation/read.yaml")
      # The first restart is now in progress (vmauth is held in its slow start).
      machine.wait_until_succeeds(
          "systemctl show -p ActiveState --value vmauth.service | grep -x activating > /dev/null", timeout=60
      )
      machine.succeed("printf 'tokens:\\n  - token: token-generation-three\\n' > /var/lib/rotation/read.yaml")

      # The last file written is the one vmauth must end up serving.
      machine.wait_until_succeeds(
          "curl -s -o /dev/null -w '%{http_code}' "
          "-H 'Authorization: Bearer token-generation-three' "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up' | grep -x 200 > /dev/null",
          timeout=120,
      )
      assert status("token-generation-two") == "401"
    '';
  };

  # Credentials are staged copies and config.json is rendered once at start, so
  # without help a replaced token file changes nothing until vmauth restarts
  # (verified: old token kept working after an in-place write and after a rename).
  # The module therefore watches each secret file and restarts vmauth. Covers an
  # in-place write and the write-new-then-rename that sops-nix does.
  token-file-replacement-restarts-vmauth = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-token-rotation-restarts";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      # A runtime path (not a store path) so the test can replace it.
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/read.yaml 0600 root root - tokens:\\n  - token: token-generation-one\\n"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.readTokensFile = "/var/lib/rotation/read.yaml";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_unit("vmauth-secret-watch-read-tokens.path")

      def status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' "
              "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
          ).strip()

      def invocation():
          return machine.succeed("systemctl show -p InvocationID --value vmauth.service").strip()

      def settled():
          # The path unit only re-arms once the restart helper it triggered has
          # finished; a file replaced before that is never noticed. Under load
          # the helper can still be winding down when vmauth already answers,
          # so wait for the quiet state before touching the file.
          machine.wait_until_succeeds(
              "systemctl show -p SubState --value vmauth-secret-watch-read-tokens.path | grep -x waiting > /dev/null",
              timeout=120,
          )
          machine.wait_until_succeeds(
              "systemctl show -p ActiveState --value vmauth-secret-restart.service | grep -x inactive > /dev/null",
              timeout=120,
          )

      def rotated(token, was):
          # vmauth restarts asynchronously after the file changes: first a new
          # unit invocation, then answering with the new token.
          machine.wait_until_succeeds(
              f"test \"$(systemctl show -p InvocationID --value vmauth.service)\" != {was}", timeout=180
          )
          wait_active(machine, "vmauth.service")
          machine.wait_until_succeeds(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' "
              "'http://127.0.0.1:4204/metrics/api/v1/query?query=up' | grep -x 200 > /dev/null",
              timeout=180,
          )

      assert status("token-generation-one") == "200"

      # In-place rewrite.
      settled()
      was = invocation()
      machine.succeed("printf 'tokens:\\n  - token: token-generation-two\\n' > /var/lib/rotation/read.yaml")
      rotated("token-generation-two", was)
      assert status("token-generation-one") == "401"

      # Atomic rename into place.
      settled()
      was = invocation()
      machine.succeed(
          "printf 'tokens:\\n  - token: token-generation-three\\n' > /var/lib/rotation/read.yaml.new"
          " && mv /var/lib/rotation/read.yaml.new /var/lib/rotation/read.yaml"
      )
      rotated("token-generation-three", was)
      assert status("token-generation-two") == "401"

      # A rotation while vmauth is stopped must not start it (try-restart, not
      # restart): an operator who stopped it on purpose keeps it stopped, and
      # the next start picks the new file up.
      settled()
      machine.succeed("systemctl stop vmauth.service")
      ran = machine.succeed("systemctl show -p ExecMainExitTimestampMonotonic --value vmauth-secret-restart.service").strip()
      machine.succeed("printf 'tokens:\\n  - token: token-generation-four\\n' > /var/lib/rotation/read.yaml")
      machine.wait_until_succeeds(
          f"test \"$(systemctl show -p ExecMainExitTimestampMonotonic --value vmauth-secret-restart.service)\" != {ran}",
          timeout=120,
      )
      settled()
      _, state = machine.execute("systemctl is-active vmauth.service")
      state = state.strip()
      assert state == "inactive", f"the restart helper started a stopped vmauth: {state!r}"
      machine.succeed("systemctl start vmauth.service")
      machine.wait_for_open_port(4204)
      assert status("token-generation-four") == "200"
    '';
  };

  # vmauth's flag names are case-sensitive and not uniform: -backend.TLSCAFile,
  # -backend.TLSCertFile and -backend.TLSKeyFile are capitalised, but
  # -backend.tlsInsecureSkipVerify is not. A misspelt one makes vmauth exit with
  # "flag provided but not defined", which an eval-only check cannot see, so this
  # boots vmauth for real with every backendTls option set.
  backend-tls-flags-are-accepted-by-vmauth = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-backend-tls-flags";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.backendTls = {
          caFile = "${selfSignedCert}/cert.pem";
          certFile = "${selfSignedCert}/cert.pem";
          keyFile = "${selfSignedCert}/key.pem";
          insecureSkipVerify = true;
        };
      };
    };

    testScript = ''
      start_all()
      machine.wait_for_open_port(4204, timeout=90)
      machine.succeed("systemctl is-active vmauth.service")
      # The flags reached vmauth with its own spelling.
      cmdline = machine.succeed(
          "tr '\\0' ' ' < /proc/$(systemctl show -p MainPID --value vmauth.service)/cmdline"
      )
      for flag in ("-backend.TLSCAFile=", "-backend.TLSCertFile=", "-backend.TLSKeyFile=",
                   "-backend.tlsInsecureSkipVerify=true"):
          assert flag in cmdline, (flag, cmdline)
    '';
  };

  # The backend TLS files are staged by LoadCredential= like the tokens, so the
  # same restart-on-replacement applies. Each file is replaced in turn and vmauth
  # must come back as a NEW invocation: replacing the CA in place and the cert and
  # key by write-then-rename (what a secrets manager does).
  backend-tls-file-replacement-restarts-vmauth = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-backend-tls-rotation-restarts";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      # Runtime paths (not store paths) so the test can replace them.
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "C /var/lib/rotation/ca.pem 0600 root root - ${selfSignedCert}/cert.pem"
        "C /var/lib/rotation/client.pem 0600 root root - ${selfSignedCert}/cert.pem"
        "C /var/lib/rotation/client.key 0600 root root - ${selfSignedCert}/key.pem"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.backendTls = {
          caFile = "/var/lib/rotation/ca.pem";
          certFile = "/var/lib/rotation/client.pem";
          keyFile = "/var/lib/rotation/client.key";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      for name in ("ca", "cert", "key"):
          machine.wait_for_unit(f"vmauth-secret-watch-backend-tls-{name}.path")

      def invocation():
          return machine.succeed("systemctl show -p InvocationID --value vmauth.service").strip()

      def restarts_after(replace):
          before = invocation()
          machine.succeed(replace)
          machine.wait_until_succeeds(
              f"test \"$(systemctl show -p InvocationID --value vmauth.service)\" != {before}",
              timeout=60,
          )
          wait_active(machine, "vmauth.service")
          machine.wait_for_open_port(4204)

      # In-place write to the CA bundle.
      restarts_after("echo >> /var/lib/rotation/ca.pem")
      # Write-then-rename for the client cert and key.
      restarts_after(
          "cp /var/lib/rotation/client.pem /var/lib/rotation/client.pem.new"
          " && echo >> /var/lib/rotation/client.pem.new"
          " && mv /var/lib/rotation/client.pem.new /var/lib/rotation/client.pem"
      )
      restarts_after(
          "cp /var/lib/rotation/client.key /var/lib/rotation/client.key.new"
          " && echo >> /var/lib/rotation/client.key.new"
          " && mv /var/lib/rotation/client.key.new /var/lib/rotation/client.key"
      )
    '';
  };

  # Reverse of write_token_cannot_read above, and the admin-password
  # equivalent of both -- renderConfig only ever gives the admin user
  # READ_URL_MAP_FILE (nixosModule/victoriaStack/vmauth.nix), so neither
  # a read-tier token nor the admin Basic Auth credential should be able
  # to reach a write path.
  read-token-and-admin-password-cannot-write = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-read-and-admin-cannot-write";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      # A valid credential of the wrong tier has no write route at all: vmauth
      # itself answers "missing route" (a junk body would be rejected by the
      # backend even if it did have one).
      for auth in [
          "-H 'Authorization: Bearer read-token-one'",  # gitleaks:allow
          "-u admin:admin-password-value",  # gitleaks:allow
      ]:
          code, body = otlp_status(machine, "http://127.0.0.1:4204/opentelemetry/v1/metrics", auth)
          assert code == "400" and "missing route" in body, (auth, code, body)

      # Confirm both credentials still work on their actual intended
      # (read) path -- the write rejection above isn't masking a config
      # that broke reads entirely.
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer read-token-one' "  # gitleaks:allow
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
      machine.succeed(
          "curl -sf -u admin:admin-password-value "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
    '';
  };

  # All 3 credential tiers configured simultaneously -- each individual
  # tier is tested in isolation elsewhere, but never together in one
  # config, which is the realistic production shape (docs/decisions/0003
  # covers the write/read split; the admin password is the third tier).
  all-three-credential-tiers-coexist = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-all-three-tiers-coexist";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
          writeTokensFile = "${writeTokensFixture}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      # Each tier's own route succeeds...
      machine.succeed(
          "curl -sf -u admin:admin-password-value "  # gitleaks:allow
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer read-token-one' "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
      machine.succeed(
          "${otlpMetric} victoria_stack_vmauth_all_tiers_test_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          "-X POST -H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=victoria_stack_vmauth_all_tiers_test_metric' "
          "| grep victoria_stack_vmauth_all_tiers_test_metric > /dev/null"
      )

      # ...and no tier can reach outside its own scope, confirming the 3
      # tiers don't interfere with or widen each other when all present
      # at once.
      for auth in [
          "-u admin:admin-password-value",  # gitleaks:allow
          "-H 'Authorization: Bearer read-token-one'",  # gitleaks:allow
      ]:
          code, body = otlp_status(machine, "http://127.0.0.1:4204/opentelemetry/v1/metrics", auth)
          assert code == "400" and "missing route" in body, (auth, code, body)
      # config.json holds every token and the admin password in cleartext:
      # it must stay owner-only (UMask 0177).
      mode = machine.succeed("stat -c %a /run/vmauth/config.json").strip()
      assert mode == "600", f"config.json mode is {mode}, expected 600"
      # A valid write credential has no read route: vmauth's own "missing route".
      code, body = http(
          machine,
          "http://127.0.0.1:4204/metrics/api/v1/query?query=up",
          "-H 'Authorization: Bearer write-token-one'",  # gitleaks:allow
      )
      assert code == "400" and "missing route" in body, (code, body)
    '';
  };

  # Every other test in this file exercises one option/feature at a time
  # in isolation. This is the one real container-boot test combining
  # everything vmauth has a knob for simultaneously -- 3 credential
  # tiers, extraReadUrlMap (the escape hatch route), and
  # extraHeaders/extraResponseHeaders -- confirming they genuinely
  # compose rather than silently interfering with each other.
  # backendTls is deliberately NOT included here: exercising it for real
  # would require fabricating an HTTPS-speaking stand-in backend that
  # doesn't otherwise exist in this stack, which wouldn't verify anything
  # the module actually does in production -- it stays covered by its own
  # eval-only test (backend-tls-options-are-inert-unless-configured
  # in this file).
  full-combination-all-tiers-plus-extra-routes-plus-headers = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-full-combination";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        testLib.mcpWithoutDocs
      ];
      services.victoriaStack = {
        metrics.enable = true;
        metrics.mcp.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
          writeTokensFile = "${writeTokensFixture}";
          extraRequestHeaders = [ "X-Full-Combo-Test: yes" ];
          extraResponseHeaders = [ "X-Full-Combo-Response: yes" ];
          extraReadUrlMap = [
            {
              src_paths = [ "/custom-escape-hatch" ];
              drop_src_path_prefix_parts = 1;
              url_prefix = [ "http://127.0.0.1:4201/select/0/prometheus/api/v1/query" ];
            }
          ];
        };
      };
    };

    testScript = ''
      import re
      ${testLib.waitActivePython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      wait_active(machine, "mcp-victoriametrics.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      # All 3 tiers still independently work with every other feature
      # configured at once.
      machine.succeed(
          "curl -sf -u admin:admin-password-value "  # gitleaks:allow
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer read-token-one' "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
      )
      machine.succeed(
          "${otlpMetric} victoria_stack_vmauth_full_combo_test_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          "-X POST -H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=victoria_stack_vmauth_full_combo_test_metric' "
          "| grep victoria_stack_vmauth_full_combo_test_metric > /dev/null"
      )

      # extraReadUrlMap's custom route is reachable, requires a real
      # credential same as the built-in routes, and the response carries
      # both the custom route's own header behavior and the
      # module-wide extraResponseHeaders.
      machine.succeed(
          "curl -sf -u admin:admin-password-value "  # gitleaks:allow
          "'http://127.0.0.1:4204/custom-escape-hatch?query=up'"
      )
      code, body = http(machine, "http://127.0.0.1:4204/custom-escape-hatch?query=up")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      machine.succeed(
          "curl -sfD - -u admin:admin-password-value "
          "'http://127.0.0.1:4204/custom-escape-hatch?query=up' "
          "| grep -i '^X-Full-Combo-Response: yes' > /dev/null"
      )
      # MCP stays reachable with the admin credential alongside everything
      # above, still behind auth, and still carries the module-wide
      # response header.
      mcp_init = (
          "-X POST 'http://127.0.0.1:4204/mcp/metrics' "
          "-H 'Content-Type: application/json' "
          "-H 'Accept: application/json, text/event-stream' "
          "-d '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":"
          "{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},"
          "\"clientInfo\":{\"name\":\"combo-test\",\"version\":\"1\"}}}'"
      )
      # The status line and headers are kept and checked here: behind `curl -sf | grep -q`
      # a failure says nothing, and the pipeline itself fails (curl exit 23) when grep -q
      # exits before curl has written everything.
      status, headers = machine.execute(
          f"curl -sS -D - -o /dev/null -u admin:admin-password-value {mcp_init} 2>&1"  # gitleaks:allow
      )
      assert status == 0 and headers.startswith("HTTP/1.1 200"), (status, headers)
      assert re.search(r"(?im)^X-Full-Combo-Response: yes\r?$", headers), headers
      out = machine.succeed(f"curl -s -w '\\n%{{http_code}}' {mcp_init}")
      body, code = out.rsplit("\n", 1)
      assert code.strip() == "401" and "missing 'Authorization'" in body, (code, body)

      # extraRequestHeaders reaching the real outbound backend request
      # (not just the generated config) isn't independently observable
      # here -- VictoriaMetrics' own log doesn't surface custom request
      # headers. That it genuinely
      # merges into the config is already covered by this file's
      # extra-headers-are-inert-unless-configured eval-only check; this
      # test's job is confirming the setting doesn't break anything when
      # combined with everything else above.
    '';
  };

  # requireAuthForWrites = true is the default, and vmauth auto-enables
  # the moment any backend is enabled -- so "backend enabled, nothing
  # else configured" (no writeTokensFile at all) is the single most
  # common shape a new user hits, not an edge case. Confirms the write
  # path genuinely, consistently rejects every request in that default
  # state (never silently falls back to open) -- the counterpart to
  # write-paths-require-write-token-by-default above, which always
  # configured a writeTokensFile; this is the "never configured one"
  # case, deliberately left unwarned (see the `warnings` comment in
  # nixosModule/victoriaStack/vmauth.nix).
  write-paths-reject-everything-when-no-write-tokens-file-configured = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-no-write-tokens-file-rejects-all-writes";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        # requireAuthForWrites left at its true default; writeTokensFile
        # deliberately left unset.
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      code, body = otlp_status(machine, "http://127.0.0.1:4204/opentelemetry/v1/metrics")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      # Confirms there is no credential of any form (correctly-shaped or
      # not) that could open the write path in this state.
      code, body = otlp_status(
          machine,
          "http://127.0.0.1:4204/opentelemetry/v1/metrics",
          "-H 'Authorization: Bearer anything-at-all'",  # gitleaks:allow
      )
      assert code == "401" and "Unauthorized" in body, (code, body)
    '';
  };

  # vmauth builds symmetric url_map entries for all 3 signal types
  # (nixosModule/victoriaStack/vmauth.nix), but every other container
  # test in this file exclusively exercises the metrics route. A regex
  # typo or wrong drop_src_path_prefix_parts specific to logs or traces
  # would pass every other test. This test exercises all 3 through
  # vmauth's actual routing+auth.
  all-three-signal-types-reachable-end-to-end-through-vmauth = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-all-signal-types-end-to-end";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          requireAuthForWrites = false;
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      wait_active(machine, "vmstorage.service")
      wait_active(machine, "vminsert.service")
      wait_active(machine, "vmselect.service")
      wait_active(machine, "victorialogs.service")
      wait_active(machine, "victoriatraces.service")
      machine.wait_for_open_port(4204)

      # Metrics: write via the auto-open ingest door, read via the
      # /metrics/ prefix with the admin credential.
      machine.succeed(
          "${otlpMetric} victoria_stack_vmauth_e2e_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -X POST -H 'Content-Type: application/x-protobuf' "  # gitleaks:allow
          "--data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      machine.wait_until_succeeds(
          "curl -sf -u admin:admin-password-value "
          "'http://127.0.0.1:4204/metrics/api/v1/query?query=victoria_stack_vmauth_e2e_metric' "
          "| grep victoria_stack_vmauth_e2e_metric > /dev/null"
      )

      # Logs: written directly against the backend's own port, bypassing
      # vmauth entirely -- vmauth's only real supported write path for
      # logs is systemd-journal-upload's own wire format (exercised by
      # the dedicated collector cross-container tests elsewhere); the
      # read tier's own url_map is a closed allow-list under /select/*
      # only (docs/decisions/0021) and genuinely cannot reach
      # /insert/jsonline -- see
      # read-tier-is-genuinely-read-only below. This test's own goal is
      # proving vmauth's READ routing works for all 3 signals, not
      # re-proving every possible write path.
      machine.succeed(
          "echo '{\"log\":{\"level\":\"info\",\"message\":\"victoria_stack_vmauth_e2e_log\"}"
          ",\"date\":\"0\",\"stream\":\"roundtrip\"}' | "
          "curl -sf -X POST -H 'Content-Type: application/stream+json' --data-binary @- "  # gitleaks:allow
          "'http://127.0.0.1:4202/insert/jsonline?_stream_fields=stream&_time_field=date&_msg_field=log.message'"
      )
      machine.wait_until_succeeds(
          "curl -sf -u admin:admin-password-value "
          "'http://127.0.0.1:4204/logs/select/logsql/query' -d 'query=victoria_stack_vmauth_e2e_log' "
          "| grep victoria_stack_vmauth_e2e_log > /dev/null"
      )

      # Traces: write via the auto-open OTLP ingest door, read via the
      # /traces/ prefix (Jaeger API) with the admin credential.
      machine.succeed(
          "now=$(date +%s%N); "
          "payload=$(cat <<JSON\n"
          "{\"resourceSpans\":[{\"resource\":{\"attributes\":["
          "{\"key\":\"service.name\",\"value\":{\"stringValue\":\"victoria_stack_vmauth_e2e_service\"}}"
          "]},\"scopeSpans\":[{\"spans\":[{"
          "\"traceId\":\"00000000000000000000000000000003\","
          "\"spanId\":\"0000000000000003\","
          "\"name\":\"victoria_stack_vmauth_e2e_span\","
          "\"kind\":1,"
          "\"startTimeUnixNano\":\"$now\","
          "\"endTimeUnixNano\":\"$now\""
          "}]}]}]}\nJSON\n); "
          "curl -sf -X POST -H 'Content-Type: application/json' --data-binary \"$payload\" "  # gitleaks:allow
          "'http://127.0.0.1:4204/insert/opentelemetry/v1/traces'"
      )
      machine.wait_until_succeeds(
          "curl -sf -u admin:admin-password-value "
          "'http://127.0.0.1:4204/traces/select/jaeger/api/services' "
          "| grep victoria_stack_vmauth_e2e_service > /dev/null"
      )
    '';
  };

  no-op-without-any-backend-enabled = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-no-op-without-backend";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack.vmauth.enable = true;
      # Deliberately no backend enabled at all.
    };

    testScript = ''
      start_all()
      # vmauth.service must simply not exist / not be wanted -- nothing to
      # front, so it shouldn't even try to start (docs/decisions/0002).
      machine.fail("systemctl status vmauth.service")
    '';
  };

  # vmauth.package defaults to nixpkgs' victoriametrics (the cluster build has
  # no vmauth binary, ADR 0007/0033); this checks the default reaches
  # ExecStart and that an override does.
  #
  # lib.hasPrefix, not lib.hasInfix: a regex needle carrying store-path
  # context makes builtins.match refuse to compile ("is not allowed to
  # refer to a store path"). ExecStart
  # always starts with "${package}/bin/vmauth ...", so a prefix check
  # (plain string-length comparison, no regex) is both sufficient and safe.
  package-override-takes-effect = pkgs.runCommand "vmauth-package-override-takes-effect" { } (
    let
      overridePackage = pkgs.hello; # any derivation with a /bin -- content irrelevant, only the store path is checked
      evaluated = evalWith {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.package = overridePackage;
        };
      };
      execStart = evaluated.config.systemd.services.vmauth.serviceConfig.ExecStart;
    in
    if lib.hasPrefix "${overridePackage}/bin/vmauth" execStart then
      "echo OK > $out"
    else
      throw "vmauth's ExecStart did not resolve through the overridden package: ${execStart}"
  );

  # vmauth.package is `mkDefault` the cluster package (vmauth is built from
  # the same -cluster tag as vminsert/vmselect/vmstorage, docs/decisions/0007);
  # the default does not depend on which backends are enabled.
  package-default-is-the-cluster-package = pkgs.runCommand "vmauth-package-default" { } (
    let
      clusterPackage = nixosModule.packages.${pkgs.stdenv.hostPlatform.system}.victoriametrics-cluster;
      evaluated = evalWith { services.victoriaStack.logs.enable = true; };
      execStart = evaluated.config.systemd.services.vmauth.serviceConfig.ExecStart;
    in
    if lib.hasPrefix "${clusterPackage}/bin/vmauth" execStart then
      "echo OK > $out"
    else
      throw "vmauth's default package did not resolve to the cluster package: ${execStart}"
  );

  # A vmauth older than 1.138.0 rejects the config the module renders
  # (`access_log` is only accepted from that release; docs/decisions/0007).
  # Fake packages: only the version matters at evaluation time.
  package-below-the-floor-warns =
    let
      fake = pkgs.runCommand "vmauth-1.137.9" { version = "1.137.9"; } "mkdir -p $out/bin";
    in
    mkWarningFiresCheck {
      name = "vmauth-package-below-the-floor-warns";
      expectMessageSubstring = "1.138.0";
      module = {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.package = fake;
        };
      };
    };

  package-at-the-floor-does-not-warn =
    let
      fake = pkgs.runCommand "vmauth-1.138.0" { version = "1.138.0"; } "mkdir -p $out/bin";
    in
    mkNoWarningsCheck {
      name = "vmauth-package-at-the-floor-does-not-warn";
      module = {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.package = fake;
        };
      };
    };

  # No version at all (name without one, no `version` attribute) must not
  # crash evaluation or warn.
  package-without-a-version-does-not-warn =
    let
      fake = pkgs.runCommand "vmauth" { } "mkdir -p $out/bin";
    in
    mkNoWarningsCheck {
      name = "vmauth-package-without-a-version-does-not-warn";
      module = {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.package = fake;
        };
      };
    };

  # docs/decisions/0021 -- the read tier (readTokensFile/adminPasswordFile)
  # must not be a blanket passthrough to each backend's ENTIRE native HTTP API:
  # a read-token must not be able to POST to /api/v1/import (write arbitrary
  # data) or /api/v1/admin/tsdb/delete_series (permanently delete data).
  # This is the regression guard: confirms
  # the read tier can reach real read endpoints but NOT real write/
  # destructive ones, for all 3 backends, with both credential types
  # (admin password and read token) that share the exact same url_map.
  read-tier-is-genuinely-read-only = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-read-tier-is-genuinely-read-only";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      wait_active(machine, "vmstorage.service")
      wait_active(machine, "vminsert.service")
      wait_active(machine, "vmselect.service")
      wait_active(machine, "victorialogs.service")
      wait_active(machine, "victoriatraces.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)
      machine.wait_for_open_port(4202)
      machine.wait_for_open_port(4203)

      # Seed real data directly against each backend (bypassing vmauth
      # entirely -- this test is about vmauth's own routing restrictions,
      # not re-proving each backend's own ingest API).
      machine.succeed(
          "curl -sf -X POST --data-binary "
          "'victoria_stack_readonly_probe_metric 1' "
          "'http://127.0.0.1:4209/insert/0/prometheus/api/v1/import/prometheus'"
      )
      machine.succeed(
          "echo '{\"log\":{\"level\":\"info\",\"message\":\"victoria_stack_readonly_probe_log\"}"
          ",\"date\":\"0\",\"stream\":\"roundtrip\"}' | "
          "curl -sf -X POST -H 'Content-Type: application/stream+json' --data-binary @- "
          "'http://127.0.0.1:4202/insert/jsonline?_stream_fields=stream&_time_field=date&_msg_field=log.message'"
      )

      # vmauth's own refusal, not a backend 4xx or a connection error.
      def no_route(cred, extra, url):
          code, body = http(machine, url, cred, extra)
          assert code == "400" and "missing route" in body, (url, cred, code, body)

      for cred in ["-u admin:admin-password-value", "-H 'Authorization: Bearer read-token-one'"]:
          # --- metrics: real read endpoints still work ---
          machine.wait_until_succeeds(
              f"curl -sf {cred} 'http://127.0.0.1:4204/metrics/api/v1/query"
              "?query=victoria_stack_readonly_probe_metric' "
              "| grep victoria_stack_readonly_probe_metric > /dev/null"
          )
          machine.succeed(
              f"curl -sf {cred} -d 'match[]=victoria_stack_readonly_probe_metric' "
              "'http://127.0.0.1:4204/metrics/api/v1/series'"
          )
          machine.succeed(
              f"curl -sf {cred} 'http://127.0.0.1:4204/metrics/api/v1/labels'"
          )
          # Grafana's Metrics browser needs this next to label/__name__/values.
          machine.succeed(
              f"curl -sf {cred} 'http://127.0.0.1:4204/metrics/api/v1/metadata'"
          )
          machine.succeed(
              f"curl -sf {cred} 'http://127.0.0.1:4204/metrics/api/v1/label/__name__/values' "
              "| grep victoria_stack_readonly_probe_metric > /dev/null"
          )
          # Prometheus federation is a read and stays reachable.
          machine.wait_until_succeeds(
              f"curl -sf {cred} -G -d 'match[]=victoria_stack_readonly_probe_metric' "
              "'http://127.0.0.1:4204/metrics/federate' "
              "| grep victoria_stack_readonly_probe_metric > /dev/null"
          )
          # --- metrics: real write/destructive endpoints are rejected ---
          no_route(
              cred,
              "-X POST --data-binary "
              "'{\"metric\":{\"__name__\":\"victoria_stack_should_never_land\"},"
              "\"values\":[1],\"timestamps\":[0]}'",
              "http://127.0.0.1:4204/metrics/api/v1/import",
          )
          no_route(
              cred,
              "-X POST --data-binary 'match[]=victoria_stack_readonly_probe_metric'",
              "http://127.0.0.1:4204/metrics/api/v1/admin/tsdb/delete_series",
          )

          # --- logs: real read endpoint still works ---
          machine.wait_until_succeeds(
              f"curl -sf {cred} 'http://127.0.0.1:4204/logs/select/logsql/query' "
              "-d 'query=victoria_stack_readonly_probe_log' "
              "| grep victoria_stack_readonly_probe_log > /dev/null"
          )
          # --- logs: real write endpoint is rejected ---
          no_route(
              cred,
              "-X POST -H 'Content-Type: application/stream+json' "
              "--data-binary '{\"log\":{\"level\":\"info\",\"message\":\"x\"},"
              "\"date\":\"0\",\"stream\":\"x\"}'",
              "http://127.0.0.1:4204/logs/insert/jsonline"
              "?_stream_fields=stream&_time_field=date&_msg_field=log.message",
          )

          # --- traces: real read endpoint still works ---
          machine.succeed(
              f"curl -sf {cred} 'http://127.0.0.1:4204/traces/select/jaeger/api/services'"
          )
          # --- traces: real write endpoint is rejected ---
          no_route(
              cred,
              "-X POST -H 'Content-Type: application/json' --data-binary '{}'",
              "http://127.0.0.1:4204/traces/insert/opentelemetry/v1/traces",
          )
    '';
  };

  # Closed-world assertion: the read tier's whole route table, spelled out. A
  # widened pattern (an export that also matches /import, a label-values regex
  # that swallows /api/v1/...) or a dropped endpoint (federate) changes this list.
  read-tier-url-map-is-a-closed-allow-list-not-a-wildcard =
    pkgs.runCommand "vmauth-read-tier-closed-allow-list" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics = {
                enable = true;
                mcp.enable = true;
              };
              logs = {
                enable = true;
                mcp.enable = true;
              };
              traces = {
                enable = true;
                mcp.enable = true;
              };
            };
          };
          readUrlMap = urlMapFile "READ_URL_MAP_FILE" evaluated;
          got = map (e: {
            inherit (e) src_paths drop_src_path_prefix_parts;
          }) readUrlMap;
          expected = [
            {
              src_paths = [
                "/metrics/api/v1/query"
                "/metrics/api/v1/query_range"
                "/metrics/api/v1/series"
                "/metrics/api/v1/labels"
                "/metrics/api/v1/label/.+/values"
                "/metrics/api/v1/metadata"
                "/metrics/api/v1/export.*"
                "/metrics/federate"
              ];
              drop_src_path_prefix_parts = 1;
            }
            {
              src_paths = [ "/logs/select/.*" ];
              drop_src_path_prefix_parts = 1;
            }
            {
              src_paths = [ "/traces/select/.*" ];
              drop_src_path_prefix_parts = 1;
            }
            {
              src_paths = [ "/mcp/metrics(/.*)?" ];
              drop_src_path_prefix_parts = 2;
            }
            {
              src_paths = [ "/mcp/logs(/.*)?" ];
              drop_src_path_prefix_parts = 2;
            }
            {
              src_paths = [ "/mcp/traces(/.*)?" ];
              drop_src_path_prefix_parts = 2;
            }
          ];
        in
        if got == expected then
          "echo OK > $out"
        else
          throw ''
            The read tier's route table changed.
            expected: ${builtins.toJSON expected}
            got:      ${builtins.toJSON got}
          ''
      );

  # yq parses a `tokens:` key that's absent or not a list without ever
  # failing (exit 0, JSON `null` or a bare string) -- jq's own downstream
  # failure on that shape ("Cannot iterate over null (null)") names
  # neither the file nor the expected shape. This test pins the legible
  # failure mode of vmauth-render-config's validate_tokens_shape guard.
  malformed-read-tokens-file-fails-with-a-legible-error = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-malformed-read-tokens-legible-error";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.readTokensFile = "${pkgs.writeText "malformed-read-tokens.yaml" ''
          not_tokens:
            - this-key-is-wrong
        ''}";
      };
    };

    testScript = ''
      start_all()
      # The service must still fail closed (a typo must not silently serve
      # zero tokens), and legibly, naming the file and expected shape.
      machine.fail("systemctl is-active vmauth.service")
      machine.succeed(
          "journalctl -u vmauth.service --no-pager "
          "| grep \"readTokensFile must contain a top-level 'tokens:' key\" > /dev/null"
      )
    '';
  };

  # Mirror of the read-tier test above for writeTokensFile -- the two
  # share validate_tokens_shape but are separate branches in the script.
  malformed-write-tokens-file-fails-with-a-legible-error = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-malformed-write-tokens-legible-error";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${pkgs.writeText "malformed-write-tokens.yaml" ''
          not_tokens:
            - this-key-is-wrong
        ''}";
      };
    };

    testScript = ''
      start_all()
      machine.fail("systemctl is-active vmauth.service")
      machine.succeed(
          "journalctl -u vmauth.service --no-pager "
          "| grep \"writeTokensFile must contain a top-level 'tokens:' key\" > /dev/null"
      )
    '';
  };

  # No /mcp/* route may exist anywhere unless that service's own MCP is on.
  mcp-url-map-entries-absent-when-mcp-disabled =
    pkgs.runCommand "vmauth-no-mcp-routes-when-mcp-disabled" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              logs.enable = true;
              traces.enable = true;
              # every *.mcp.enable left at its false default
            };
          };
          mentionsMcp = e: lib.any (lib.hasPrefix "/mcp") (e.src_paths or [ ]);
        in
        if !(lib.any mentionsMcp (urlMapFile "READ_URL_MAP_FILE" evaluated)) then
          "echo OK > $out"
        else
          throw "found an /mcp route in the read url_map with every mcp.enable = false"
      );

  # The vmauth side of the effectiveUrl seam (docs/decisions/0019): every
  # url_prefix this module builds for a backend derives from effectiveUrl;
  # metrics writes derive from effectiveInsertUrl (vminsert is its own process).
  vmauth-url-prefixes-use-effective-url =
    pkgs.runCommand "vmauth-url-prefixes-use-effective-url" { }
      (
        let
          fake = n: "http://${n}.example.invalid:9999";
          evaluated = evalWith {
            services.victoriaStack = {
              metrics = {
                enable = true;
                effectiveUrl = lib.mkForce (fake "m");
                effectiveInsertUrl = lib.mkForce (fake "i");
              };
              logs = {
                enable = true;
                effectiveUrl = lib.mkForce (fake "l");
              };
              traces = {
                enable = true;
                effectiveUrl = lib.mkForce (fake "t");
              };
            };
          };
          prefixes = file: map (e: e.url_prefix) (urlMapFile file evaluated);
          expectedRead = [
            "${fake "m"}/select/0/prometheus/"
            "${fake "l"}/"
            "${fake "t"}/"
          ];
          expectedWrite = [
            "${fake "i"}/insert/0/"
            "${fake "l"}/"
            "${fake "t"}/"
          ];
          checks = {
            "read url_map" = prefixes "READ_URL_MAP_FILE" == expectedRead;
            "write url_map" = prefixes "WRITE_URL_MAP_FILE" == expectedWrite;
            "open ingest paths" = prefixes "OPEN_INGEST_PATHS_FILE" == expectedWrite;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "url_prefix did not track effectiveUrl for: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # openIngestPaths overridden to exactly ONE entry (metrics' own door)
  # while logs and traces are also enabled: only metrics' unauthenticated
  # door opens; logs'/traces' stay closed to anonymous callers -- yet a
  # write-tier token still reaches them (docs/decisions/0014: the write
  # tier never follows the open-door override).
  open-ingest-paths-genuine-partial-override = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-open-ingest-paths-partial-override";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        vmauth = {
          requireAuthForWrites = false;
          writeTokensFile = "${writeTokensFixture}";
          openIngestPaths = [
            {
              src_paths = [ "/opentelemetry.*" ];
              # vminsert's tenant-0 OTLP path, as the module derives it.
              url_prefix = "http://127.0.0.1:4209/insert/0/";
            }
          ];
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      machine.succeed(
          "${otlpMetric} victoria_stack_partial_override_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          "curl -sf -X POST -H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
          "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )

      def status(extra, path):
          return machine.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' -X POST {extra} --data-binary '{{}}' "
              f"'http://127.0.0.1:4204{path}'"
          )

      for path in ["/insert/journald/upload", "/insert/opentelemetry/v1/traces"]:
          anon = status("", path)
          assert anon == "401", f"anonymous POST to {path} should be rejected (401), got {anon}"
          authed = status("-H 'Authorization: Bearer write-token-one'", path)  # gitleaks:allow
          assert authed != "401", f"write-tier token must still reach {path}, got {authed}"
    '';
  };

  # vmauth.extraFlags is the generic pass-through, same as the storage
  # services' extraFlags: reaches ExecStart verbatim, and last.
  vmauth-extra-flags-reach-execstart-verbatim =
    pkgs.runCommand "vmauth-extra-flags-reach-execstart" { }
      (
        let
          execStart = m: (evalWith m).config.systemd.services.vmauth.serviceConfig.ExecStart;
          # ExecStart is shell-escaped: strip the quotes to compare flags as text.
          unq = lib.replaceStrings [ "'" ] [ "" ];
          unset = execStart { services.victoriaStack.metrics.enable = true; };
          set = execStart {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth.extraFlags = [
                "-http.maxGracefulShutdownDuration=5s"
                "-memory.allowedPercent=50"
              ];
            };
          };
          checks = {
            "absent by default" = !(lib.hasInfix "-memory.allowedPercent" unset);
            "flags present verbatim" =
              lib.hasInfix "-http.maxGracefulShutdownDuration=5s -memory.allowedPercent=50" (unq set);
            "flags are last" = lib.hasSuffix "-http.maxGracefulShutdownDuration=5s -memory.allowedPercent=50" (
              unq set
            );
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "vmauth.extraFlags broken: ${builtins.toJSON (builtins.attrNames failed)}\n${set}"
      );

  # A vmauth that dies at start (here: a flag it does not know) must fail the
  # start at once, not leave the TCP probe dialling a port nobody listens on
  # for its whole 90s.
  broken-vmauth-fails-when-its-main-process-dies-not-at-the-deadline = pkgs.testers.nixosTest {
    name = "victoria-stack-broken-vmauth";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.extraFlags = [ "-noSuchFlag=1" ];
      };
      # A unit failing in a loop keeps the container's boot job pending.
      systemd.services.vmauth.wantedBy = lib.mkForce [ ];
    };

    testScript = ''
      ${testLib.brokenUnitFailureSeconds}
      start_all()
      took = broken_unit_failure_seconds(machine, "vmauth.service")
      print(f"vmauth.service: probe gave up {took:.1f}s after the start")
    '';
  };

  # extraFlags used for something real: the running vmauth accepts the flag
  # and reports it on its own /flags page. (TLS, listeners and auth flags are
  # rejected at build time instead: the https door is the supported route.)
  vmauth-extra-flag-reaches-the-running-process = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-extra-flag-live";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.extraFlags = [ "-http.maxGracefulShutdownDuration=7s" ];
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4208)
      flags = machine.succeed("curl -sf http://127.0.0.1:4208/flags")
      # /flags prints values quoted: -http.maxGracefulShutdownDuration="7s"
      assert '-http.maxGracefulShutdownDuration="7s"' in flags, flags
    '';
  };

  # --- extraWriteUrlMap ---

  extra-write-url-map-reaches-only-the-write-tier-file =
    pkgs.runCommand "vmauth-extra-write-url-map-write-tier-only" { }
      (
        let
          entry = {
            src_paths = [ "/write" ];
            url_prefix = "http://127.0.0.1:4201/";
          };
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              vmauth = {
                extraWriteUrlMap = [ entry ];
                extraRequestHeaders = [ "X-Extra-Write: yes" ];
              };
            };
          };
          has = file: lib.any (e: e.src_paths == entry.src_paths) (urlMapFile file evaluated);
          written = lib.findFirst (e: e.src_paths == entry.src_paths) null (
            urlMapFile "WRITE_URL_MAP_FILE" evaluated
          );
          checks = {
            "in the write-tier url_map" = has "WRITE_URL_MAP_FILE";
            "NOT in the read-tier url_map" = !(has "READ_URL_MAP_FILE");
            "NOT in the open (unauthenticated) ingest paths" = !(has "OPEN_INGEST_PATHS_FILE");
            "module-wide headers apply" =
              written != null
              &&
                written.headers == [
                  "Authorization:"
                  "X-Extra-Write: yes"
                ];
            "auto-derived write routes still present" = lib.any (e: e.src_paths == [ "/opentelemetry.*" ]) (
              urlMapFile "WRITE_URL_MAP_FILE" evaluated
            );
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "extraWriteUrlMap wiring broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # The escape hatch is the operator's own responsibility (no allow-list
  # enforced, ADR 0021 covers only the built-in routes) -- but a pattern
  # that matches EVERY path is almost certainly a mistake, so it warns.
  extra-url-map-match-everything-pattern-warns = mkWarningFiresCheck {
    name = "extra-url-map-match-everything-pattern-warns";
    expectMessageSubstring = "matches every path";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.extraWriteUrlMap = [
          {
            src_paths = [ "/.*" ];
            url_prefix = "http://127.0.0.1:4201/";
          }
        ];
      };
    };
  };

  extra-read-url-map-match-everything-pattern-warns = mkWarningFiresCheck {
    name = "extra-read-url-map-match-everything-pattern-warns";
    expectMessageSubstring = "matches every path";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.extraReadUrlMap = [
          {
            src_paths = [ ".*" ];
            url_prefix = "http://127.0.0.1:4201/";
          }
        ];
      };
    };
  };

  extra-url-map-narrow-patterns-do-not-warn = mkNoWarningsCheck {
    name = "extra-url-map-narrow-patterns-do-not-warn";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          extraWriteUrlMap = [
            {
              src_paths = [ "/write" ];
              url_prefix = "http://127.0.0.1:4201/";
            }
            {
              src_paths = [ "/api/v1/write.*" ];
              url_prefix = "http://127.0.0.1:4201/";
            }
          ];
          extraReadUrlMap = [
            {
              src_paths = [ "/custom/.*" ];
              url_prefix = "http://127.0.0.1:4201/";
            }
          ];
        };
      };
    };
  };

  # A real InfluxDB-line-protocol write through the escape hatch lands, and
  # the read tier cannot reach the same path (the property ADR 0021 exists
  # to guarantee).
  extra-write-url-map-lands-data-and-stays-closed-to-the-read-tier = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-extra-write-url-map";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
          writeTokensFile = "${writeTokensFixture}";
          extraWriteUrlMap = [
            {
              src_paths = [ "/write" ];
              # vminsert's InfluxDB endpoint for tenant 0.
              url_prefix = "http://127.0.0.1:4209/insert/0/influx/";
            }
          ];
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      line = "influx_extra_write_test,host=a value=42"
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          f"-X POST --data-binary '{line}' 'http://127.0.0.1:4204/write'"
      )
      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=influx_extra_write_test_value' "
          "| grep '\"value\"' > /dev/null"
      )

      def status(auth):
          return machine.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' {auth} -X POST "
              f"--data-binary '{line}' 'http://127.0.0.1:4204/write'"
          )

      for name, auth in [
          ("read-tier token", "-H 'Authorization: Bearer read-token-one'"),  # gitleaks:allow
          ("admin", "-u admin:admin-password-value"),  # gitleaks:allow
          ("anonymous", ""),
      ]:
          code = status(auth)
          assert code in ("400", "401", "403"), f"{name} must not reach /write, got {code}"
    '';
  };

  # --- per-token scoping ---

  scoped-read-token-reaches-only-its-backends = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-scoped-read-token";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        testLib.mcpWithoutDocs
      ];
      services.victoriaStack = {
        metrics = {
          enable = true;
          mcp.enable = true;
        };
        logs = {
          enable = true;
          mcp.enable = true;
        };
        traces = {
          enable = true;
          mcp.enable = true;
        };
        vmauth.readTokensFile = "${scopedReadTokensFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      for unit in ["mcp-victoriametrics", "mcp-victorialogs", "mcp-victoriatraces"]:
          wait_active(machine, f"{unit}.service")
      machine.wait_for_open_port(4204)

      scoped = "-H 'Authorization: Bearer scoped-read-traces-only'"  # gitleaks:allow
      unscoped = "-H 'Authorization: Bearer unscoped-read-token'"  # gitleaks:allow
      init = (
          "-X POST -H 'Content-Type: application/json' "
          "-H 'Accept: application/json, text/event-stream' "
          "-d '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":"
          "{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},"
          "\"clientInfo\":{\"name\":\"scope-test\",\"version\":\"1\"}}}'"
      )

      def code(auth, path, extra=""):
          return machine.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' {auth} {extra} 'http://127.0.0.1:4204{path}'"
          )

      # The scoped token reaches its own backend: raw API and MCP route.
      assert code(scoped, "/traces/select/jaeger/api/services") == "200"
      assert code(scoped, "/mcp/traces", init) == "200"

      # ...and nothing else, on either surface.
      # A valid-but-unrouted request is vmauth's own 400 "missing route"; any
      # other status would mean the request reached a backend.
      for path in ["/metrics/api/v1/labels", "/logs/select/logsql/query?query=*"]:
          c = code(scoped, path)
          assert c == "400", f"scoped token reached {path}: {c}"
      for path in ["/mcp/metrics", "/mcp/logs"]:
          c = code(scoped, path, init)
          assert c == "400", f"scoped token reached {path}: {c}"

      # An unscoped token still reaches everything (backward compatible).
      assert code(unscoped, "/metrics/api/v1/labels") == "200"
      # (the /logs probe above needs this control: without it a 400 could be a
      # backend rejecting the query rather than vmauth having no route)
      assert code(unscoped, "/logs/select/logsql/query?query=*") == "200"
      assert code(unscoped, "/traces/select/jaeger/api/services") == "200"
      assert code(unscoped, "/mcp/logs", init) == "200"

      # Backward-compat guarantee at the config level: an unscoped token's
      # url_map is exactly the full read url_map; a scoped one is a strict
      # subset.
      users = json.loads(machine.succeed("cat /run/vmauth/config.json"))["users"]
      by_token = {u["bearer_token"]: u["url_map"] for u in users}
      full = by_token["unscoped-read-token"]
      scoped_map = by_token["scoped-read-traces-only"]
      assert len(scoped_map) < len(full), (scoped_map, full)
      assert all(e in full for e in scoped_map)
    '';
  };

  scoped-write-token-reaches-only-its-backends = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-scoped-write-token";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        vmauth.writeTokensFile = "${scopedWriteTokensFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(4201)

      scoped = "-H 'Authorization: Bearer scoped-write-metrics-only'"  # gitleaks:allow
      unscoped = "-H 'Authorization: Bearer unscoped-write-token'"  # gitleaks:allow

      # A bare status can't tell "vmauth has no route" from "the backend
      # rejected my dummy payload" (VictoriaLogs answers 400 to a bogus
      # journald upload) -- vmauth's own unrouted response says
      # "missing route", so that is what's asserted on.
      def body(auth, path):
          return machine.succeed(
              f"curl -s {auth} -X POST --data-binary '{{}}' 'http://127.0.0.1:4204{path}'"
          )

      machine.succeed(
          "${otlpMetric} victoria_stack_scoped_write_metric 1 > /tmp/otlp.bin"
      )
      machine.succeed(
          f"curl -sf {scoped} -X POST -H 'Content-Type: application/x-protobuf' "
          "--data-binary @/tmp/otlp.bin 'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
      )
      for path in ["/insert/journald/upload", "/insert/opentelemetry/v1/traces"]:
          assert "missing route" in body(scoped, path), f"metrics-scoped write token reached {path}"
          # The unscoped write token still has a route to every ingest door.
          assert "missing route" not in body(unscoped, path), f"unscoped write token has no route to {path}"
    '';
  };

  old-bare-string-token-format-gives-a-migration-error = mkBadTokensFileTest {
    name = "old-bare-string-token-format";
    tier = "read";
    yaml = ''
      tokens:
        - an-old-style-bare-string-token
    '';
    expectInJournal = "bare strings";
  };

  token-entry-without-a-token-key-is-a-legible-error = mkBadTokensFileTest {
    name = "token-entry-without-token-key";
    tier = "write";
    yaml = ''
      tokens:
        - backends: ["metrics"]
    '';
    expectInJournal = "a string `token` key";
  };

  non-string-numeric-token-names-the-entry-and-says-to-quote-it = mkBadTokensFileTest {
    name = "non-string-numeric-token";
    tier = "read";
    yaml = ''
      tokens:
        - token: fine-token-value
        - token: 1234567890123456
    '';
    expectInJournal = "entry #2: token must be a string, got number";
    alsoExpectInJournal = [ "quote it in YAML" ];
    expectNotInJournal = "1234567890123456";
  };

  non-string-float-looking-token-names-the-entry-and-says-to-quote-it = mkBadTokensFileTest {
    name = "non-string-float-looking-token";
    tier = "read";
    yaml = ''
      tokens:
        - token: fine-token-value
        - token: 12e45
    '';
    expectInJournal = "entry #2: token must be a string, got number";
    alsoExpectInJournal = [ "quote it in YAML" ];
    expectNotInJournal = "12e45";
  };

  non-string-boolean-token-names-the-entry-and-says-to-quote-it = mkBadTokensFileTest {
    name = "non-string-boolean-token";
    tier = "read";
    yaml = ''
      tokens:
        - token: fine-token-value
        - token: true
    '';
    expectInJournal = "entry #2: token must be a string, got boolean";
    alsoExpectInJournal = [ "quote it in YAML" ];
  };

  scalar-backends-names-the-entry-and-the-key = mkBadTokensFileTest {
    name = "scalar-backends";
    tier = "write";
    yaml = ''
      tokens:
        - token: fine-token-value
        - token: other-token-value
          backends: metrics
    '';
    expectInJournal = "entry #2: backends must be a list, got string";
    expectNotInJournal = "other-token-value";
  };

  non-string-backends-item-names-the-entry-and-the-key = mkBadTokensFileTest {
    name = "non-string-backends-item";
    tier = "read";
    yaml = ''
      tokens:
        - token: other-token-value
          backends: [1]
    '';
    expectInJournal = "entry #1: backends must be a list of strings, got an item of type number";
    expectNotInJournal = "other-token-value";
  };

  # Entries that grant no access are warned about and left out of config.json;
  # vmauth keeps running for the rest (docs/decisions/0030). Real boot: the
  # callers must get exactly the 401 vmauth gives any unknown token.
  token-and-admin-entries-without-access-warn-and-are-left-out = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-no-access-entries-warn";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        traces.enable = true; # logs deliberately NOT enabled
        vmauth = {
          readTokensFile = "${pkgs.writeText "warn-read-tokens.yaml" ''
            tokens:
              - token: read-empty-backends-token # gitleaks:allow
                backends: []
              - token: read-typo-backends-token # gitleaks:allow
                backends: ["trackers"]
              - token: read-mixed-backends-token # gitleaks:allow
                backends: ["traces", "trackers"]
              - token: read-disabled-backend-token # gitleaks:allow
                backends: ["logs"]
              - token: read-null-backends-token # gitleaks:allow
                backends:
              - token: read-good-token # gitleaks:allow
              - token: ""
              - token: "   "
          ''}";
          writeTokensFile = "${pkgs.writeText "warn-write-tokens.yaml" ''
            tokens:
              - token: write-empty-backends-token # gitleaks:allow
                backends: []
              - token: write-typo-backends-token # gitleaks:allow
                backends: ["trackers"]
              - token: write-good-token # gitleaks:allow
              - token:
              - token: ""
              - token: " \t "
          ''}";
          # Whitespace only (and a newline): no admin user, no empty-password login.
          adminPasswordFile = "${pkgs.writeText "blank-admin-password" "  \t \n"}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      import json

      journal = machine.succeed("journalctl --no-pager")
      for expected in [
          "readTokensFile entry #1 has no valid backend",
          "readTokensFile entry #2 names unknown backend(s): trackers",
          "readTokensFile entry #2 has no valid backend",
          "readTokensFile entry #3 names unknown backend(s): trackers",
          "readTokensFile entry #4 is scoped to [logs], none of which is enabled",
          "readTokensFile entry #5 has no valid backend",
          "readTokensFile entry #7 has an empty or whitespace-only token",
          "readTokensFile entry #8 has an empty or whitespace-only token",
          "writeTokensFile entry #1 has no valid backend",
          "writeTokensFile entry #2 names unknown backend(s): trackers",
          "writeTokensFile entry #4 has an empty or whitespace-only token",
          # An empty token in BOTH tiers is not "the same token in both": it is
          # no token at all, so vmauth must still start.
          "writeTokensFile entry #5 has an empty or whitespace-only token",
          "writeTokensFile entry #6 has an empty or whitespace-only token",
          "adminPasswordFile is empty or only whitespace",
      ]:
          assert expected in journal, (expected, journal)
      # The journal must never carry a credential, whichever entry it is.
      for secret in [
          "read-empty-backends-token", "read-typo-backends-token", "read-mixed-backends-token",
          "read-disabled-backend-token", "read-null-backends-token", "read-good-token",
          "write-empty-backends-token", "write-typo-backends-token", "write-good-token",
      ]:
          assert secret not in journal, secret

      def read(token, path):
          out = machine.succeed(
              f"curl -s -w '\\n%{{http_code}}' -H 'Authorization: Bearer {token}' 'http://127.0.0.1:4204{path}'"
          )
          body, code = out.rsplit("\n", 1)
          return code.strip(), body

      unknown = read("a-token-nobody-configured", "/metrics/api/v1/labels")  # gitleaks:allow
      assert unknown[0] == "401" and "Unauthorized" in unknown[1], unknown

      # Tokens without access get exactly an unknown token's answer.
      for token in [
          "read-empty-backends-token", "read-typo-backends-token",
          "read-disabled-backend-token", "read-null-backends-token",
      ]:
          assert read(token, "/metrics/api/v1/labels") == unknown, token

      # The mixed entry keeps its valid backend, and only that one.
      assert read("read-mixed-backends-token", "/traces/select/jaeger/api/services")[0] == "200"  # gitleaks:allow
      assert read("read-mixed-backends-token", "/metrics/api/v1/labels")[0] == "400"  # gitleaks:allow
      # The good token is untouched.
      assert read("read-good-token", "/metrics/api/v1/labels")[0] == "200"  # gitleaks:allow
      assert read("read-good-token", "/traces/select/jaeger/api/services")[0] == "200"  # gitleaks:allow

      # The blank admin password creates no admin user, so `admin:` is just a
      # wrong credential.
      admin = machine.succeed(
          "curl -s -w '\\n%{http_code}' -u 'admin:' 'http://127.0.0.1:4204/metrics/api/v1/labels'"
      ).rsplit("\n", 1)
      assert admin[1].strip() == "401" and "Unauthorized" in admin[0], admin

      # Write tier: good token writes, the others get the unknown-token answer.
      url = "http://127.0.0.1:4204/opentelemetry/v1/metrics"
      unknown_w = otlp_status(machine, url, "-H 'Authorization: Bearer a-token-nobody-configured'")  # gitleaks:allow
      assert unknown_w[0] == "401", unknown_w
      for token in ["write-empty-backends-token", "write-typo-backends-token"]:
          assert otlp_status(machine, url, f"-H 'Authorization: Bearer {token}'") == unknown_w, token
      code, body = otlp_status(machine, url, "-H 'Authorization: Bearer write-good-token'")  # gitleaks:allow
      assert code in ("200", "204"), (code, body)

      # config.json: only the entries with access are present.
      config = machine.succeed("cat /run/vmauth/config.json")
      for token in ["read-good-token", "read-mixed-backends-token", "write-good-token"]:
          assert token in config, token
      for token in [
          "read-empty-backends-token", "read-typo-backends-token", "read-disabled-backend-token",
          "read-null-backends-token", "write-empty-backends-token", "write-typo-backends-token",
      ]:
          assert token not in config, token
      assert '"admin"' not in config, config
      # A whitespace-only token is not a user either: its bearer would be blank.
      users = json.loads(config)["users"]
      assert all(u.get("bearer_token", "x").strip() for u in users), users
      blank = machine.succeed(
          "curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer    ' "
          "'http://127.0.0.1:4204/metrics/api/v1/labels'"
      ).strip()
      assert blank == "401", blank
    '';
  };

  # A blank token (empty string, YAML null or only whitespace) in BOTH files, and
  # the same whitespace twice in one file, are warned about like any other blank
  # entry: they must never reach the "same token" errors, which exit.
  blank-tokens-in-both-files-warn-and-do-not-exit = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-blank-tokens-both-files";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          readTokensFile = "${pkgs.writeText "blank-read-tokens.yaml" ''
            tokens:
              - token: ""
              - token: "   "
              - token: "   "
              - token:
              - token: blank-both-read-token # gitleaks:allow
          ''}";
          writeTokensFile = "${pkgs.writeText "blank-write-tokens.yaml" ''
            tokens:
              - token: ""
              - token: "   "
              - token:
              - token: blank-both-write-token # gitleaks:allow
          ''}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      journal = machine.succeed("journalctl -u vmauth.service --no-pager -o cat")
      for expected in [
          "readTokensFile entry #1 has an empty or whitespace-only token",
          "readTokensFile entry #2 has an empty or whitespace-only token",
          "readTokensFile entry #3 has an empty or whitespace-only token",
          "readTokensFile entry #4 has an empty or whitespace-only token",
          "writeTokensFile entry #1 has an empty or whitespace-only token",
          "writeTokensFile entry #2 has an empty or whitespace-only token",
          "writeTokensFile entry #3 has an empty or whitespace-only token",
      ]:
          assert expected in journal, (expected, journal)
      assert "more than once" not in journal and "the same token" not in journal, journal
      config = machine.succeed("cat /run/vmauth/config.json")
      assert "blank-both-read-token" in config and "blank-both-write-token" in config, config
    '';
  };

  # --- public write doors (vmauth.https / vmauth.http) ---

  write-doors-listener-flags-are-aligned-for-every-mode =
    pkgs.runCommand "vmauth-write-doors-listener-flags" { }
      (
        let
          eval =
            vmauth:
            evalWith {
              services.victoriaStack = {
                metrics.enable = true;
                inherit vmauth;
              };
            };
          execStart = e: e.config.systemd.services.vmauth.serviceConfig.ExecStart;
          # ExecStart is shell-escaped (every flag containing `=` is single-quoted);
          # strip the quotes so adjacent flags compare as one string.
          has = needle: e: lib.hasInfix needle (lib.replaceStrings [ "'" ] [ "" ] (execStart e));
          certs = {
            certFile = "/run/secrets/door.pem";
            keyFile = "/run/secrets/door.key";
          };
          none = eval { };
          httpsOnly = eval {
            https = {
              enable = true;
            }
            // certs;
          };
          both = eval {
            https = {
              enable = true;
            }
            // certs;
            http = {
              enable = true;
              ipAddress = "127.0.0.1";
            };
          };
          v6 = eval {
            https = {
              enable = true;
              ipAddress = "::";
              port = 9443;
            }
            // certs;
          };
          httpOnly = eval { http.enable = true; };
          httpList = eval {
            https = {
              enable = true;
            }
            // certs;
            http = {
              enable = true;
              ipAddress = [
                "127.0.0.1"
                "192.0.2.23"
                "::1"
              ];
              port = 8085;
            };
          };
          httpsList = eval {
            https = {
              enable = true;
              ipAddress = [
                "127.0.0.1"
                "192.0.2.23"
              ];
            }
            // certs;
            http = {
              enable = true;
              ipAddress = "127.0.0.1";
            };
          };
          lc = e: e.config.systemd.services.vmauth.serviceConfig.LoadCredential;
          checks = {
            "default: exactly one listener, no -tls flags (unchanged from before)" =
              has "-httpListenAddr=127.0.0.1:4204" none && !(has "-tls" none) && !(has "https-cert" none);
            "https only: internal + https listeners, arrays aligned" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=0.0.0.0:8443" httpsOnly
              && has "-tls=false -tls=true" httpsOnly
              && has "-tlsCertFile= -tlsCertFile=%d/https-cert" httpsOnly
              && has "-tlsKeyFile= -tlsKeyFile=%d/https-key" httpsOnly;
            "https only: cert and key staged as credentials, not store paths" =
              lib.elem "https-cert:/run/secrets/door.pem" (lc httpsOnly)
              && lib.elem "https-key:/run/secrets/door.key" (lc httpsOnly);
            "https + loopback http: three aligned listeners" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=0.0.0.0:8443 -httpListenAddr=127.0.0.1:8080" both
              && has "-tls=false -tls=true -tls=false" both
              && has "-tlsCertFile= -tlsCertFile=%d/https-cert -tlsCertFile=" both
              && has "-tlsKeyFile= -tlsKeyFile=%d/https-key -tlsKeyFile=" both;
            "http only: plain second listener, no TLS flags needed" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=0.0.0.0:8080" httpOnly
              && !(has "-tls" httpOnly);
            "http.ipAddress as a list: one listener per address, TLS arrays stay aligned" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=0.0.0.0:8443 -httpListenAddr=127.0.0.1:8085 -httpListenAddr=192.0.2.23:8085 -httpListenAddr=[::1]:8085" httpList
              && has "-tls=false -tls=true -tls=false -tls=false -tls=false" httpList
              && has "-tlsCertFile= -tlsCertFile=%d/https-cert -tlsCertFile= -tlsCertFile= -tlsCertFile=" httpList
              && has "-tlsKeyFile= -tlsKeyFile=%d/https-key -tlsKeyFile= -tlsKeyFile= -tlsKeyFile=" httpList;
            "https.ipAddress as a list: one TLS listener per address, arrays aligned" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=127.0.0.1:8443 -httpListenAddr=192.0.2.23:8443 -httpListenAddr=127.0.0.1:8080" httpsList
              && has "-tls=false -tls=true -tls=true -tls=false" httpsList
              && has "-tlsCertFile= -tlsCertFile=%d/https-cert -tlsCertFile=%d/https-cert -tlsCertFile=" httpsList
              && has "-tlsKeyFile= -tlsKeyFile=%d/https-key -tlsKeyFile=%d/https-key -tlsKeyFile=" httpsList;
            "https.ipAddress as a list: cert and key are still staged once" =
              lib.length (lib.filter (lib.hasPrefix "https-") (lc httpsList)) == 2;
            "http.ipAddress as a list with an IPv6 entry starts vmauth with -enableTCP6" =
              has "-enableTCP6" httpList;
            "http.ipAddress as a single string still gives one listener" =
              has "-httpListenAddr=127.0.0.1:4204 -httpListenAddr=127.0.0.1:8080"
                (eval {
                  http = {
                    enable = true;
                    ipAddress = "127.0.0.1";
                  };
                });
            "IPv6 address is bracketed" = has "-httpListenAddr=[::]:9443" v6;
            "an already-bracketed IPv6 address is not bracketed twice" =
              has "-httpListenAddr=[::1]:8443" (eval {
                https = {
                  enable = true;
                  ipAddress = "[::1]";
                }
                // certs;
              })
              && !(has "[[" (eval {
                https = {
                  enable = true;
                  ipAddress = "[::1]";
                }
                // certs;
              }));
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "write-door flags broken: ${builtins.toJSON (builtins.attrNames failed)}\n${execStart both}"
      );

  write-doors-assertions = pkgs.runCommand "vmauth-write-doors-assertions" { } (
    let
      # Own messages only: the bare eval harness never satisfies the
      # unrelated base-NixOS assertions (root fs, bootloader).
      failedFor =
        vmauth:
        lib.filter (lib.hasInfix "services.victoriaStack") (
          map (a: a.message) (
            builtins.filter (a: !a.assertion)
              (evalWith {
                services.victoriaStack = {
                  metrics.enable = true;
                  inherit vmauth;
                };
              }).config.assertions
          )
        );
      fires = sub: vmauth: lib.any (lib.hasInfix sub) (failedFor vmauth);
      certs = {
        certFile = "/run/secrets/door.pem";
        keyFile = "/run/secrets/door.key";
      };
      checks = {
        "https without any certificate" = fires "vmauth.https" { https.enable = true; };
        "certFile without keyFile" = fires "vmauth.https" {
          https = {
            enable = true;
            certFile = "/run/secrets/door.pem";
          };
        };
        "both files AND an ACME name" = fires "vmauth.https" {
          https = {
            enable = true;
            acmeCertName = "example.test";
          }
          // certs;
        };
        "ACME name that the operator never defined" = fires "example.test" {
          https = {
            enable = true;
            acmeCertName = "example.test";
          };
        };
        "http and https on the same ip:port" = fires "same address and port" {
          https = {
            enable = true;
            port = 8080;
          }
          // certs;
          http = {
            enable = true;
            ipAddress = "0.0.0.0";
          };
        };
        "http.ipAddress list holding a wildcard next to an address it covers" =
          fires "same address and port"
            {
              http = {
                enable = true;
                ipAddress = [
                  "0.0.0.0"
                  "192.0.2.23"
                ];
              };
            };
        "http.ipAddress list holding the same address twice" = fires "same address and port" {
          http = {
            enable = true;
            ipAddress = [
              "192.0.2.23"
              "192.0.2.23"
            ];
          };
        };
        "https.ipAddress list holding a wildcard next to an address it covers" =
          fires "same address and port"
            {
              https = {
                enable = true;
                ipAddress = [
                  "0.0.0.0"
                  "192.0.2.23"
                ];
              }
              // certs;
            };
        "https.ipAddress list of distinct addresses raises nothing" =
          failedFor {
            https = {
              enable = true;
              ipAddress = [
                "127.0.0.1"
                "192.0.2.23"
              ];
            }
            // certs;
          } == [ ];
        "http.ipAddress list of distinct addresses raises nothing" =
          failedFor {
            http = {
              enable = true;
              ipAddress = [
                "127.0.0.1"
                "192.0.2.23"
              ];
            };
          } == [ ];
        "a valid https door raises nothing" =
          failedFor {
            https = {
              enable = true;
            }
            // certs;
          } == [ ];
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "write-door assertions broken: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # Both doors for real: HTTPS on 8443 with an operator-supplied cert (this
  # also proves the positional -tls array with empty slots parses), plain
  # HTTP on loopback 8080 (the tailscale-serve shape), and the internal
  # 4204 listener still plain.
  write-doors-https-and-loopback-http-boot = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-doors";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          writeTokensFile = "${writeTokensFixture}";
          https = {
            enable = true;
            certFile = "${selfSignedCert}/cert.pem";
            keyFile = "${selfSignedCert}/key.pem";
          };
          http = {
            enable = true;
            ipAddress = "127.0.0.1";
          };
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      ${httpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(8443)
      machine.wait_for_open_port(8080)
      machine.wait_for_open_port(4201)

      machine.succeed("${otlpMetric} victoria_stack_write_doors_metric 1 > /tmp/otlp.bin")
      post = (
          "curl -sf -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          "-X POST -H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
      )
      path = "/opentelemetry/v1/metrics"

      # HTTPS door: verified against the CA, and refused without credentials.
      machine.succeed(post + "--cacert ${selfSignedCert}/cert.pem 'https://127.0.0.1:8443" + path + "'")
      # (Without --cacert such a probe would fail on certificate verification and
      # prove nothing about credentials, so it carries the CA.)
      code, body = otlp_status(
          machine, "https://127.0.0.1:8443" + path, "--cacert ${selfSignedCert}/cert.pem"
      )
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      # With the CA the refusals below are vmauth's own, not a certificate error.
      cacert = "--cacert ${selfSignedCert}/cert.pem"
      code, body = otlp_status(
          machine, "https://127.0.0.1:8443" + path, cacert + " -H 'Authorization: Bearer wrong-token'"  # gitleaks:allow
      )
      assert code == "401" and "Unauthorized" in body, (code, body)
      # A valid write credential on a path the write tier does not serve.
      code, body = http(
          machine,
          "https://127.0.0.1:8443/metrics/api/v1/query?query=up",
          "-H 'Authorization: Bearer write-token-one'",  # gitleaks:allow
          cacert,
      )
      assert code == "400" and "missing route" in body, (code, body)
      # Without the CA the handshake itself fails (curl exit 60), before any
      # credential is looked at.
      rc, _ = machine.execute(post + "--max-time 5 'https://127.0.0.1:8443" + path + "'")
      assert rc == 60, f"no-CA https must fail certificate verification (curl 60), got {rc}"

      # Plain loopback HTTP door and the unchanged internal listener.
      machine.succeed(post + "'http://127.0.0.1:8080" + path + "'")
      machine.succeed(post + "'http://127.0.0.1:4204" + path + "'")
      # TLS is per listener: the internal one must NOT speak TLS.
      rc, _ = machine.execute("curl -s --max-time 5 --cacert ${selfSignedCert}/cert.pem 'https://127.0.0.1:4204/'")
      assert rc == 35, f"TLS to the plain internal listener must fail the handshake (curl 35), got {rc}"

      # Reachability matches the config: 8443 on every interface, 8080 only on loopback.
      listeners = machine.succeed("ss -Hltn")
      assert "0.0.0.0:8443" in listeners or "*:8443" in listeners, listeners
      assert "127.0.0.1:8080" in listeners, listeners
      assert "0.0.0.0:8080" not in listeners and "*:8080" not in listeners, listeners

      machine.wait_until_succeeds(
          "curl -sf 'http://127.0.0.1:4201/select/0/prometheus/api/v1/query?query=victoria_stack_write_doors_metric' | grep '\"value\"' > /dev/null"
      )
    '';
  };

  # Runtime counterpart of secret-file-paths-escape-specifiers: systemd must open
  # the credential files and arm the watchers with the literal `%` in the name.
  secret-files-with-a-percent-in-the-path-load-and-rotate = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-percent-path";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      # `%%` is tmpfiles' own escape for a literal `%`.
      systemd.tmpfiles.rules = [
        "d /var/lib/pct 0700 root root -"
        "f /var/lib/pct/read%%H.yaml 0600 root root - tokens:\\n  - token: percent-token-one\\n"
        "C /var/lib/pct/c%%H.pem 0600 root root - ${selfSignedCert}/cert.pem"
        "C /var/lib/pct/k%%H.pem 0600 root root - ${selfSignedCert}/key.pem"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          readTokensFile = "/var/lib/pct/read%H.yaml";
          https = {
            enable = true;
            certFile = "/var/lib/pct/c%H.pem";
            keyFile = "/var/lib/pct/k%H.pem";
          };
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(8443)

      def settled():
          # The path units re-arm only once the restart helper has finished.
          for n in ("read-tokens", "https-cert", "https-key"):
              machine.wait_for_unit(f"vmauth-secret-watch-{n}.path")
              machine.wait_until_succeeds(
                  f"systemctl show -p SubState --value vmauth-secret-watch-{n}.path | grep -x waiting > /dev/null", timeout=120
              )
          machine.wait_until_succeeds(
              "systemctl show -p ActiveState --value vmauth-secret-restart.service | grep -x inactive > /dev/null", timeout=120
          )

      def status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' "
              "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
          ).strip()

      def invocation():
          return machine.succeed("systemctl show -p InvocationID --value vmauth.service").strip()

      def restarts_after(replace):
          settled()
          was = invocation()
          machine.succeed(replace)
          machine.wait_until_succeeds(
              f"test \"$(systemctl show -p InvocationID --value vmauth.service)\" != {was}", timeout=180
          )
          wait_active(machine, "vmauth.service")
          machine.wait_for_open_port(4204)
          machine.wait_for_open_port(8443)

      assert status("percent-token-one") == "200"
      assert status("wrong-token") == "401"
      # The https door serves the certificate loaded from the %H path.
      door = machine.succeed(
          "curl -s -o /dev/null -w '%{http_code}' --cacert ${selfSignedCert}/cert.pem "
          "'https://127.0.0.1:8443/opentelemetry/v1/metrics'"
      ).strip()
      assert door == "401", door

      # The watchers must see the real files: replacing each restarts vmauth.
      restarts_after("printf 'tokens:\\n  - token: percent-token-two\\n' > '/var/lib/pct/read%H.yaml'")
      assert status("percent-token-two") == "200"
      assert status("percent-token-one") == "401"
      restarts_after("echo >> '/var/lib/pct/c%H.pem'")
    '';
  };

  write-door-http-open-on-all-interfaces = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-write-door-http-open";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          writeTokensFile = "${writeTokensFixture}";
          http.enable = true; # 0.0.0.0:8080
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(8080)
      listeners = machine.succeed("ss -Hltn")
      assert "0.0.0.0:8080" in listeners or "*:8080" in listeners, listeners
      assert "8443" not in listeners, listeners
      code, body = otlp_status(machine, "http://127.0.0.1:8080/opentelemetry/v1/metrics")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
    '';
  };

  # --- low ports: CAP_NET_BIND_SERVICE only when a listener needs it ---

  # The set stays empty unless some listener that actually exists (a door
  # only counts when enabled) binds a port below 1024, and then holds exactly
  # CAP_NET_BIND_SERVICE, in both the bounding and the ambient set.
  low-port-capability-is-granted-only-when-needed =
    let
      fakeCerts = {
        certFile = "/run/fake-cert.pem";
        keyFile = "/run/fake-key.pem";
      };
      caps =
        vmauth:
        let
          sc =
            (evalWith {
              services.victoriaStack = {
                metrics.enable = true;
                inherit vmauth;
              };
            }).config.systemd.services.vmauth.serviceConfig;
        in
        {
          bounding = sc.CapabilityBoundingSet or null;
          ambient = sc.AmbientCapabilities or null;
          privateUsers = sc.PrivateUsers or null;
        };
      none = {
        bounding = "";
        ambient = null;
        privateUsers = true;
      };
      # PrivateUsers is off here: capabilities held inside a user namespace do
      # not count for binding a port in the host's network namespace.
      bind = {
        bounding = [ "CAP_NET_BIND_SERVICE" ];
        ambient = [ "CAP_NET_BIND_SERVICE" ];
        privateUsers = false;
      };
      cases = {
        "default ports" = {
          got = caps { };
          want = none;
        };
        "internal listener on 80" = {
          got = caps {
            ipAddress = "127.0.0.1";
            port = 80;
          };
          want = bind;
        };
        "IPv6 internal listener on 80" = {
          got = caps {
            ipAddress = "::1";
            port = 80;
          };
          want = bind;
        };
        "wildcard internal listener on 80" = {
          got = caps {
            ipAddress = "0.0.0.0";
            port = 80;
          };
          want = bind;
        };
        "internal (pages) listener on 1023" = {
          got = caps {
            pages.ipAddress = "127.0.0.1";
            pages.port = 1023;
          };
          want = bind;
        };
        "internal (pages) listener on 1024 is not privileged" = {
          got = caps {
            pages.ipAddress = "127.0.0.1";
            pages.port = 1024;
          };
          want = none;
        };
        "https door on 443" = {
          got = caps {
            https = {
              enable = true;
              port = 443;
            }
            // fakeCerts;
          };
          want = bind;
        };
        "https door on 443 but disabled" = {
          got = caps { https.port = 443; };
          want = none;
        };
        "http door on 80" = {
          got = caps {
            http = {
              enable = true;
              ipAddress = "127.0.0.1";
              port = 80;
            };
          };
          want = bind;
        };
        "http door on 80 but disabled" = {
          got = caps { http.port = 80; };
          want = none;
        };
      };
      failed = lib.filterAttrs (_: c: c.got != c.want) cases;
    in
    pkgs.runCommand "vmauth-low-port-capability" { } (
      if failed == { } then
        "echo OK > $out"
      else
        throw "unexpected vmauth capability sets: ${builtins.toJSON failed}"
    );

  # Real boot: doors on 80 and 443 bind and answer for the unprivileged
  # DynamicUser, and the kernel's own view of the process (CapBnd/CapEff/
  # CapAmb) matches the unit -- empty on default ports, exactly bit 10
  # (CAP_NET_BIND_SERVICE, 0x400) below 1024.
  vmauth-low-port-doors-boot-with-only-net-bind-service = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-low-ports";

    containers.low = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          writeTokensFile = "${writeTokensFixture}";
          https = {
            enable = true;
            port = 443;
            certFile = "${selfSignedCert}/cert.pem";
            keyFile = "${selfSignedCert}/key.pem";
          };
          http = {
            enable = true;
            ipAddress = "127.0.0.1";
            port = 80;
          };
        };
      };
    };
    containers.high = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth.writeTokensFile = "${writeTokensFixture}";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      start_all()

      def caps(machine):
          pid = machine.succeed("systemctl show -p MainPID --value vmauth.service").strip()
          status = machine.succeed(f"cat /proc/{pid}/status")
          return {
              k: v.strip()
              for k, v in (l.split(":", 1) for l in status.splitlines() if l.startswith("Cap"))
          }

      wait_active(low, "vmauth.service")
      low.wait_for_open_port(80)
      low.wait_for_open_port(443)
      code, body = otlp_status(low, "http://127.0.0.1:80/opentelemetry/v1/metrics")
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      code, body = otlp_status(
          low, "https://127.0.0.1:443/opentelemetry/v1/metrics", "--cacert ${selfSignedCert}/cert.pem"
      )
      assert code == "401" and "missing 'Authorization'" in body, (code, body)
      c = caps(low)
      for k in ("CapBnd", "CapEff", "CapAmb"):
          assert c[k] == "0000000000000400", (k, c)

      wait_active(high, "vmauth.service")
      c = caps(high)
      for k in ("CapBnd", "CapEff", "CapAmb"):
          assert c[k] == "0000000000000000", (k, c)
    '';
  };

  # --- accessLog (per-request log lines for credentialed users) ---

  access-log-is-off-by-default-and-renders-nothing = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-access-log-default-off";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          readTokensFile = "${readTokensFixture}";
          writeTokensFile = "${writeTokensFixture}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      users = json.loads(machine.succeed("cat /run/vmauth/config.json"))["users"]
      assert users and all("access_log" not in u for u in users), users
    '';
  };

  # With accessLog on, a SUCCESSFUL write from another machine leaves a log
  # line carrying that machine's real address (without it, only failures do).
  access-log-records-the-source-of-successful-writes = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-access-log-on";

    containers.stack = {
      virtualisation.vlans = [ 1 ];
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          writeTokensFile = "${writeTokensFixture}";
          accessLog = true;
          http = {
            enable = true; # 0.0.0.0:8080
            openFirewall = true;
          };
        };
      };
    };

    containers.client = {
      virtualisation.vlans = [ 1 ];
      environment.systemPackages = [ pkgs.curl ];
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(stack, "vmauth.service")
      stack.wait_for_open_port(8080)
      stack.wait_for_open_port(4201)
      for m in (stack, client):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")

      users = json.loads(stack.succeed("cat /run/vmauth/config.json"))["users"]
      assert users and all("access_log" in u for u in users), users

      client_ip = client.succeed(
          "ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1"
      ).strip()

      client.succeed("${otlpMetric} victoria_stack_access_log_metric 1 > /tmp/otlp.bin")
      client.succeed(
          "curl -sf -H 'Authorization: Bearer write-token-one' "  # gitleaks:allow
          "-X POST -H 'Content-Type: application/x-protobuf' --data-binary @/tmp/otlp.bin "
          "'http://stack:8080/opentelemetry/v1/metrics'"
      )
      journal = stack.succeed("journalctl -u vmauth.service --no-pager -o cat")
      lines = [l for l in journal.splitlines() if client_ip in l and "opentelemetry/v1/metrics" in l]
      assert lines, f"no access-log line for the successful write from {client_ip}:\n{journal}"
    '';
  };

  # From another host: a door on the wildcard is unreachable behind the default
  # firewall, and reachable once the door asks for openFirewall.
  door-open-firewall-is-reachable-from-another-host = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-door-open-firewall";

    containers =
      let
        stack = openFirewall: {
          virtualisation.vlans = [ 1 ];
          imports = [
            module
            testLib.testStartupTimeouts
          ];
          services.victoriaStack = {
            metrics.enable = true;
            vmauth = {
              writeTokensFile = "${writeTokensFixture}";
              http = {
                enable = true; # 0.0.0.0:8080
                inherit openFirewall;
              };
            };
          };
        };
      in
      {
        sealed = stack false;
        exposed = stack true;
        client = {
          virtualisation.vlans = [ 1 ];
          environment.systemPackages = [ pkgs.curl ];
        };
      };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      for m in (sealed, exposed, client):
          m.systemctl("start network-online.target")
          m.wait_for_unit("network-online.target")
      wait_active(sealed, "vmauth.service")
      wait_active(exposed, "vmauth.service")
      sealed.wait_for_open_port(8080)
      exposed.wait_for_open_port(8080)

      def probe(host):
          return f"curl -s -o /dev/null -w '%{{http_code}}' --max-time 5 http://{host}:8080/opentelemetry/v1/metrics"

      # No token: vmauth itself answers 401, so a 401 means the door was reached.
      assert client.succeed(probe("exposed")) == "401"
      client.fail(probe("sealed"))
      # The listener itself is fine, so the absence above is the firewall.
      assert sealed.succeed(probe("127.0.0.1")) == "401"
    '';
  };

  # The anonymous write door must stay closed whenever requireAuthForWrites is
  # true (the default), on the internal listener AND the public http door. A
  # mutation that always rendered the unauthenticated user survived every other
  # test, because a junk body is rejected by the backend anyway.
  anonymous-write-door-stays-closed-when-auth-is-required = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-anonymous-write-door-closed";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          writeTokensFile = "${writeTokensFixture}";
          http.enable = true; # 0.0.0.0:8080
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      ${otlpTestPython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(8080)
      machine.wait_for_open_port(4201)

      for port in ("4204", "8080"):
          code, body = otlp_status(machine, f"http://127.0.0.1:{port}/opentelemetry/v1/metrics")
          assert code == "401" and "missing 'Authorization'" in body, (port, code, body)

      cfg = json.loads(machine.succeed("cat /run/vmauth/config.json"))
      assert "unauthorized_user" not in cfg, cfg
    '';
  };

  # The restart helper compares each file with the unit's credential copy.
  secret-restart-helper-compares-the-configured-secret-files =
    testLib.mkSecretSpecCheck "vmauth-restart-spec"
      (evalWith {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth = {
            adminPasswordFile = "/run/s/admin";
            readTokensFile = "/run/s/read";
            writeTokensFile = "/run/s/write";
          };
        };
      }).config.systemd.services.vmauth-secret-restart.serviceConfig
      [
        "vmauth.service admin-password /run/s/admin"
        "vmauth.service read-tokens /run/s/read"
        "vmauth.service write-tokens /run/s/write"
      ];

  secret-watchers-cover-exactly-the-configured-secret-files =
    pkgs.runCommand "vmauth-secret-watchers" { }
      (
        let
          watchers =
            extra:
            let
              e = evalWith {
                services.victoriaStack = lib.recursiveUpdate {
                  metrics.enable = true;
                } extra;
              };
            in
            lib.filterAttrs (n: _: lib.hasPrefix "vmauth-secret-watch-" n) e.config.systemd.paths;
          names = extra: lib.sort (a: b: a < b) (lib.attrNames (watchers extra));
          pathOf = extra: n: (watchers extra).${n}.pathConfig.PathChanged;
          all = {
            vmauth = {
              adminPasswordFile = "/run/s/admin";
              readTokensFile = "/run/s/read";
              writeTokensFile = "/run/s/write";
              https = {
                enable = true;
                certFile = "/run/s/cert";
                keyFile = "/run/s/key";
              };
              backendTls = {
                caFile = "/run/s/ca";
                certFile = "/run/s/bcert";
                keyFile = "/run/s/bkey";
              };
            };
          };
          checks = {
            "none configured, none watched" = names { } == [ ];
            "every operator secret is watched" =
              names all == [
                "vmauth-secret-watch-admin-password"
                "vmauth-secret-watch-backend-tls-ca"
                "vmauth-secret-watch-backend-tls-cert"
                "vmauth-secret-watch-backend-tls-key"
                "vmauth-secret-watch-https-cert"
                "vmauth-secret-watch-https-key"
                "vmauth-secret-watch-read-tokens"
                "vmauth-secret-watch-write-tokens"
              ];
            "each watcher points at its own file" =
              pathOf all "vmauth-secret-watch-read-tokens" == "/run/s/read"
              && pathOf all "vmauth-secret-watch-https-key" == "/run/s/key"
              && pathOf all "vmauth-secret-watch-backend-tls-ca" == "/run/s/ca"
              && pathOf all "vmauth-secret-watch-backend-tls-cert" == "/run/s/bcert"
              && pathOf all "vmauth-secret-watch-backend-tls-key" == "/run/s/bkey";
            # Backend TLS is independent of the public https door.
            "backendTls files are watched with the https door off" =
              names {
                vmauth.backendTls = {
                  certFile = "/run/s/bcert";
                  keyFile = "/run/s/bkey";
                };
              } == [
                "vmauth-secret-watch-backend-tls-cert"
                "vmauth-secret-watch-backend-tls-key"
              ];
            # A store path never changes in place, and a rebuild already
            # restarts vmauth through the changed unit.
            "a store-path CA is not watched" = names { vmauth.backendTls.caFile = ./lib.nix; } == [ ];
            "cert files of a disabled https door are not watched" =
              names {
                vmauth.https = {
                  enable = false;
                  certFile = "/run/s/cert";
                  keyFile = "/run/s/key";
                };
              } == [ ];
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "secret watchers wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # LoadCredential= and PathChanged= expand systemd specifiers, so a `%` in an
  # operator's path must be doubled to arrive literally (a `:` is fine: only
  # the first one splits ID:PATH). Every path-taking secret option is covered.
  secret-file-paths-escape-specifiers =
    let
      cfgFor =
        extra:
        (evalWith {
          services.victoriaStack = lib.recursiveUpdate { metrics.enable = true; } extra;
        }).config;
      eval = cfgFor {
        vmauth = {
          adminPasswordFile = "/run/s/admin %h";
          readTokensFile = "/run/s/read %h";
          writeTokensFile = "/run/s/write %h";
          https = {
            enable = true;
            certFile = "/run/s/cert %h";
            keyFile = "/run/s/key %H";
          };
          backendTls = {
            caFile = "/run/s/ca %h";
            certFile = "/run/s/bcert %h";
            keyFile = "/run/s/bkey %H";
          };
        };
      };
      lc = c: c.systemd.services.vmauth.serviceConfig.LoadCredential;
      watch = c: n: c.systemd.paths."vmauth-secret-watch-${n}".pathConfig.PathChanged;
      acme = cfgFor {
        vmauth.https = {
          enable = true;
          acmeCertName = "a%h";
        };
      };
      plain = cfgFor {
        vmauth = {
          readTokensFile = "/run/s/read:1.yaml";
          https = {
            enable = true;
            certFile = "/run/s/cert.pem";
            keyFile = "/run/s/key.pem";
          };
        };
      };
    in
    mkTableCheck "vmauth-secret-file-paths-escape-specifiers" {
      "LoadCredential escapes every path" =
        lc eval == [
          "admin-password:/run/s/admin %%h"
          "read-tokens:/run/s/read %%h"
          "write-tokens:/run/s/write %%h"
          "backend-tls-ca:/run/s/ca %%h"
          "backend-tls-cert:/run/s/bcert %%h"
          "backend-tls-key:/run/s/bkey %%H"
          "https-cert:/run/s/cert %%h"
          "https-key:/run/s/key %%H"
        ];
      "the admin watcher escapes the path" = watch eval "admin-password" == "/run/s/admin %%h";
      "the read-tokens watcher escapes the path" = watch eval "read-tokens" == "/run/s/read %%h";
      "the write-tokens watcher escapes the path" = watch eval "write-tokens" == "/run/s/write %%h";
      "the https-cert watcher escapes the path" = watch eval "https-cert" == "/run/s/cert %%h";
      "the https-key watcher escapes the path" = watch eval "https-key" == "/run/s/key %%H";
      "the backend CA watcher escapes the path" = watch eval "backend-tls-ca" == "/run/s/ca %%h";
      "the backend cert watcher escapes the path" = watch eval "backend-tls-cert" == "/run/s/bcert %%h";
      "the backend key watcher escapes the path" = watch eval "backend-tls-key" == "/run/s/bkey %%H";
      "the ACME-derived cert path is escaped" =
        lib.elem "https-cert:/var/lib/acme/a%%h/fullchain.pem" (lc acme)
        && lib.elem "https-key:/var/lib/acme/a%%h/key.pem" (lc acme);
      "plain paths render unchanged, a colon included" =
        lc plain == [
          "read-tokens:/run/s/read:1.yaml"
          "https-cert:/run/s/cert.pem"
          "https-key:/run/s/key.pem"
        ]
        && watch plain "read-tokens" == "/run/s/read:1.yaml";
    };

  # The restart-on-replacement behaviour, and its limit, must be visible on
  # each option that names a watched secret file, not only on one of them (a
  # shared string in options.nix keeps them in step). The limit: the watchers
  # see the file itself change, not a symlinked directory being swapped
  # (sops-nix), which needs `restartUnits`.
  secret-file-options-all-document-the-restart =
    pkgs.runCommand "vmauth-secret-options-document-restart" { }
      (
        let
          stack = (evalWith { }).options.services.victoriaStack;
          vmauth = stack.vmauth;
          # Each group names the unit its options' text must say gets restarted.
          groups = [
            {
              unit = "vmauth";
              options = {
                writeTokensFile = vmauth.writeTokensFile;
                readTokensFile = vmauth.readTokensFile;
                adminPasswordFile = vmauth.adminPasswordFile;
                "https.certFile" = vmauth.https.certFile;
                "https.keyFile" = vmauth.https.keyFile;
                "backendTls.caFile" = vmauth.backendTls.caFile;
                "backendTls.certFile" = vmauth.backendTls.certFile;
                "backendTls.keyFile" = vmauth.backendTls.keyFile;
              };
            }
            {
              unit = "Grafana";
              options."grafana.readTokenFile" = stack.grafana.readTokenFile;
            }
            {
              unit = "VictoriaLogs";
              options = {
                "logs.syslog.tls.certFile" = stack.logs.syslog.tls.certFile;
                "logs.syslog.tls.keyFile" = stack.logs.syslog.tls.keyFile;
              };
            }
          ];
          notesFor = unit: [
            "restarts ${unit} automatically"
            "swaps a symlinked directory"
            "`restartUnits`"
          ];
          failed = lib.concatMap (
            g:
            lib.attrNames (
              lib.filterAttrs (_: o: !(lib.all (n: lib.hasInfix n o.description) (notesFor g.unit))) g.options
            )
          ) groups;
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "options missing the restart-on-replacement note: ${builtins.toJSON failed}"
      );

  # acmeCertName is the one door option with no boot test (a real ACME issuance
  # is impossible in the sandbox): pin its wiring instead.
  acme-cert-name-is-wired-into-the-unit = pkgs.runCommand "vmauth-acme-cert-name-wiring" { } (
    let
      eval =
        reload:
        evalWith {
          security.acme = {
            acceptTerms = true;
            defaults.email = "test@example.invalid";
            certs."example.test" = {
              reloadServices = lib.optional reload "vmauth.service";
            };
          };
          services.victoriaStack = {
            metrics.enable = true;
            vmauth.https = {
              enable = true;
              acmeCertName = "example.test";
            };
          };
        };
      withReload = eval true;
      withoutReload = eval false;
      unit = e: e.config.systemd.services.vmauth;
      acmeWarns = e: lib.any (lib.hasInfix "reloadServices") e.config.warnings;
      checks = {
        "cert and key staged as credentials from the ACME directory" =
          lib.elem "https-cert:/var/lib/acme/example.test/fullchain.pem" (unit withReload)
          .serviceConfig.LoadCredential
          && lib.elem "https-key:/var/lib/acme/example.test/key.pem" (unit withReload)
          .serviceConfig.LoadCredential;
        "ordered after the ACME unit" = lib.elem "acme-example.test.service" (unit withReload).after;
        "pulls the ACME unit in" = lib.elem "acme-example.test.service" (unit withReload).wants;
        "warns when reloadServices lacks vmauth.service" = acmeWarns withoutReload;
        "no warning when reloadServices has vmauth.service" = !(acmeWarns withReload);
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "acmeCertName wiring broken: ${builtins.toJSON (builtins.attrNames failed)}"
  );

  # http.port customisation.
  http-door-port-customisation-reaches-the-unit = pkgs.runCommand "vmauth-http-door-port" { } (
    let
      e = evalWith {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.http = {
            enable = true;
            ipAddress = "127.0.0.1";
            port = 8085;
          };
        };
      };
      execStart = e.config.systemd.services.vmauth.serviceConfig.ExecStart;
    in
    if lib.hasInfix "-httpListenAddr=127.0.0.1:8085" execStart then
      "echo OK > $out"
    else
      throw "http.port did not reach ExecStart: ${execStart}"
  );

  # Each public door opens its own port in the tcp list, only when asked, and
  # leaves what the operator already opened alone. The internal listener has no
  # such option and is never opened.
  door-open-firewall-adds-the-door-port =
    let
      opened =
        vmauth:
        let
          fw =
            (evalWith {
              services.victoriaStack = {
                metrics.enable = true;
                inherit vmauth;
              };
              networking.firewall = {
                allowedTCPPorts = [ 22 ];
                allowedUDPPorts = [ 123 ];
              };
            }).config.networking.firewall;
        in
        {
          tcp = lib.sort (a: b: a < b) fw.allowedTCPPorts;
          udp = lib.sort (a: b: a < b) fw.allowedUDPPorts;
        };
      untouched = {
        tcp = [ 22 ];
        udp = [ 123 ];
      };
      withTcp = ports: {
        tcp = [ 22 ] ++ ports;
        udp = [ 123 ];
      };
      https = {
        enable = true;
        certFile = "/run/fake-cert.pem";
        keyFile = "/run/fake-key.pem";
      };
    in
    mkTableCheck "vmauth-door-open-firewall" {
      "off by default" =
        opened {
          inherit https;
          http.enable = true;
        } == untouched;
      "https door" =
        opened {
          https = https // {
            openFirewall = true;
          };
        } == withTcp [ 8443 ];
      "http door" =
        opened {
          http = {
            enable = true;
            openFirewall = true;
          };
        } == withTcp [ 8080 ];
      "both doors" =
        opened {
          https = https // {
            openFirewall = true;
          };
          http = {
            enable = true;
            openFirewall = true;
          };
        } == withTcp [
          8080
          8443
        ];
      "only the door that asks" =
        opened {
          https = https // {
            openFirewall = true;
          };
          http.enable = true;
        } == withTcp [ 8443 ];
      "a custom port is the one opened" =
        opened {
          http = {
            enable = true;
            port = 9090;
            openFirewall = true;
          };
        } == withTcp [ 9090 ];
      "a disabled door opens nothing" =
        opened {
          http = {
            enable = false;
            openFirewall = true;
          };
        } == untouched;
      "the internal listener is never opened" =
        opened {
          http = {
            enable = true;
            openFirewall = true;
          };
        } == withTcp [ 8080 ];
      "no backend, no vmauth, nothing opened" =
        ((evalWith {
          services.victoriaStack.vmauth.http = {
            enable = true;
            openFirewall = true;
          };
        }).config.networking.firewall.allowedTCPPorts
        ) == [ ];
    };

  # vmauth's own diagnostic pages (/health, /metrics, /flags, /debug/pprof,
  # /-/reload) must not be served on the public write doors, which would
  # expose them to anyone. They live on one loopback-only internal listener
  # (-httpInternalListenAddr) and no data listener serves them.
  builtin-pages-live-only-on-the-internal-listener = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-builtin-pages-internal-only";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          writeTokensFile = "${writeTokensFixture}";
          https = {
            enable = true;
            certFile = "${selfSignedCert}/cert.pem";
            keyFile = "${selfSignedCert}/key.pem";
          };
          http = {
            enable = true;
            ipAddress = "127.0.0.1";
          };
        };
        nginx.enable = true;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      for port in (4204, 8443, 8080, 4208):
          machine.wait_for_open_port(port)
      wait_active(machine, "nginx.service")
      machine.wait_for_open_port(80)

      pages = ["/health", "/metrics", "/flags", "/debug/pprof/", "/-/reload"]

      def code(url, extra=""):
          return machine.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' {extra} '{url}'"
          ).strip()

      # No data listener serves any of them, with or without credentials: the
      # request is just another unrouted request there.
      data_listeners = {
          "4204": "http://127.0.0.1:4204",
          "8080": "http://127.0.0.1:8080",
          "8443": "https://127.0.0.1:8443",
      }
      for name, base in data_listeners.items():
          tls = "--cacert ${selfSignedCert}/cert.pem" if name == "8443" else ""
          for page in pages:
              anon = code(base + page, tls)
              assert anon != "200", f"{name}{page} answered 200 anonymously"
              authed = code(base + page, tls + " -u admin:admin-password-value")  # gitleaks:allow
              assert authed != "200", f"{name}{page} answered 200 for admin"

      # They are all on the internal listener (plain HTTP, loopback only).
      for page in pages:
          assert code("http://127.0.0.1:4208" + page) == "200", page
      listeners = machine.succeed("ss -Hltn")
      assert "127.0.0.1:4208" in listeners, listeners
      assert "0.0.0.0:4208" not in listeners and "*:4208" not in listeners, listeners

      # Through nginx, /victoria/metrics is an ordinary unrouted read path, not
      # vmauth's own metrics page.
      body = machine.succeed(
          "curl -s -u admin:admin-password-value 'http://127.0.0.1:80/victoria/metrics'"  # gitleaks:allow
      )
      assert "vmauth_" not in body and "go_goroutines" not in body, body[:200]
    '';
  };

  internal-listener-address-reaches-the-unit-and-collides-like-any-other =
    pkgs.runCommand "vmauth-internal-listener-eval" { }
      (
        let
          execStart =
            m:
            (evalWith {
              services.victoriaStack = {
                metrics.enable = true;
              }
              // m;
            }).config.systemd.services.vmauth.serviceConfig.ExecStart;
          failedFor =
            m:
            lib.filter (lib.hasInfix "same address and port") (
              map (a: a.message) (
                builtins.filter (a: !a.assertion)
                  (evalWith {
                    services.victoriaStack = {
                      metrics.enable = true;
                    }
                    // m;
                  }).config.assertions
              )
            );
          checks = {
            "default internal address" = lib.hasInfix "-httpInternalListenAddr=127.0.0.1:4208" (execStart { });
            "custom internal address" = lib.hasInfix "-httpInternalListenAddr=127.0.0.1:4299" (execStart {
              vmauth.pages.ipAddress = "127.0.0.1";
              vmauth.pages.port = 4299;
            });
            "colliding with a data listener is rejected" =
              failedFor {
                vmauth.pages.ipAddress = "127.0.0.1";
                vmauth.pages.port = 4204;
              } != [ ];
            "the default does not collide" = failedFor { } == [ ];
            # The internal listener reads the SAME -tls array slot as listener 0, so
            # the array must stay explicit with a plain first entry.
            "TLS array keeps the internal slot plain when the https door is on" =
              lib.hasInfix "-tls=false -tls=true"
                (
                  lib.replaceStrings [ "'" ] [ "" ] (execStart {
                    vmauth.https = {
                      enable = true;
                      certFile = "/run/secrets/c.pem";
                      keyFile = "/run/secrets/k.pem";
                    };
                  })
                );
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "internal listener wiring broken: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # --- token validation (every message names the OPTION and entry numbers, never
  # a token value or the name of a mistyped key, which can itself be a token) ---

  duplicate-token-within-a-file-is-a-legible-error = mkBadTokensFileTest {
    name = "duplicate-token-in-file";
    tier = "read";
    yaml = ''
      tokens:
        - token: dup-token-value
        - token: other-token-value
        - token: dup-token-value
    '';
    expectInJournal = "readTokensFile lists the same token more than once (entries #1 and #3)";
    # vmauth's own fatal for a duplicate prints the token itself.
    expectNotInJournal = "dup-token-value";
  };

  duplicate-token-across-read-and-write-files-is-a-legible-error = mkBadTokensFileTest {
    name = "duplicate-token-across-files";
    tier = "read";
    yaml = ''
      tokens:
        - token: shared-token-value
    '';
    otherYaml = ''
      tokens:
        - token: shared-token-value
    '';
    expectInJournal = "the same token is in readTokensFile (entry #1) and writeTokensFile (entry #1)";
    expectNotInJournal = "shared-token-value";
  };

  unknown-key-in-a-token-entry-is-a-legible-error = mkBadTokensFileTest {
    name = "unknown-token-key";
    tier = "read";
    # `backend` (singular) must be rejected, not rendered as a fully UNSCOPED token.
    yaml = ''
      tokens:
        - token: some-token-value
          backend: ["metrics"]
    '';
    # (no apostrophes here: the expected text is embedded in a quoted shell command)
    expectInJournal = "readTokensFile entry #1 has an unknown key";
    expectNotInJournal = "some-token-value";
  };

  empty-admin-password-file-warns-and-creates-no-admin = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-empty-admin-password";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        # An empty file must not render an admin user with an EMPTY password
        # (`curl -u admin:` must be refused): it warns and renders no admin;
        # the token still works, so vmauth demonstrably keeps running.
        vmauth = {
          adminPasswordFile = "${pkgs.writeText "empty-admin-password" ""}";
          readTokensFile = "${readTokensFixture}";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      machine.succeed(
          "journalctl -u vmauth.service --no-pager | grep -F 'adminPasswordFile is empty or only whitespace' > /dev/null"
      )
      out = machine.succeed(
          "curl -s -w '\\n%{http_code}' -u 'admin:' 'http://127.0.0.1:4204/metrics/api/v1/labels'"
      ).rsplit("\n", 1)
      assert out[1].strip() == "401" and "Unauthorized" in out[0], out
      machine.succeed(
          "curl -sf -H 'Authorization: Bearer read-token-one' 'http://127.0.0.1:4204/metrics/api/v1/labels'"  # gitleaks:allow
      )
    '';
  };

  # A source guard: the render script handles every token and the admin password
  # in cleartext, so none of it may be passed as a jq argument, where any local
  # user could read /proc/<pid>/cmdline while the script runs. (The exposure
  # itself is a race with no stable runtime test; this pins the cause.)
  render-script-keeps-secrets-off-the-command-line =
    let
      script =
        (evalWith { services.victoriaStack.metrics.enable = true; })
        .config.systemd.services.vmauth.serviceConfig.ExecStartPre;
    in
    pkgs.runCommand "vmauth-render-script-no-secret-argv" { } ''
      if grep -nE -- '--arg(json)? ' ${script}; then
        echo "the render script passes data to jq as command-line arguments (visible in /proc/<pid>/cmdline)" >&2
        exit 1
      fi
      echo OK > $out
    '';

  # Scoping must not keep a WHOLE extra url_map entry because ANY of its paths
  # matched the token's prefix (a metrics-scoped token would get the logs and
  # traces paths of a multi-path entry), must not use a plain startswith (so
  # /metricsX is not /metrics), and must not abort the render on an entry with
  # no src_paths.
  scoped-token-filters-extra-url-map-paths-individually = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-scoped-extra-url-map";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        vmauth = {
          readTokensFile = "${pkgs.writeText "scoped-extra-read-tokens.yaml" ''
            tokens:
              - token: scoped-extra-metrics-only
                backends: ["metrics"]
              - token: unscoped-extra-read
          ''}";
          writeTokensFile = "${pkgs.writeText "scoped-extra-write-tokens.yaml" ''
            tokens:
              - token: scoped-extra-write-metrics-only
                backends: ["metrics"]
              - token: unscoped-extra-write
          ''}";
          extraReadUrlMap = [
            {
              # One entry, paths under two different backends.
              src_paths = [
                "/metrics/api/v1/status/tsdb"
                "/logs/select/extra"
              ];
              url_prefix = "http://127.0.0.1:4201/";
            }
            {
              # Merely STARTS with a backend prefix: a letter, a hyphen, an
              # underscore and a digit after it all continue the name.
              src_paths = [
                "/metricsX/foo"
                "/metrics-x/foo"
                "/metrics_x/foo"
                "/metrics9/foo"
              ];
              url_prefix = "http://127.0.0.1:4201/";
            }
            {
              # An alternation cannot be attributed to one backend.
              src_paths = [ "/metrics/(alt-one|alt-two)" ];
              url_prefix = "http://127.0.0.1:4201/";
            }
          ];
          extraWriteUrlMap = [
            {
              src_paths = [
                "/opentelemetry/extra"
                "/insert/journald/extra"
              ];
              url_prefix = "http://127.0.0.1:4201/";
            }
            {
              src_paths = [ "/opentelemetryX/foo" ];
              url_prefix = "http://127.0.0.1:4201/";
            }
          ];
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      users = {u["bearer_token"]: u["url_map"] for u in json.loads(machine.succeed("cat /run/vmauth/config.json"))["users"]}

      def paths(token):
          return [p for e in users[token] for p in e.get("src_paths", [])]

      # Scoped read token: only its own backend's path of the multi-path entry,
      # as an entry holding ONLY that path; none of the look-alikes.
      scoped = paths("scoped-extra-metrics-only")
      assert "/metrics/api/v1/status/tsdb" in scoped, scoped
      for leaked in (
          "/logs/select/extra",
          "/metricsX/foo",
          "/metrics-x/foo",
          "/metrics_x/foo",
          "/metrics9/foo",
          "/metrics/(alt-one|alt-two)",
      ):
          assert leaked not in scoped, (leaked, scoped)
      assert not any("src_paths" not in e for e in users["scoped-extra-metrics-only"]), users["scoped-extra-metrics-only"]
      assert all(len(e["src_paths"]) == 1 for e in users["scoped-extra-metrics-only"] if "tsdb" in e["src_paths"][0]), users["scoped-extra-metrics-only"]

      # Unscoped token: the full map, extra entries byte-for-byte intact.
      full = users["unscoped-extra-read"]
      def has(entries, src_paths):
          return any(e["src_paths"] == src_paths and e["url_prefix"] == "http://127.0.0.1:4201/" for e in entries)

      assert has(full, ["/metrics/api/v1/status/tsdb", "/logs/select/extra"]), full
      assert has(full, ["/metrics/(alt-one|alt-two)"]), full
      assert has(full, ["/metricsX/foo", "/metrics-x/foo", "/metrics_x/foo", "/metrics9/foo"]), full
      assert len(full) > len(users["scoped-extra-metrics-only"])

      # Same for the write tier.
      wscoped = paths("scoped-extra-write-metrics-only")
      assert "/opentelemetry/extra" in wscoped, wscoped
      for leaked in ("/insert/journald/extra", "/opentelemetryX/foo"):
          assert leaked not in wscoped, (leaked, wscoped)
      assert has(users["unscoped-extra-write"], ["/opentelemetry/extra", "/insert/journald/extra"])
    '';
  };

  # An extra entry with no src_paths is rejected by vmauth itself for any user
  # that receives it, but a scoped token has nothing to match it against and
  # must simply not get it.
  scoped-token-ignores-extra-entries-without-src-paths = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-scoped-no-src-paths";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];
      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          readTokensFile = "${pkgs.writeText "scoped-only-read-tokens.yaml" ''
            tokens:
              - token: scoped-only-metrics
                backends: ["metrics"]
          ''}";
          extraReadUrlMap = [ { url_prefix = "http://127.0.0.1:4201/"; } ];
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      users = json.loads(machine.succeed("cat /run/vmauth/config.json"))["users"]
      assert len(users) == 1 and all("src_paths" in e for e in users[0]["url_map"]), users
    '';
  };

  # --- the caller's credential is not forwarded to backends ---
  #
  # vmauth proxies the Authorization header onward by default (its docs say so, and
  # how to strip it: an empty `Authorization:` in `headers`). The built-in backends
  # sit on loopback and ignore it, but an extra route to another host would receive
  # every token and admin password that passes through it.

  # Stripped on every module-built route except the three /mcp/* routes, which
  # deliberately keep the Authorization header (see forwardsToken below).
  authorization-is-stripped-on-every-module-built-route =
    pkgs.runCommand "vmauth-authorization-stripped" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics = {
                enable = true;
                mcp.enable = true;
              };
              logs = {
                enable = true;
                mcp.enable = true;
              };
              traces = {
                enable = true;
                mcp.enable = true;
              };
              vmauth.extraRequestHeaders = [ "X-Test: 1" ];
            };
          };
          # The MCP servers send the caller's token back to the read tier
          # (docs/decisions/0023), so only their three routes keep it.
          forwardsToken = e: lib.any (lib.hasPrefix "/mcp/") e.src_paths;
          files = [
            "READ_URL_MAP_FILE"
            "WRITE_URL_MAP_FILE"
            "OPEN_INGEST_PATHS_FILE"
          ];
          strips =
            file:
            lib.all (e: lib.head (e.headers or [ "" ]) == "Authorization:") (
              lib.filter (e: !forwardsToken e) (urlMapFile file evaluated)
            );
          readMap = urlMapFile "READ_URL_MAP_FILE" evaluated;
          checks = lib.genAttrs files (f: urlMapFile f evaluated != [ ] && strips f) // {
            "the operator's own headers follow the strip" = lib.all (
              e:
              e.headers == [
                "Authorization:"
                "X-Test: 1"
              ]
            ) (lib.filter (e: !forwardsToken e) readMap);
            "the three MCP routes keep the caller's token" =
              lib.length (lib.filter forwardsToken readMap) == 3
              && lib.all (e: e.headers == [ "X-Test: 1" ]) (lib.filter forwardsToken readMap);
            "a module-built read route outside /mcp still strips it" = lib.any (
              e: e.src_paths == [ "/traces/select/.*" ] && lib.head e.headers == "Authorization:"
            ) readMap;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "Authorization is not stripped everywhere: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # For real: a tiny backend that echoes the headers it receives sits behind two
  # extra routes; the caller's Authorization must not arrive, and a header the
  # operator sets on an entry still wins.
  authorization-does-not-reach-an-extra-route-backend = pkgs.testers.nixosTest {
    name = "victoria-stack-vmauth-authorization-not-forwarded";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
      ];

      systemd.services.echo-headers = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = lib.getExe (
          pkgs.writers.writePython3Bin "echo-headers" { flakeIgnore = [ "E501" ]; } ''
            import json
            from http.server import BaseHTTPRequestHandler, HTTPServer


            class Handler(BaseHTTPRequestHandler):
                def do_GET(self):
                    body = json.dumps({k.lower(): v for k, v in self.headers.items()}).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)

                def log_message(self, *args):
                    pass


            HTTPServer(("127.0.0.1", 4299), Handler).serve_forever()
          ''
        );
      };

      services.victoriaStack = {
        metrics.enable = true;
        vmauth = {
          adminPasswordFile = "${adminPasswordFixture}";
          extraReadUrlMap = [
            {
              src_paths = [ "/echo" ];
              url_prefix = "http://127.0.0.1:4299/";
            }
            {
              src_paths = [ "/echo-entry" ];
              url_prefix = "http://127.0.0.1:4299/";
              headers = [ "Authorization: Bearer from-the-entry" ];
            }
          ];
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "vmauth.service")
      machine.wait_for_unit("echo-headers.service")
      machine.wait_for_open_port(4299)
      machine.wait_for_open_port(4204)

      def echoed(path):
          return json.loads(
              machine.succeed(f"curl -sf -u admin:admin-password-value 'http://127.0.0.1:4204{path}'")  # gitleaks:allow
          )

      plain = echoed("/echo")
      assert "authorization" not in plain, plain

      overridden = echoed("/echo-entry")
      assert overridden.get("authorization") == "Bearer from-the-entry", overridden
    '';
  };

  # A `.*`-equivalent spelling routes everything just as well, so it warns too.
  extra-url-map-match-everything-variants-warn =
    pkgs.runCommand "vmauth-match-everything-variants" { }
      (
        let
          warnsFor =
            option: path:
            lib.any (lib.hasInfix "matches every path") (
              (evalWith {
                services.victoriaStack = {
                  metrics.enable = true;
                  vmauth.${option} = [
                    {
                      src_paths = [ path ];
                      url_prefix = "http://127.0.0.1:4201/";
                    }
                  ];
                };
              }).config.warnings
            );
          broad = [
            ".*"
            "/.*"
            ".+"
            "/.+"
            "/(.*)"
            "/(?:.*)"
            "^/.*"
            "(.*)"
          ];
          narrow = [
            "/metrics/.*"
            "/foo(.*)"
            "/x.+"
            "/custom-route"
          ];
          checks = lib.listToAttrs (
            lib.concatMap
              (
                option:
                map (p: lib.nameValuePair "${option} warns for ${p}" (warnsFor option p)) broad
                ++ map (p: lib.nameValuePair "${option} does NOT warn for ${p}" (!(warnsFor option p))) narrow
              )
              [
                "extraReadUrlMap"
                "extraWriteUrlMap"
              ]
          );
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "match-everything warning wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
      );

  # vmauth.extraFlags is escaped like the storage services' extraFlags: one list
  # element is exactly one argument (a plain space-join would turn "-x=a b"
  # into two arguments).
  vmauth-extra-flags-stay-one-argument-each = pkgs.runCommand "vmauth-extra-flags-escaping" { } (
    let
      execStart =
        m:
        (evalWith {
          services.victoriaStack = {
            metrics.enable = true;
          }
          // m;
        }).config.systemd.services.vmauth.serviceConfig.ExecStart;
      withSpaces = execStart { vmauth.extraFlags = [ "-x=a b" ]; };
      checks = {
        "a value with a space stays one quoted argument" = lib.hasInfix "'-x=a b'" withSpaces;
        # The credential specifier must still reach systemd intact.
        "the https door's %d credential flags survive" = lib.hasInfix "%d/https-cert" (execStart {
          vmauth.https = {
            enable = true;
            certFile = "/run/secrets/c.pem";
            keyFile = "/run/secrets/k.pem";
          };
        });
      };
      failed = lib.filterAttrs (_: ok: !ok) checks;
    in
    if failed == { } then
      "echo OK > $out"
    else
      throw "vmauth extraFlags escaping wrong: ${builtins.toJSON (builtins.attrNames failed)}\n${withSpaces}"
  );

  # vmauth.idleConnTimeout is mirrored into nginx's proxy_*_timeout (ADR 0016), so
  # it must be a form BOTH accept: nginx rejects Go-style fractions like 1.5m.
  idle-conn-timeout-accepts-only-forms-nginx-also-understands =
    let
      t = (evalWith { }).options.services.victoriaStack.vmauth.idleConnTimeout.type;
    in
    pkgs.runCommand "idle-conn-timeout-format" { } (
      let
        checks = {
          "30s" = t.check "30s";
          "5m" = t.check "5m";
          "1h" = t.check "1h";
          "1.5m rejected" = !(t.check "1.5m");
          "a bare number rejected (unit ambiguity)" = !(t.check "300");
          "garbage rejected" = !(t.check "five minutes");
        };
        failed = lib.filterAttrs (_: ok: !ok) checks;
      in
      if failed == { } then
        "echo OK > $out"
      else
        throw "idleConnTimeout format wrong for: ${builtins.toJSON (builtins.attrNames failed)}"
    );

  # systemd expands specifiers and ${VAR} even inside quotes: user-supplied
  # text must reach ExecStart escaped, while the module's own %d
  # credential-directory flags must stay raw (escaping them would break
  # every TLS credential). Boot proof: storage-execstart-specifiers-reach-process-literally.
  vmauth-execstart-escapes-user-text-but-not-own-specifiers =
    pkgs.runCommand "vmauth-execstart-escapes-user-text" { }
      (
        let
          execStart =
            (evalWith {
              services.victoriaStack = {
                metrics.enable = true;
                vmauth = {
                  extraFlags = [ "-envflag.prefix=p%h-\${HOME}" ];
                  idleConnTimeout = "5m";
                  backendTls.caFile = "/run/fake/ca.pem";
                };
              };
            }).config.systemd.services.vmauth.serviceConfig.ExecStart;
          checks = {
            "extraFlags escaped" = lib.hasInfix "-envflag.prefix=p%%h-$${HOME}" execStart;
            "no raw %h left" = !(lib.hasInfix "p%h" execStart);
            "own %d credential flag stays raw" = lib.hasInfix "-backend.TLSCAFile=%d/backend-tls-ca" execStart;
          };
          failed = lib.filterAttrs (_: ok: !ok) checks;
        in
        if failed == { } then
          "echo OK > $out"
        else
          throw "vmauth ExecStart escaping wrong: ${builtins.toJSON (builtins.attrNames failed)}\n${execStart}"
      );

  # A plain `types.int` would let a negative limit through (-maxConcurrentRequests=-5), and
  # `types.port` accepts 0 (the kernel picks a random port, which no client
  # can be told about).
  vmauth-limit-and-port-option-types =
    let
      o = (evalWith { }).options.services.victoriaStack.vmauth;
      limits = [
        "maxConcurrentRequests"
        "maxConcurrentPerUserRequests"
      ];
      limitChecks = lib.concatMap (
        name:
        let
          type = o.${name}.type;
        in
        [
          {
            name = "${name} accepts 1";
            ok = type.check 1;
          }
          {
            name = "${name} accepts 1000";
            ok = type.check 1000;
          }
          {
            name = "${name} accepts null";
            ok = type.check null;
          }
          {
            name = "${name} rejects 0";
            ok = !(type.check 0);
          }
          {
            name = "${name} rejects -5";
            ok = !(type.check (-5));
          }
        ]
      ) limits;
      portChecks =
        lib.concatMap
          (
            door:
            let
              type = o.${door}.port.type;
            in
            [
              {
                name = "${door}.port accepts 1";
                ok = type.check 1;
              }
              {
                name = "${door}.port accepts 65535";
                ok = type.check 65535;
              }
              {
                name = "${door}.port rejects 0";
                ok = !(type.check 0);
              }
              {
                name = "${door}.port rejects 65536";
                ok = !(type.check 65536);
              }
              {
                name = "${door}.port rejects -1";
                ok = !(type.check (-1));
              }
            ]
          )
          [
            "https"
            "http"
          ];
      failed = lib.filter (c: !c.ok) (limitChecks ++ portChecks);
    in
    pkgs.runCommand "vmauth-limit-and-port-option-types" { } (
      if failed == [ ] then
        "echo OK > $out"
      else
        throw "vmauth option types wrong for: ${builtins.toJSON (map (c: c.name) failed)}"
    );
}
