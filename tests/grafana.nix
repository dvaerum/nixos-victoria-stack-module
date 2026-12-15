{ pkgs, nixosModule }:

let
  inherit (pkgs) lib;
  module = nixosModule.nixosModules.victoriaStack;

  testLib = import ./lib.nix { inherit pkgs nixosModule; };
  inherit (testLib)
    mkWarningFiresCheck
    mkNoWarningsCheck
    evalWith
    grafanaReadTokenFile
    vmauthReadTokensWithGrafana
    ;

  # services.grafana.* itself is entirely the consumer's own
  # responsibility (docs/decisions/0010) -- this module only adds
  # datasource provisioning on top of whatever Grafana config already
  # exists. This stands in for "the consumer's own config": nixpkgs'
  # grafana module now requires a real secret_key file-provider (no
  # silent default), so a throwaway one is provided here, same as any
  # real deployment would via its own secrets mechanism.
  secretKeyFixture = pkgs.writeText "grafana-secret-key" "test-fixture-secret-key-not-real";

  grafanaConsumerConfig = {
    services.grafana = {
      enable = true;
      settings.security.secret_key = "$__file{${secretKeyFixture}}";
    };
  };

  # grafana.enable needs a read token Grafana sends and the same token in
  # vmauth's read tier (docs/decisions/0029).
  grafanaTokenWiring = {
    services.victoriaStack = {
      grafana.readTokenFile = "${grafanaReadTokenFile}";
      vmauth.readTokensFile = "${vmauthReadTokensWithGrafana}";
    };
  };

  metricsGrafanaBase = {
    services.victoriaStack = {
      metrics.enable = true;
      grafana.enable = true;
    };
    services.grafana.enable = true;
  };

  extraDatasource = isDefault: {
    services.grafana.provision.datasources.settings.datasources = [
      {
        name = "MyOwnPrometheus";
        type = "prometheus";
        uid = "my-own-ds";
        url = "http://127.0.0.1:9090";
        inherit isDefault;
      }
    ];
  };

  # The remaining 4 of the 2^3 - 1 = 7 non-empty backend combinations
  # (all-3, metrics-only, and logs+traces-without-metrics below already
  # cover 3) -- each is a genuinely different datasourceSpecs permutation
  # that could independently hit the same class of bug the isDefault
  # auto-promotion check below was written for (a real Grafana >=12.2
  # provisioning crash-loop is also combination-specific
  # by nature: deleteDatasources/declarativePlugins both build their
  # contents from the exact same enabled-backend set).
  mkDatasourceComboTest =
    {
      name,
      backends,
      expectPresent,
      expectAbsent,
    }:
    pkgs.testers.nixosTest {
      name = "victoria-stack-grafana-${name}";

      containers.machine = {
        imports = [
          module
          testLib.testStartupTimeouts
          grafanaConsumerConfig
          grafanaTokenWiring
        ];
        services.victoriaStack = backends // {
          grafana.enable = true;
        };
      };

      testScript = ''
        ${testLib.waitActivePython}
        start_all()
        wait_active(machine, "grafana.service")
        machine.wait_for_open_port(3000)

        datasources = machine.succeed(
            "curl -sf -u admin:admin 'http://127.0.0.1:3000/api/datasources'"  # gitleaks:allow
        )
        for marker in ${builtins.toJSON expectPresent}:
            assert marker in datasources, f"expected {marker!r} present: {datasources!r}"
        for marker in ${builtins.toJSON expectAbsent}:
            assert marker not in datasources, f"expected {marker!r} absent: {datasources!r}"
      '';
    };
