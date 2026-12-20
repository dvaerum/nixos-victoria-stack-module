{ pkgs, nixosModule }:

# Secret rotation the way sops-nix does it (docs/decisions/0038): every switch
# writes the secrets into a NEW generation directory and swaps a symlink, so the
# file behind the configured path is never edited in place, so inotify on it
# is not a reliable signal. tests/grafana.nix and friends rotate in place
# (`printf > file`), which is the one case a path unit does see.
let
  inherit (pkgs) lib;
  stackModule = nixosModule.nixosModules.victoriaStack;
  collectorModule = nixosModule.nixosModules.victoriaCollector;
  testLib = import ./lib.nix { inherit pkgs nixosModule; };

  # Throwaway fixtures, never real secrets (gitleaks:allow on every token).
  secretsJson = gen: tokens: pkgs.writeText "secret-rotation-${gen}.json" (builtins.toJSON tokens); # gitleaks:allow
  generations = {
    one = secretsJson "one" {
      vmauth-read-tokens = "tokens:\n  - token: rotation-read-one\n"; # gitleaks:allow
      vmauth-write-tokens = "tokens:\n  - token: rotation-write-one\n"; # gitleaks:allow
      grafana-read-token = "rotation-read-one"; # gitleaks:allow
      collector-write-token = "rotation-write-one"; # gitleaks:allow
    };
    two = secretsJson "two" {
      vmauth-read-tokens = "tokens:\n  - token: rotation-read-two\n"; # gitleaks:allow
      vmauth-write-tokens = "tokens:\n  - token: rotation-write-two\n"; # gitleaks:allow
      grafana-read-token = "rotation-read-two"; # gitleaks:allow
      collector-write-token = "rotation-write-two"; # gitleaks:allow
    };
    # Only the read tokens change: the stopped-unit scenario.
    three = secretsJson "three" {
      vmauth-read-tokens = "tokens:\n  - token: rotation-read-three\n"; # gitleaks:allow
      vmauth-write-tokens = "tokens:\n  - token: rotation-write-two\n"; # gitleaks:allow
      grafana-read-token = "rotation-read-two"; # gitleaks:allow
      collector-write-token = "rotation-write-two"; # gitleaks:allow
    };
  };
  certs = {
    one = testLib.mkCert "rotation-one" "IP:127.0.0.1";
    two = testLib.mkCert "rotation-two" "IP:127.0.0.1";
  };

  certsAll = certs // {
    three = certs.two;
  };

  fixtures = pkgs.runCommand "secret-rotation-fixtures" (
    {
      nativeBuildInputs = [
        pkgs.age
        pkgs.sops
        pkgs.jq
      ];
      gens = lib.concatStringsSep " " (lib.attrNames generations);
    }
    // lib.mapAttrs' (g: v: lib.nameValuePair "${g}_json" v) generations
    // lib.mapAttrs' (g: v: lib.nameValuePair "${g}_cert" v) certsAll
  ) (builtins.readFile ./secret-rotation-fixtures.sh);

  secretKeyFixture = pkgs.writeText "grafana-secret-key" "test-fixture-secret-key-not-real";
  secret = name: "/run/secrets/${name}";
in
{
  # How often the helper compares the files (docs/decisions/0038): one option per
  # module tree, because the collector works without the stack. The four timers
  # (vmauth, Grafana, the VictoriaLogs syslog TLS files, the collector's write
  # token) all take it, and the default stays a minute.
  secret-check-interval-reaches-every-timer =
    let
      stackWith =
        interval:
        (testLib.evalWith {
          services.victoriaStack = {
            metrics.enable = true;
            logs = {
              enable = true;
              syslog.tls = {
                enable = true;
                ipAddress = "127.0.0.1";
                certFile = "/run/s/cert";
                keyFile = "/run/s/key";
              };
            };
            grafana = {
              enable = true;
              readTokenFile = "${testLib.grafanaReadTokenFile}";
            };
            vmauth = {
              adminPasswordFile = "/run/s/admin";
              readTokensFile = "${testLib.vmauthReadTokensWithGrafana}";
            };
          }
          // lib.optionalAttrs (interval != null) { secretCheckInterval = interval; };
          services.grafana.enable = true;
        }).config;
      collectorWith =
        interval:
        (testLib.evalWithCollector {
          services.victoriaCollector = {
            metrics.enable = true;
            writeEndpoint = "http://127.0.0.1:4204";
            writeTokenFile = "/run/s/write";
            hostType = "server";
          }
          // lib.optionalAttrs (interval != null) { secretCheckInterval = interval; };
        }).config;
      every = c: names: map (n: c.systemd.timers.${n}.timerConfig.OnUnitInactiveSec) names;
      stackTimers = [
        "vmauth-secret-restart"
        "grafana-secret-restart"
        "victorialogs-secret-restart"
      ];
      collectorTimers = [ "victoria-collector-write-token-restart" ];
      rejects =
        module:
        !(builtins.tryEval (
          builtins.deepSeq (testLib.evalWith module).config.systemd.timers.vmauth-secret-restart.timerConfig
            [ ]
        )).success;
      stackModule' = v: {
        services.victoriaStack = {
          metrics.enable = true;
          vmauth.adminPasswordFile = "/run/s/admin";
          secretCheckInterval = v;
        };
      };
      checks = {
        "default: a minute on every stack timer" =
          every (stackWith null) stackTimers == [
            "1m"
            "1m"
            "1m"
          ];
        "default: a minute on the collector's timer" =
          every (collectorWith null) collectorTimers == [ "1m" ];
        "a stack value reaches vmauth, Grafana and VictoriaLogs" =
          every (stackWith "10m") stackTimers == [
            "10m"
            "10m"
            "10m"
          ];
        "a collector value reaches its timer" = every (collectorWith "1h") collectorTimers == [ "1h" ];
        "the boot check stays at a minute whatever the interval" =
          (stackWith "1h").systemd.timers.vmauth-secret-restart.timerConfig.OnBootSec == "1min";
        "zero is rejected" = rejects (stackModule' "0s");
        "a word is rejected" = rejects (stackModule' "often");
        "a plain number is rejected" = rejects (stackModule' "60");
      };
      failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
    in
    pkgs.runCommand "secret-check-interval" { } (
      if failed == [ ] then
        "echo OK > $out"
      else
        throw "secretCheckInterval broken: ${builtins.toJSON failed}"
    );

  # A multi-file update (a certificate, then its key) must not restart the unit
  # on the first file: the unit would start with the new certificate and the old
  # key, a pair it can only refuse. The helper waits for the files to stop
  # changing, so the one restart sees both. Runs the shared helper itself through
  # the real path unit, with a consumer that logs the pair it was started with.
  rotation-settles-a-two-file-update = pkgs.testers.nixosTest {
    name = "victoria-stack-secret-rotation-settles-a-pair";

    containers.machine =
      { config, ... }:
      let
        restart = import "${nixosModule}/nixosModule/secret-restart.nix" { inherit lib pkgs config; };
        units = restart.mkUnits {
          name = "pair-restart";
          checkInterval = "1m";
          description = "Restart the pair consumer after its files changed";
          credentials = [
            {
              unit = "pair-consumer.service";
              id = "cert";
              path = "/var/lib/pair/cert";
            }
            {
              unit = "pair-consumer.service";
              id = "key";
              path = "/var/lib/pair/key";
            }
          ];
          pathUnits.pair-files = {
            description = "Watch the pair's files";
            files = [
              "/var/lib/pair/cert"
              "/var/lib/pair/key"
            ];
          };
        };
      in
      {
        systemd.tmpfiles.rules = [
          "d /var/lib/pair 0755 root root -"
          "f /var/lib/pair/cert 0644 root root - one"
          "f /var/lib/pair/key 0644 root root - one"
        ];
        systemd.services.pair-consumer = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            LoadCredential = [
              "cert:/var/lib/pair/cert"
              "key:/var/lib/pair/key"
            ];
            ExecStart = pkgs.writeShellScript "pair-consumer" ''
              echo "started with cert=$(cat "$CREDENTIALS_DIRECTORY/cert") key=$(cat "$CREDENTIALS_DIRECTORY/key")"
              exec ${pkgs.coreutils}/bin/sleep infinity
            '';
          };
        };
        systemd.services.pair-restart = units.service;
        systemd.timers.pair-restart = units.timer;
        systemd.paths = units.paths;
      };

    testScript = ''
      start_all()
      machine.wait_for_unit("pair-consumer.service")
      machine.wait_for_unit("pair-files.path")

      # The certificate lands, and the key a second later: the two halves of one update.
      machine.succeed("printf two > /var/lib/pair/cert; sleep 1; printf two > /var/lib/pair/key")
      machine.wait_until_succeeds(
          "journalctl -u pair-consumer --no-pager -o cat | grep 'cert=two key=two' > /dev/null",
          timeout=90,
      )
      # Room for a second, late restart to show itself.
      machine.sleep(10)

      starts = machine.succeed("journalctl -u pair-consumer --no-pager -o cat | grep '^started with'")
      assert "cert=two key=one" not in starts, "a start saw the new certificate with the old key:\n" + starts
      assert starts.count("started with") == 2, "expected the first start and one restart:\n" + starts
    '';
  };

  rotation-by-symlink-swap-restarts-every-consumer = pkgs.testers.nixosTest {
    name = "victoria-stack-secret-rotation-sops";

    # A full VM: sops-nix mounts a ramfs for its generation directories.
    nodes.machine =
      { config, ... }:
      {
        imports = [
          nixosModule.inputs.sops-nix.nixosModules.sops
          stackModule
          collectorModule
          testLib.testStartupTimeouts
        ];
        virtualisation.memorySize = 3072;
        environment.systemPackages = [ pkgs.openssl ];

        sops = {
          # sops-nix refuses a key in the store: /etc is as early as this can be.
          age.keyFile = "/etc/sops-test/age-key.txt";
          defaultSopsFormat = "json";
          defaultSopsFile = "${fixtures}/one.json";
          secrets = lib.genAttrs [
            "vmauth-read-tokens"
            "vmauth-write-tokens"
            "grafana-read-token"
            "collector-write-token"
            "syslog-cert"
            "syslog-key"
          ] (_: { });
        };

        environment.etc."sops-test/age-key.txt".source = "${fixtures}/age-key.txt";
        system.activationScripts.setupSecrets.deps = [ "etc" ];

        specialisation = {
          rotated.configuration.sops.defaultSopsFile = lib.mkForce "${fixtures}/two.json";
          rotated-again.configuration.sops.defaultSopsFile = lib.mkForce "${fixtures}/three.json";
        };

        services.grafana = {
          enable = true;
          settings.security.secret_key = "$__file{${secretKeyFixture}}";
        };
        services.victoriaStack = {
          metrics.enable = true;
          logs = {
            enable = true;
            syslog.tls = {
              enable = true;
              ipAddress = "127.0.0.1";
              port = 6514;
              certFile = secret "syslog-cert";
              keyFile = secret "syslog-key";
            };
          };
          grafana = {
            enable = true;
            readTokenFile = secret "grafana-read-token";
          };
          vmauth = {
            readTokensFile = secret "vmauth-read-tokens";
            writeTokensFile = secret "vmauth-write-tokens";
          };
        };
        services.victoriaCollector = {
          metrics.enable = true;
          logs.enable = true;
          hostType = "server";
          writeEndpoint = "http://127.0.0.1:4204";
          writeTokenFile = secret "collector-write-token";
        };
      };

    testScript = ''
      ${testLib.waitActivePython}
      start_all()
      for unit in ["vmauth", "grafana", "victorialogs", "alloy", "systemd-journal-upload"]:
          wait_active(machine, f"{unit}.service")
      machine.wait_for_open_port(4204)
      machine.wait_for_open_port(3000)
      machine.wait_for_open_port(6514)

      def read_status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' "
              f"-H 'Authorization: Bearer {token}' "
              "'http://127.0.0.1:4204/metrics/api/v1/query?query=up'"
          ).strip()

      def write_status(token):
          return machine.succeed(
              "curl -s -o /dev/null -w '%{http_code}' -X POST "
              f"-H 'Authorization: Bearer {token}' "
              "-H 'Content-Type: application/x-protobuf' --data-binary @/dev/null "
              "'http://127.0.0.1:4204/opentelemetry/v1/metrics'"
          ).strip()

      def served_cert():
          return machine.succeed(
              "echo | openssl s_client -connect 127.0.0.1:6514 2>/dev/null "
              "| openssl x509 -noout -subject"
          )

      def invocation(unit):
          return machine.succeed(f"systemctl show -p InvocationID --value {unit}").strip()

      def eventually(what, cmd, timeout=240):
          # No manual step between the switch and this: the module must act alone.
          try:
              machine.wait_until_succeeds(cmd, timeout=timeout)
          except Exception:
              _, state = machine.execute(
                  "set +e; readlink -f /run/secrets/vmauth-read-tokens; "
                  "systemctl list-timers --all --no-pager; "
                  "journalctl -u 'vmauth-secret-*' --no-pager -n 20; "
                  "cmp /run/secrets/vmauth-read-tokens /run/credentials/vmauth.service/read-tokens"
              )
              raise AssertionError(
                  f"{what} did not happen on its own within {timeout}s after the secrets "
                  "were rotated; state: " + state
                  + f" read(old)={read_status('rotation-read-one')}"
                  + f" read(new)={read_status('rotation-read-two')}"
                  + f" write(old)={write_status('rotation-write-one')}"
                  + f" write(new)={write_status('rotation-write-two')}"
              )

      # Generation one is live.
      assert read_status("rotation-read-one") == "200"
      assert read_status("rotation-read-two") == "401"
      assert write_status("rotation-write-one") != "401"
      assert write_status("rotation-write-two") == "401"
      assert "rotation-one" in served_cert()
      machine.succeed("readlink /run/secrets | grep -F /run/secrets.d/")
      generation_before = machine.succeed("readlink /run/secrets").strip()

      # Systemd's inotify watch on the old file does not see a symlink swap (the
      # reproduction with a plain path unit), and with real sops-nix it fires only
      # now and then (on pruning the old generation, possibly before the new one
      # is in place). Stop the path units so this run depends on nothing but the
      # content check; the stopped-unit scenario below keeps them.
      machine.succeed(
          "systemctl stop 'vmauth-secret-watch-*.path' 'victorialogs-secret-watch-*.path' "
          "grafana-read-token-watch.path victoria-collector-write-token-watch.path"
      )

      # Rotate as sops-nix does: switching to a configuration whose encrypted
      # secrets file differs makes its activation write a new generation
      # directory and swap the symlink. Nothing else changes.
      machine.succeed("/run/booted-system/specialisation/rotated/bin/switch-to-configuration test")
      generation_after = machine.succeed("readlink /run/secrets").strip()
      assert generation_after != generation_before, "sops-nix did not write a new generation"
      machine.succeed("grep -qx 'rotation-read-two' /run/secrets/grafana-read-token")

      # vmauth: read and write tokens.
      eventually("vmauth taking the new read token", "test \"$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer rotation-read-two' 'http://127.0.0.1:4204/metrics/api/v1/query?query=up')\" = 200")  # gitleaks:allow
      assert read_status("rotation-read-one") == "401", "the old read token is still accepted"
      eventually("vmauth refusing the old write token", "test \"$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer rotation-write-one' --data-binary @/dev/null 'http://127.0.0.1:4204/opentelemetry/v1/metrics')\" = 401")  # gitleaks:allow
      assert write_status("rotation-write-two") != "401"

      # Grafana sends the new token to vmauth.
      eventually("Grafana sending the new token", "grep -qx 'Bearer rotation-read-two' /run/grafana/vmauth-authorization")
      eventually(
          "Grafana reaching vmauth with the new token",
          "test \"$(curl -s -o /dev/null -w '%{http_code}' -u admin:admin "  # gitleaks:allow
          "'http://127.0.0.1:3000/api/datasources/proxy/uid/victoriametrics-ds/api/v1/labels')\" = 200",
      )

      # victorialogs' syslog TLS files.
      eventually("victorialogs serving the new certificate", "echo | openssl s_client -connect 127.0.0.1:6514 2>/dev/null | openssl x509 -noout -subject | grep -F rotation-two")

      # The collector's write token, in both consumers.
      eventually("alloy holding the new write token", "grep -qx rotation-write-two /run/credentials/alloy.service/write-token")
      eventually("the journal uploader holding the new write token", "grep -F rotation-write-two /run/systemd/journal-upload.conf.d/50-write-token.conf")

      # A unit stopped on purpose stays stopped (try-restart semantics). Only the
      # activation runs (a switch would start vmauth again itself), so the helper
      # is what decides; it runs twice after the rotation (a path event may be
      # one, the timer is the other) before the unit is looked at.
      # alloy and the uploader want vmauth and restart on their own: stop them first.
      machine.succeed("systemctl stop alloy.service systemd-journal-upload.service vmauth.service")
      seen = [invocation("vmauth-secret-restart.service")]
      machine.succeed("/run/booted-system/specialisation/rotated-again/activate")
      for _ in range(2):
          eventually(
              "the restart helper running again",
              f"test \"$(systemctl show -p InvocationID --value vmauth-secret-restart.service)\" != {seen[-1]}",
          )
          seen.append(invocation("vmauth-secret-restart.service"))
      machine.wait_until_succeeds("systemctl show -p ActiveState --value vmauth-secret-restart.service | grep -x inactive > /dev/null")
      machine.require_unit_state("vmauth.service", "inactive")
      machine.succeed("systemctl start vmauth.service")
      wait_active(machine, "vmauth.service")
      machine.wait_for_open_port(4204)
      assert read_status("rotation-read-three") == "200"
      assert read_status("rotation-read-two") == "401"
    '';
  };
}