in
{
  datasources-provisioned-for-enabled-backends = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-datasources-provisioned";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        grafana.enable = true;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      machine.wait_for_open_port(3000)

      # Default Grafana admin credentials (admin/admin) since this test
      # doesn't override security.admin_password -- fine for a throwaway
      # container, never done this way for a real deployment (this
      # module's own adminPasswordFile-style options are for vmauth, not
      # Grafana -- see docs/decisions/0010, Grafana keeps its own auth).
      datasources = machine.succeed(
          "curl -sf -u admin:admin 'http://127.0.0.1:3000/api/datasources'"  # gitleaks:allow
      )
      assert "victoriametrics-metrics-datasource" in datasources
      assert "victoriametrics-logs-datasource" in datasources
      assert "jaeger" in datasources
    '';
  };

  # The datasources must point at vmauth's read tier, not at a backend:
  # Grafana's datasource proxy forwards any method and path for any Viewer, so
  # a raw backend URL lets a Viewer write and delete (docs/decisions/0029).
  datasources-through-vmauth-read-tier = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-datasources-through-vmauth";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        grafana.enable = true;
        nginx = {
          enable = true;
          domain = "victoria-stack-test.example.com";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "grafana.service")
      machine.wait_for_open_port(3000)

      datasources = json.loads(machine.succeed(
          "curl -sf -u admin:admin 'http://127.0.0.1:3000/api/datasources'"  # gitleaks:allow
      ))
      urls = {d["uid"]: d["url"] for d in datasources}
      assert urls == {
          "victoriametrics-ds": "http://127.0.0.1:4204/metrics",
          "victorialogs-ds": "http://127.0.0.1:4204/logs",
          "victoriatraces-ds": "http://127.0.0.1:4204/traces/select/jaeger",
      }, f"datasources must go through vmauth's read tier, not a backend: {urls!r}"
    '';
  };

  # The security property of docs/decisions/0029, end to end with the real
  # plugins: a Grafana Viewer reads through the datasource proxy, and every
  # write/delete/snapshot/flags request is rejected by vmauth's read tier
  # (docs/decisions/0021) -- and really changes nothing in the backend.
  viewer-reads-but-cannot-write-through-datasource-proxy = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-viewer-read-only";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      services.victoriaStack = {
        metrics.enable = true;
        logs.enable = true;
        traces.enable = true;
        grafana.enable = true;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      import json

      start_all()
      wait_active(machine, "grafana.service")
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(3000)
      machine.wait_for_open_port(4204)

      admin = "-u admin:admin"  # gitleaks:allow
      viewer = "-u viewer:viewer-fixture-password"  # gitleaks:allow
      grafana = "http://127.0.0.1:3000"

      machine.wait_until_succeeds(f"curl -sf {admin} {grafana}/api/health")

      # The header file holds the read token, so only Grafana's own user may read it.
      mode = machine.succeed("stat -c %a /run/grafana/vmauth-authorization").strip()
      assert mode == "600", f"the token header file must be owner-only, got {mode!r}"

      machine.succeed(
          f"curl -sf {admin} -X POST {grafana}/api/admin/users "
          "-H 'Content-Type: application/json' "
          "-d '{\"name\":\"viewer\",\"login\":\"viewer\",\"password\":\"viewer-fixture-password\"}'"  # gitleaks:allow
      )
      role = json.loads(machine.succeed(f"curl -sf {viewer} {grafana}/api/user/orgs"))[0]["role"]
      assert role == "Viewer", f"the probe user must be a plain Viewer, got {role!r}"

      # The ingest formats are line based and drop an unterminated last line,
      # so every body is sent with a trailing newline.
      def curl_with_body(data, curl_args):
          return f"printf '%s\\n' '{data}' | curl -H 'Content-Type: application/stream+json' --data-binary @- {curl_args}"

      def proxy(ds, method, path, data=None):
          args = f"-s -w '\\n%{{http_code}}' {viewer} -X {method} '{grafana}/api/datasources/proxy/uid/{ds}{path}'"
          out = machine.succeed(curl_with_body(data, args) if data else f"curl {args}")
          text, code = out.rsplit("\n", 1)
          return int(code), text

      # Data the operator writes straight to the backends.
      machine.succeed(
          curl_with_body(
              "grafana_probe_metric 42",
              "-sf -X POST http://127.0.0.1:4209/insert/0/prometheus/api/v1/import/prometheus",
          )
      )
      # vmstorage's flush: the samples are readable at once, not after its periodic one.
      machine.succeed("curl -sf -X POST http://127.0.0.1:4210/internal/force_flush")
      machine.succeed(
          curl_with_body(
              '{"_msg":"operator-line","date":"0"}',
              "-sf -X POST 'http://127.0.0.1:4202/insert/jsonline?_time_field=date'",
          )
      )
      machine.wait_until_succeeds(
          "out=$(curl -sf http://127.0.0.1:4202/select/logsql/query -d 'query=operator-line') && [[ $out == *operator-line* ]]"
      )

      # Reads work through the proxy.
      def read_ok(ds, path, needle):
          code, text = proxy(ds, "GET", path)
          assert code == 200 and needle in text, (ds, path, code, text[:300])

      machine.wait_until_succeeds(
          "out=$(curl -sf http://127.0.0.1:4201/select/0/prometheus/api/v1/series -d 'match[]=grafana_probe_metric') "
          "&& [[ $out == *grafana_probe_metric* ]]"
      )
      read_ok("victoriametrics-ds", "/api/v1/series?match[]=grafana_probe_metric", "grafana_probe_metric")
      read_ok("victoriametrics-ds", "/api/v1/labels", "__name__")
      # The Metrics browser loads both of these together and shows "Failed to
      # load metrics" when either fails (docs/decisions/0021).
      read_ok("victoriametrics-ds", "/api/v1/metadata", '"status":"success"')
      read_ok("victoriametrics-ds", "/api/v1/label/__name__/values", "grafana_probe_metric")
      read_ok("victorialogs-ds", "/select/logsql/query?query=operator-line", "operator-line")

      # Everything that changes or leaks state is refused by vmauth itself.
      def refused(ds, method, path, data=None):
          code, text = proxy(ds, method, path, data)
          assert code == 400 and "missing route" in text, (ds, method, path, code, text[:300])

      refused("victoriametrics-ds", "POST", "/api/v1/import/prometheus", "viewer_written_metric 1")
      refused("victoriametrics-ds", "POST", "/api/v1/admin/tsdb/delete_series?match[]=grafana_probe_metric")
      refused("victoriametrics-ds", "GET", "/snapshot/create")
      refused("victoriametrics-ds", "GET", "/flags")
      # The plugin also asks for these, but only optionally; kept out on purpose.
      refused("victoriametrics-ds", "GET", "/api/v1/rules")
      refused("victoriametrics-ds", "POST", "/api/v1/metadata/import")
      refused(
          "victorialogs-ds", "POST", "/insert/jsonline?_time_field=date",
          '{"_msg":"viewer-written-line","date":"0"}',
      )
      refused("victorialogs-ds", "GET", "/flags")

      # ...and nothing happened in the backends.
      # Flush again, as above.
      machine.succeed("curl -sf -X POST http://127.0.0.1:4210/internal/force_flush")
      series = machine.succeed(
          "curl -sf http://127.0.0.1:4201/select/0/prometheus/api/v1/series --data-urlencode 'match[]={__name__=~\".+\"}'"
      )
      assert "grafana_probe_metric" in series, f"delete_series must not have run: {series!r}"
      assert "viewer_written_metric" not in series, f"import must not have run: {series!r}"
      logs = machine.succeed("curl -sf http://127.0.0.1:4202/select/logsql/query -d 'query=*'")
      assert "viewer-written-line" not in logs, f"insert must not have run: {logs!r}"
    '';
  };

  # A replaced token file must reach Grafana: it only reads the token at start,
  # so the watcher has to restart it. Grafana is rotated BEFORE vmauth, so the
  # in-between state (Grafana sending the new token to a vmauth that does not
  # know it yet) proves Grafana really sends the new one, not the old.
  read-token-rotation-restarts-grafana = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-token-rotation";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
      ];
      # Runtime paths (not store paths) so the test can replace them.
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/grafana-token 0600 root root - grafana-rotation-token-one"
        "f /var/lib/rotation/vmauth-read.yaml 0600 root root - tokens:\\n  - token: grafana-rotation-token-one\\n"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        grafana = {
          enable = true;
          readTokenFile = "/var/lib/rotation/grafana-token";
        };
        vmauth.readTokensFile = "/var/lib/rotation/vmauth-read.yaml";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(3000)
      machine.wait_for_open_port(4204)
      machine.wait_for_unit("grafana-read-token-watch.path")
      machine.wait_for_unit("vmauth-secret-watch-read-tokens.path")

      admin = "-u admin:admin"  # gitleaks:allow
      proxy = "http://127.0.0.1:3000/api/datasources/proxy/uid/victoriametrics-ds/api/v1/labels"

      def direct_status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' 'http://127.0.0.1:4204/metrics/api/v1/labels'"
          ).strip()

      def invocation(unit):
          return machine.succeed(f"systemctl show -p InvocationID --value {unit}").strip()

      def settled(path_unit, helper):
          # The path unit re-arms only once its helper has finished.
          machine.wait_until_succeeds(
              f"systemctl show -p SubState --value {path_unit} | grep -x waiting > /dev/null", timeout=120
          )
          machine.wait_until_succeeds(
              f"systemctl show -p ActiveState --value {helper} | grep -x inactive > /dev/null", timeout=120
          )

      def wait_proxy(ok):
          machine.wait_until_succeeds(
              f"test \"$(curl -s -o /dev/null -w '%{{http_code}}' {admin} '{proxy}')\" "
              f"{'=' if ok else '!='} 200",
              timeout=180,
          )

      wait_proxy(True)
      assert direct_status("grafana-rotation-token-one") == "200"

      # 1. New token to Grafana only: Grafana restarts and now sends a token that
      #    vmauth does not list.
      settled("grafana-read-token-watch.path", "grafana-secret-restart.service")
      was = invocation("grafana.service")
      machine.succeed("printf %s grafana-rotation-token-two > /var/lib/rotation/grafana-token")
      machine.wait_until_succeeds(
          f"test \"$(systemctl show -p InvocationID --value grafana.service)\" != {was}", timeout=180
      )
      wait_active(machine, "grafana.service")
      machine.wait_for_open_port(3000)
      header = machine.succeed("cat /run/grafana/vmauth-authorization")
      assert header == "Bearer grafana-rotation-token-two", f"Grafana restarted with the old header: {header!r}"
      wait_proxy(False)

      # 2. vmauth learns the new token and forgets the old one.
      settled("vmauth-secret-watch-read-tokens.path", "vmauth-secret-restart.service")
      was = invocation("vmauth.service")
      machine.succeed("printf 'tokens:\\n  - token: grafana-rotation-token-two\\n' > /var/lib/rotation/vmauth-read.yaml")
      machine.wait_until_succeeds(
          f"test \"$(systemctl show -p InvocationID --value vmauth.service)\" != {was}", timeout=180
      )
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)

      wait_proxy(True)
      assert direct_status("grafana-rotation-token-two") == "200"
      assert direct_status("grafana-rotation-token-one") == "401", "the old token must be refused"
    '';
  };

  only-enabled-backends-get-datasources = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-only-enabled-backends";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      services.victoriaStack = {
        metrics.enable = true;
        # logs/traces deliberately left disabled.
        grafana.enable = true;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      machine.wait_for_open_port(3000)

      datasources = machine.succeed(
          "curl -sf -u admin:admin 'http://127.0.0.1:3000/api/datasources'"  # gitleaks:allow
      )
      assert "victoriametrics-metrics-datasource" in datasources
      assert "victoriametrics-logs-datasource" not in datasources
      assert "jaeger" not in datasources
    '';
  };

  # Reverse of the above: metrics disabled, logs+traces enabled. isDefault
  # is hardcoded true only on the metrics datasource spec
  # (nixosModule/victoriaStack/grafana.nix) -- when metrics is absent, no
  # datasource is marked default at all. This checks that combination still
  # provisions correctly (declarativePlugins only pulls
  # in the metrics/logs plugins conditionally; this confirms Grafana
  # starts cleanly and both remaining datasources are present without the
  # metrics plugin/datasource in the mix).
  logs-and-traces-datasources-without-metrics = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-logs-and-traces-without-metrics";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      services.victoriaStack = {
        # metrics deliberately left disabled.
        logs.enable = true;
        traces.enable = true;
        grafana.enable = true;
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      machine.wait_for_open_port(3000)

      datasources = machine.succeed(
          "curl -sf -u admin:admin 'http://127.0.0.1:3000/api/datasources'"  # gitleaks:allow
      )
      assert "victoriametrics-metrics-datasource" not in datasources
      assert "victoriametrics-logs-datasource" in datasources
      assert "jaeger" in datasources

      # Grafana's own provisioning auto-promotes the first-listed
      # datasource to isDefault=true when none of the provisioned entries
      # claims it -- isDefault being hardcoded false on both the logs and
      # traces specs doesn't mean "no default at all", it means "let
      # Grafana decide", and Grafana always picks one. The real invariant
      # worth checking is that exactly one is default (not zero, not
      # both), and that it isn't the disabled metrics datasource (which
      # isn't provisioned at all in this combination, so that's already
      # covered by the "not in datasources" assertion above).
      assert datasources.count('"isDefault":true') == 1, (
          "expected exactly one datasource marked default when metrics "
          "is disabled (Grafana auto-promotes one when none is explicit)"
      )
    '';
  };

  logs-only-datasource = mkDatasourceComboTest {
    name = "logs-only";
    backends = {
      logs.enable = true;
    };
    expectPresent = [ "victoriametrics-logs-datasource" ];
    expectAbsent = [
      "victoriametrics-metrics-datasource"
      "jaeger"
    ];
  };

  traces-only-datasource = mkDatasourceComboTest {
    name = "traces-only";
    backends = {
      traces.enable = true;
    };
    expectPresent = [ "jaeger" ];
    expectAbsent = [
      "victoriametrics-metrics-datasource"
      "victoriametrics-logs-datasource"
    ];
  };

  metrics-and-logs-datasources = mkDatasourceComboTest {
    name = "metrics-and-logs";
    backends = {
      metrics.enable = true;
      logs.enable = true;
    };
    expectPresent = [
      "victoriametrics-metrics-datasource"
      "victoriametrics-logs-datasource"
    ];
    expectAbsent = [ "jaeger" ];
  };

  metrics-and-traces-datasources = mkDatasourceComboTest {
    name = "metrics-and-traces";
    backends = {
      metrics.enable = true;
      traces.enable = true;
    };
    expectPresent = [
      "victoriametrics-metrics-datasource"
      "jaeger"
    ];
    expectAbsent = [ "victoriametrics-logs-datasource" ];
  };

  grafana-enabled-with-zero-backends-warns = mkWarningFiresCheck {
    name = "grafana-enabled-with-zero-backends-warns";
    expectMessageSubstring = "no datasource is actually provisioned";
    module = {
      services.victoriaStack.grafana.enable = true;
      services.grafana.enable = true;
      # metrics/logs/traces all deliberately left disabled.
    };
  };

  # An operator cannot act on a module-internal name, so the warning must not
  # contain one.
  grafana-zero-backends-warning-has-no-internal-identifier =
    pkgs.runCommand "grafana-zero-backends-warning-has-no-internal-identifier" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack.grafana.enable = true;
            services.grafana.enable = true;
          };
          leaking = lib.filter (lib.hasInfix "datasourceSpecs") evaluated.config.warnings;
        in
        if leaking == [ ] then
          "touch $out"
        else
          throw "warning names the internal identifier datasourceSpecs: ${builtins.toJSON leaking}"
      );

  # Control: any one backend enabled alongside grafana.enable -- no
  # warning should fire.
  grafana-enabled-with-a-backend-does-not-warn = mkNoWarningsCheck {
    name = "grafana-enabled-with-a-backend-does-not-warn";
    module = {
      services.victoriaStack = {
        metrics.enable = true;
        grafana.enable = true;
      };
      services.grafana.enable = true;
    };
  };

  # The README says an extra datasource "merges cleanly"; a second default
  # next to the module's own VictoriaMetrics default does not (Grafana refuses
  # two defaults), so evaluation names both.
  extra-default-datasource-warns-naming-both = mkWarningFiresCheck {
    name = "extra-default-datasource-warns-naming-both";
    expectMessageSubstring = "MyOwnPrometheus, VictoriaMetrics";
    module = {
      imports = [
        metricsGrafanaBase
        (extraDatasource true)
      ];
    };
  };

  extra-non-default-datasource-does-not-warn = mkNoWarningsCheck {
    name = "extra-non-default-datasource-does-not-warn";
    module = {
      imports = [
        metricsGrafanaBase
        (extraDatasource false)
      ];
    };
  };

  # Without Grafana's own `prune:
  # true` top-level provisioning key, a datasource removed from the
  # file entirely (a backend disabled after having been enabled) is
  # never actually deleted -- deleteDatasources (built from the SAME
  # datasourceSpecs as `datasources`) is also missing that entry on the
  # next run, so nothing ever revisits it. This only tests the Nix-level
  # setting itself (deterministic, under this module's own control) --
  # NOT the live Grafana behavior it's supposed to trigger: on the pinned
  # Grafana version, `prune: true` does NOT actually prune anything
  # (upstream bug github.com/grafana/grafana/issues/94645, fix in
  # grafana/grafana#83034; see nixosModule/victoriaStack/grafana.nix's own
  # comment). This test's scope is "did we configure the documented setting",
  # not "does upstream's bug happen to be fixed".
  prune-is-configured-for-datasource-provisioning =
    pkgs.runCommand "grafana-prune-is-configured" { }
      (
        let
          evaluated = evalWith {
            services.victoriaStack = {
              metrics.enable = true;
              grafana.enable = true;
            };
          };
          prune = evaluated.config.services.grafana.provision.datasources.settings.prune or null;
        in
        if prune == true then
          "echo OK > $out"
        else
          throw "expected services.grafana.provision.datasources.settings.prune = true, got ${builtins.toJSON prune}"
      );

  # Datasource URLs are vmauth's internal data listener (dialled on loopback
  # for a wildcard address) plus the backend's read prefix. They no longer
  # derive from the backends' effectiveUrl (docs/decisions/0019): vmauth does
  # that hop, so the seam stays in one place.
  datasource-urls-go-through-vmauth-listener =
    pkgs.runCommand "grafana-datasource-urls-go-through-vmauth-listener" { }
      (
        let
          evaluated = evalWith {
            imports = [ grafanaTokenWiring ];
            services.victoriaStack = {
              metrics = {
                enable = true;
                effectiveUrl = lib.mkForce "http://m.example.invalid:9999";
              };
              logs.enable = true;
              traces.enable = true;
              grafana.enable = true;
              vmauth.ipAddress = "0.0.0.0";
              vmauth.port = 4999;
            };
          };
          urls = map (d: d.url) evaluated.config.services.grafana.provision.datasources.settings.datasources;
          expected = [
            "http://127.0.0.1:4999/metrics"
            "http://127.0.0.1:4999/logs"
            "http://127.0.0.1:4999/traces/select/jaeger"
          ];
        in
        if urls == expected then
          "echo OK > $out"
        else
          throw "datasource urls must be vmauth's connect address plus the read prefix: expected ${builtins.toJSON expected}, got ${builtins.toJSON urls}"
      );

  # Every datasource sends the read token as an Authorization header read from
  # the unit's credentials directory; the token itself never reaches the store.
  datasources-send-the-read-token-from-a-credential =
    pkgs.runCommand "grafana-datasources-send-the-read-token-from-a-credential" { }
      (
        let
          evaluated = evalWith {
            imports = [ grafanaTokenWiring ];
            services.grafana.enable = true;
            services.victoriaStack = {
              metrics.enable = true;
              logs.enable = true;
              traces.enable = true;
              grafana.enable = true;
            };
          };
          settings = evaluated.config.services.grafana.provision.datasources.settings;
          headerFile = "/run/grafana/vmauth-authorization";
          checks = {
            "header name on every datasource" = lib.all (
              d: d.jsonData.httpHeaderName1 == "Authorization"
            ) settings.datasources;
            "header value is one $__file{} on every datasource" = lib.all (
              d: d.secureJsonData.httpHeaderValue1 == "$__file{${headerFile}}"
            ) settings.datasources;
            # nixpkgs warns about any secureJsonData value that is not a whole
            # $__file{}/$__env{} reference, a prefix such as "Bearer " included.
            "no secureJsonData leak warning from nixpkgs" =
              !(lib.any (lib.hasInfix "secureJsonData") evaluated.config.warnings);
            "header file is built from the credential before Grafana starts" =
              lib.any (lib.hasInfix "grafana-vmauth-auth-header") (
                map toString evaluated.config.systemd.services.grafana.serviceConfig.ExecStartPre
              );
            "credential loaded into the grafana unit" = lib.elem "grafana-read-token:${grafanaReadTokenFile}" (
              evaluated.config.systemd.services.grafana.serviceConfig.LoadCredential
            );
            "token value absent from the provisioning settings" =
              !(lib.hasInfix testLib.grafanaReadToken (builtins.toJSON settings));
          };
          failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "datasource credential wiring broken: ${builtins.toJSON failed}"
      );

  # Like vmauth's own secret files: a plain string (a Nix path literal would
  # copy the secret into the store at evaluation), and a replaced file restarts
  # the unit that only reads it at start.
  grafana-read-token-file-is-a-plain-string-and-watched =
    pkgs.runCommand "grafana-read-token-file-is-a-plain-string-and-watched" { }
      (
        let
          evaluated = evalWith {
            imports = [ grafanaTokenWiring ];
            services.victoriaStack = {
              metrics.enable = true;
              grafana.enable = true;
            };
          };
          watch = evaluated.config.systemd.paths."grafana-read-token-watch" or null;
          checks = {
            "option type is str" =
              evaluated.options.services.victoriaStack.grafana.readTokenFile.type.nestedTypes.elemType.name
              == "str";
            "a path watches the file" =
              watch != null && watch.pathConfig.PathChanged == "${grafanaReadTokenFile}";
            # Every key: a path unit without Unit= would trigger a service named
            # after itself (which does not exist), and one not wanted by
            # multi-user.target is never started, so rotations go unnoticed.
            "the path unit triggers the restart helper and nothing else" =
              watch.pathConfig == {
                PathChanged = "${grafanaReadTokenFile}";
                Unit = "grafana-secret-restart.service";
              };
            "the path unit starts with the system" = watch.wantedBy == [ "multi-user.target" ];
            # Only what reading root-only files takes: docs/decisions/0038.
            "the helper is a oneshot with only CAP_DAC_READ_SEARCH" =
              let
                sc = evaluated.config.systemd.services.grafana-secret-restart.serviceConfig;
              in
              sc.Type == "oneshot" && sc.CapabilityBoundingSet == [ "CAP_DAC_READ_SEARCH" ];
            "a timer runs the helper" =
              evaluated.config.systemd.timers.grafana-secret-restart.wantedBy == [ "timers.target" ];
          };
          failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "grafana.readTokenFile handling broken: ${builtins.toJSON failed}"
      );

  # The helper compares the unit's credential copy with the source file, so its
  # spec has the raw path and the credential's name.
  grafana-restart-helper-compares-the-read-token =
    testLib.mkSecretSpecCheck "grafana-restart-spec"
      (evalWith {
        imports = [ grafanaTokenWiring ];
        services.victoriaStack = {
          metrics.enable = true;
          grafana.enable = true;
        };
      }).config.systemd.services.grafana-secret-restart.serviceConfig
      [ "grafana.service grafana-read-token ${grafanaReadTokenFile}" ];

  # LoadCredential= and PathChanged= expand systemd specifiers, so a `%` in the
  # operator's path must be doubled to arrive literally; a plain path (a `:`
  # included, only the first one splits ID:PATH) renders unchanged.
  grafana-read-token-file-path-escapes-specifiers =
    pkgs.runCommand "grafana-read-token-file-path-escapes-specifiers" { }
      (
        let
          evalFor =
            path:
            (evalWith {
              imports = [ grafanaTokenWiring ];
              services.victoriaStack = {
                metrics.enable = true;
                grafana = {
                  enable = true;
                  readTokenFile = lib.mkForce path;
                };
              };
            }).config;
          percent = evalFor "/run/s/token %h";
          plain = evalFor "/run/s/token:1";
          lc = c: c.systemd.services.grafana.serviceConfig.LoadCredential;
          watch = c: c.systemd.paths.grafana-read-token-watch.pathConfig.PathChanged;
          checks = {
            "LoadCredential escapes the path" = lc percent == [ "grafana-read-token:/run/s/token %%h" ];
            "the watcher escapes the path" = watch percent == "/run/s/token %%h";
            "a plain path renders unchanged, colon included" =
              lc plain == [ "grafana-read-token:/run/s/token:1" ] && watch plain == "/run/s/token:1";
          };
          failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "grafana.readTokenFile path escaping broken: ${builtins.toJSON failed}"
      );

  # Runtime counterpart: Grafana must start with the credential read from a path
  # containing `%H`, and its datasource read through vmauth must work.
  read-token-file-with-a-percent-in-the-path-loads-and-rotates = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-percent-path";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
      ];
      # `%%` is tmpfiles' own escape for a literal `%`.
      systemd.tmpfiles.rules = [
        "d /var/lib/pct 0700 root root -"
        "f /var/lib/pct/token%%H 0600 root root - percent-token-one"
        "f /var/lib/pct/vmauth-read.yaml 0600 root root - tokens:\\n  - token: percent-token-one\\n"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        grafana = {
          enable = true;
          readTokenFile = "/var/lib/pct/token%H";
        };
        vmauth.readTokensFile = "/var/lib/pct/vmauth-read.yaml";
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(3000)
      machine.wait_for_unit("grafana-read-token-watch.path")
      machine.wait_until_succeeds(
          "systemctl show -p SubState --value grafana-read-token-watch.path | grep -x waiting > /dev/null", timeout=120
      )

      admin = "-u admin:admin"  # gitleaks:allow
      proxy = "http://127.0.0.1:3000/api/datasources/proxy/uid/victoriametrics-ds/api/v1/labels"
      machine.wait_until_succeeds(
          f"test \"$(curl -s -o /dev/null -w '%{{http_code}}' {admin} '{proxy}')\" = 200", timeout=180
      )

      # The watcher must see the real file: replacing it restarts Grafana.
      was = machine.succeed("systemctl show -p InvocationID --value grafana.service").strip()
      machine.succeed("printf %s percent-token-two > '/var/lib/pct/token%H'")
      machine.wait_until_succeeds(
          f"test \"$(systemctl show -p InvocationID --value grafana.service)\" != {was}", timeout=180
      )
      wait_active(machine, "grafana.service")
      header = machine.succeed("cat /run/grafana/vmauth-authorization")
      assert header == "Bearer percent-token-two", header
    '';
  };

  # Without readTokenFile (the assertion reports it) nothing token-related may
  # be rendered: interpolating the null path would be an evaluation error, and
  # a watcher on no file is meaningless. The attributes are forced on purpose.
  no-token-file-renders-no-token-plumbing =
    pkgs.runCommand "grafana-no-token-file-renders-no-token-plumbing" { }
      (
        let
          evaluated = evalWith {
            services.grafana.enable = true;
            services.victoriaStack = {
              metrics.enable = true;
              grafana.enable = true;
            };
          };
          inherit (evaluated.config.systemd) services paths;
          sc = services.grafana.serviceConfig;
          checks = {
            "no credential" = !(lib.any (lib.hasPrefix "grafana-read-token") (sc.LoadCredential or [ ]));
            "no header-file step" =
              !(lib.any (lib.hasInfix "grafana-vmauth-auth-header") (map toString (sc.ExecStartPre or [ ])));
            "no restart helper" = !(services ? grafana-secret-restart);
            "no path unit" = !(paths ? grafana-read-token-watch);
          };
          failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "token plumbing rendered without a token file: ${builtins.toJSON failed}"
      );

  # The path unit only re-arms once the restart helper has finished, so a helper
  # that waits for Grafana to come back loses a token file replaced meanwhile
  # (the helper is --no-block). Grafana is held in a slow start AFTER the unit
  # has read the token; the file is replaced a second time during it, and the
  # last file must be the one Grafana ends up sending.
  token-file-replaced-during-a-restart-is-not-lost = pkgs.testers.nixosTest {
    name = "victoria-stack-grafana-token-replaced-during-restart";

    containers.machine = {
      imports = [
        module
        testLib.testStartupTimeouts
        grafanaConsumerConfig
        grafanaTokenWiring
      ];
      systemd.tmpfiles.rules = [
        "d /var/lib/rotation 0700 root root -"
        "f /var/lib/rotation/grafana-token 0600 root root - token-generation-one"
      ];
      # After the header is built from the token, so a token replaced during the
      # sleep is only picked up by another restart.
      systemd.services.grafana.serviceConfig.ExecStartPre = lib.mkAfter [
        "${pkgs.coreutils}/bin/sleep 8"
      ];
      services.victoriaStack = {
        metrics.enable = true;
        grafana = {
          enable = true;
          readTokenFile = lib.mkForce "/var/lib/rotation/grafana-token";
        };
      };
    };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      wait_active(machine, "grafana.service")
      machine.wait_for_unit("grafana-read-token-watch.path")

      def header():
          return machine.succeed("cat /run/grafana/vmauth-authorization")

      assert header() == "Bearer token-generation-one", header()

      machine.succeed("printf token-generation-two > /var/lib/rotation/grafana-token")
      # The restart has read the new token and is held in its slow start.
      machine.wait_until_succeeds(
          "test \"$(cat /run/grafana/vmauth-authorization)\" = 'Bearer token-generation-two'", timeout=60
      )
      machine.succeed("systemctl show -p ActiveState --value grafana.service | grep -x activating > /dev/null")
      machine.succeed("printf token-generation-three > /var/lib/rotation/grafana-token")

      # The last file written is the one Grafana must end up sending.
      machine.wait_until_succeeds(
          "test \"$(cat /run/grafana/vmauth-authorization)\" = 'Bearer token-generation-three'",
          timeout=180,
      )
      wait_active(machine, "grafana.service")
      assert header() == "Bearer token-generation-three", header()
    '';
  };

  # The whole provisioning document the module hands to Grafana, spelled out: a
  # datasource's type, uid, URL, default flag, access mode, editability and the
  # delete-then-recreate list are all things Grafana only reveals at runtime, so
  # a changed value is otherwise invisible until a deployment misbehaves.
  datasource-provisioning-document-is-exactly-this =
    pkgs.runCommand "grafana-datasource-provisioning-document" { }
      (
        let
          evaluated = evalWith {
            imports = [ grafanaTokenWiring ];
            services.grafana.enable = true;
            services.victoriaStack = {
              metrics.enable = true;
              logs.enable = true;
              traces.enable = true;
              grafana.enable = true;
            };
          };
          authorized = {
            access = "proxy";
            editable = false;
            jsonData.httpHeaderName1 = "Authorization";
            secureJsonData.httpHeaderValue1 = "$__file{/run/grafana/vmauth-authorization}";
          };
          expected = {
            apiVersion = 1;
            prune = true;
            datasources = [
              (
                {
                  name = "VictoriaMetrics";
                  type = "victoriametrics-metrics-datasource";
                  uid = "victoriametrics-ds";
                  url = "http://127.0.0.1:4204/metrics";
                  isDefault = true;
                }
                // authorized
              )
              (
                {
                  name = "VictoriaLogs";
                  type = "victoriametrics-logs-datasource";
                  uid = "victorialogs-ds";
                  url = "http://127.0.0.1:4204/logs";
                  isDefault = false;
                }
                // authorized
              )
              (
                {
                  name = "VictoriaTraces";
                  type = "jaeger";
                  uid = "victoriatraces-ds";
                  url = "http://127.0.0.1:4204/traces/select/jaeger";
                  isDefault = false;
                }
                // authorized
              )
            ];
            deleteDatasources = [
              {
                name = "VictoriaMetrics";
                orgId = 1;
              }
              {
                name = "VictoriaLogs";
                orgId = 1;
              }
              {
                name = "VictoriaTraces";
                orgId = 1;
              }
            ];
          };
          got = evaluated.config.services.grafana.provision.datasources.settings;
        in
        if got == expected then
          "echo OK > $out"
        else
          throw "the provisioning document changed.\nexpected: ${builtins.toJSON expected}\ngot:      ${builtins.toJSON got}"
      );

  # The datasource plugins come in with the backends that need them: a missing
  # plugin makes Grafana reject its own provisioning file at start (VictoriaMetrics,
  # VictoriaLogs) or answer 404 "Unable to find datasource plugin" (traces on
  # Grafana 13.2+, where the "jaeger" type is no longer built in). The Grafana
  # version is pinned per case so both sides of the 13.2 boundary are covered
  # whatever nixpkgs ships.
  datasource-plugins-follow-the-enabled-backends =
    pkgs.runCommand "grafana-datasource-plugins-follow-the-enabled-backends" { }
      (
        let
          # nixpkgs from before 13.2 has no grafanaPlugins.jaeger; stand it in so
          # the 13.2 cases evaluate on every nixpkgs the suite runs against.
          pkgsWithJaeger = pkgs.extend (
            _: prev: {
              grafanaPlugins = prev.grafanaPlugins // {
                jaeger =
                  prev.grafanaPlugins.jaeger or (prev.grafanaPlugins.victoriametrics-logs-datasource.overrideAttrs
                    (_: {
                      pname = "jaeger";
                    })
                  );
              };
            }
          );
          pluginsFor =
            grafanaVersion: backends:
            map (p: p.pname or p.name) (
              lib.defaultTo [ ] (
                (testLib.mkEvalWith [ module ] {
                  nixpkgs.pkgs = lib.mkForce pkgsWithJaeger;
                  imports = [ grafanaTokenWiring ];
                  services.grafana.enable = true;
                  # Only .version is read, the package is never built.
                  services.grafana.package = pkgs.grafana.overrideAttrs (_: {
                    version = grafanaVersion;
                    __intentionallyOverridingVersion = true;
                  });
                  services.victoriaStack = backends // {
                    grafana.enable = true;
                  };
                }).config.services.grafana.declarativePlugins
              )
            );
          all = {
            metrics.enable = true;
            logs.enable = true;
            traces.enable = true;
          };
          checks = {
            "metrics: the metrics plugin only" =
              pluginsFor "13.1.6" { metrics.enable = true; } == [ "victoriametrics-metrics-datasource" ];
            "logs: the logs plugin only" =
              pluginsFor "13.1.6" { logs.enable = true; } == [ "victoriametrics-logs-datasource" ];
            "traces on 13.1: none, the jaeger type is built in" =
              pluginsFor "13.1.6" { traces.enable = true; } == [ ];
            "traces on 13.2: the jaeger plugin" = pluginsFor "13.2.3" { traces.enable = true; } == [ "jaeger" ];
            "traces on 14.0: the jaeger plugin" = pluginsFor "14.0.0" { traces.enable = true; } == [ "jaeger" ];
            "metrics on 13.2: no jaeger without traces" =
              pluginsFor "13.2.3" { metrics.enable = true; } == [ "victoriametrics-metrics-datasource" ];
            "all on 13.1: metrics then logs" =
              pluginsFor "13.1.6" all == [
                "victoriametrics-metrics-datasource"
                "victoriametrics-logs-datasource"
              ];
            "all on 13.2: metrics, logs, then jaeger" =
              pluginsFor "13.2.3" all == [
                "victoriametrics-metrics-datasource"
                "victoriametrics-logs-datasource"
                "jaeger"
              ];
          };
          failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
        in
        if failed == [ ] then
          "echo OK > $out"
        else
          throw "datasource plugins wrong for: ${builtins.toJSON failed}"
      );

  # ADR 0020's documented workaround for tweaking one auto-provisioned
  # datasource: mkForce the whole list, rebuilt from what the module itself
  # provisions (copy its output, change one entry, add one). The module's own
  # list is the reference, so a hand-copied literal cannot drift from it.
  mkforce-reconstruct-workaround-yields-the-builtin-three-plus-one =
    pkgs.runCommand "grafana-mkforce-reconstruct-workaround" { }
      (
        let
          extra = {
            name = "Extra";
            type = "prometheus";
            uid = "extra-ds";
            url = "http://127.0.0.1:9090";
            isDefault = false;
            access = "proxy";
            editable = false;
          };
          datasourcesOf =
            extraModule:
            (evalWith {
              imports = [
                grafanaTokenWiring
                extraModule
              ];
              services.grafana.enable = true;
              services.victoriaStack = {
                metrics.enable = true;
                logs.enable = true;
                traces.enable = true;
                grafana.enable = true;
              };
            }).config.services.grafana.provision.datasources.settings.datasources;
          untouched = datasourcesOf { };
          # The operator's tweak: repoint the logs datasource, keep the rest.
          tweak =
            d: if d.uid == "victorialogs-ds" then d // { url = "http://logs.example.invalid:9428"; } else d;
          forced = datasourcesOf {
            services.grafana.provision.datasources.settings.datasources = lib.mkForce (
              map tweak untouched ++ [ extra ]
            );
          };
          expected = map tweak untouched ++ [ extra ];
          present = map (lib.filterAttrs (_: v: v != null));
        in
        # nixpkgs adds null jsonData/secureJsonData to entries that lack them.
        if
          builtins.length untouched == 3
          && present forced == present expected
          && present forced != present (untouched ++ [ extra ])
        then
          "echo OK > $out"
        else
          throw "mkForce workaround broken: untouched=${toString (builtins.length untouched)} forced=${builtins.toJSON forced}"
      );
}
