{ lib, ... }:

let
  inherit (lib)
    mkOption
    mkEnableOption
    types
    ;

  # The binaries' own duration grammar: a number with one optional unit (s, h,
  # d, w, M, y; a bare number is months), or several s/h/d/w parts. A
  # lower-case `m` (minutes) is refused by them, "30days" dies at start.
  # Shared by -retentionPeriod and -snapshotsMaxAge, which parse alike. At most
  # 10 integer digits (3216758399s is the largest the binaries take, in seconds)
  # and 9 fraction digits keep the module's own number conversion from
  # overflowing and aborting the whole evaluation.
  durationRegex =
    let
      n = "[0-9]{1,10}(\\.[0-9]{1,9})?";
    in
    "${n}[shdwMy]?|(${n}[shdw])+";

  startupTimeout = import ./startup-timeout.nix { inherit lib; };

  # The one place the restart-on-replacement rule and its watched-file list are
  # written; interpolated into every option that names a watched secret file
  # (the list mirrors `watchedSecrets` in vmauth.nix).
  secretReplacementNote = ''
    Writing this file, or renaming a new file over it, restarts vmauth automatically,
    since vmauth reads its secret files only at start; the same holds for
    `writeTokensFile`, `readTokensFile`, `adminPasswordFile`, `https.certFile`, `https.keyFile`, `backendTls.certFile`,
    `backendTls.keyFile` and `backendTls.caFile` (unless it is a Nix store
    path). A secrets manager that instead swaps a symlinked directory
    (sops-nix) does not trigger that watch, so it must restart vmauth itself:
    with sops-nix, list `vmauth.service` in the secret's `restartUnits`. A file
    that is invalid after the replacement makes vmauth fail at start with the
    validation message (it fails closed).
  '';

  # Not lib.mkPackageOption: it resolves its default from `pkgs.<name>`, which
  # is wrong for the MCP packages (this flake's own packages/*, not nixpkgs).
  # Every package option is instead a plain `types.package` with no literal
  # default; the default is set with `lib.mkDefault` where `pkgs` is in scope
  # (storage-common.nix, mcp.nix, vmauth.nix).
  mkPackageOption' =
    description:
    mkOption {
      type = types.package;
      inherit description;
    };

  # The two options of every single-address listener: a bare address and a port,
  # never one `host:port` string (docs/decisions/0041). `subject` is what
  # listens; `extra` is appended to the address option's text.
  mkBindOptions =
    {
      subject,
      defaultPort,
      defaultIp ? "127.0.0.1",
      extra ? "",
    }:
    {
      ipAddress = mkOption {
        type = types.str;
        default = defaultIp;
        example = "192.0.2.23";
        description = ''
          Address ${subject} binds: a bare address, not `host:port` (the port is
          `port`). `0.0.0.0` listens on every IPv4 interface, `::` on every IPv6 one.
          An IPv6 address is bracketed automatically and the unit is started with
          `-enableTCP6`, which the binary needs to bind IPv6 at all (an
          operator-supplied `-enableTCP6` in `extraFlags` is not repeated).
        ''
        + extra;
      };

      port = mkOption {
        type = types.ints.between 1 65535;
        default = defaultPort;
        description = "Port ${subject} binds.";
      };
    };

  # Same two options on all 4 services whose binary has the -pushmetrics.*
  # flags (metrics, logs, traces, vmauth) -- see self-monitoring.nix.
  mkSelfMonitoringOptions = pusher: {
    enable = mkOption {
      type = types.bool;
      # The real default is set with mkDefault in assertions.nix (like
      # vmauth.enable): on whenever the metrics database is enabled.
      default = false;
      defaultText = lib.literalExpression "config.services.victoriaStack.metrics.enable";
      description = ''
        Whether ${pusher} pushes its own `/metrics` page into the local
        VictoriaMetrics instance. The push goes straight to vminsert's address
        (`metrics.insert.ipAddress` and `.port`, tenant 0), not through vmauth.

        - On by default whenever `services.victoriaStack.metrics.enable` is
          true (there is then a database to push into).
        - Off by default when the metrics database is not enabled on this
          host, so logs-only or traces-only setups need no change.
        - Set it to `false` to opt a service out. Setting it to `true`
          without `metrics.enable` is an error: there is nothing to push to.
      '';
    };

    interval = mkOption {
      type = types.strMatching "([0-9]+(ms|s|m|h))+";
      default = "30s";
      description = ''
        How often ${pusher} pushes its own metrics (`-pushmetrics.interval`).
        Only used when `selfMonitoring.enable` is true. The series carry a
        `job` label naming the service, so the services stay apart, and an
        `instance` label with the host name (`networking.hostName`), which the
        upstream VictoriaMetrics dashboards select on.
      '';
    };
  };

  syslogSecretReplacementNote = ''
    Writing this file, or renaming a new file over it, restarts VictoriaLogs automatically,
    since the unit reads a copy made at start. A secrets manager that instead
    swaps a symlinked directory (sops-nix) does not trigger that watch, so it
    must restart `victorialogs.service` itself: with sops-nix, list it in the
    secret's `restartUnits`.
  '';

  # The TLS files of a syslog listener: the `tls` slot and every `tls` entry of
  # `listeners`.
  mkSyslogTlsFiles =
    { subject, required }:
    {
      certFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (plain string; see `vmauth.writeTokensFile`) to the PEM
          certificate chain of ${subject}. Set together with `keyFile`;
          ${required}. Staged through systemd
          `LoadCredential=`, so it never enters the Nix store and the unit's
          dynamic user needs no access to the file.

          TLS only encrypts: VictoriaLogs has no client-certificate option for
          syslog, so a client with no certificate is accepted, and the
          minimum version is TLS 1.3 (`-syslog.tlsMinVersion=TLS12` in
          `extraFlags` allows older devices).

          ${syslogSecretReplacementNote}
        '';
      };

      keyFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (plain string) to the PEM private key matching `certFile`.

          ${syslogSecretReplacementNote}
        '';
      };
    };

  grafanaSecretReplacementNote = ''
    Writing this file, or renaming a new file over it, restarts Grafana automatically,
    since Grafana reads the token only at start. A secrets manager that instead
    swaps a symlinked directory (sops-nix) does not trigger that watch, so it
    must restart `grafana.service` itself: with sops-nix, list it in the
    secret's `restartUnits`.
  '';

  doorOpenFirewallDescription = kind: ''
    Whether to open this door's port in the NixOS firewall
    (`networking.firewall.allowedTCPPorts`) for every interface. Off by
    default: the module opens nothing unless asked. The door serves every
    client holding a valid token, so open it only where that is intended, or
    restrict it with your own firewall rules instead. It does not change the
    address the ${kind} listener binds; the data listener
    (`ipAddress` and `port`) and the pages listener (`pages`) are never
    opened.
  '';

  # The options of one syslog listener (docs/decisions/0031, 0036). The slots
  # and the entries of `listeners` differ only in how the transport is chosen
  # (`proto` null: by the listener's own `transport` option) and in the
  # default port; the notes below are shared so every listener says the same
  # thing about exposure.
  mkSyslogSlot =
    {
      proto,
      defaultPort,
      encrypted ? false,
    }:
    let
      perListener = proto == null;
    in
    lib.optionalAttrs (!perListener) {
      enable = mkEnableOption "the ${proto} syslog listener of VictoriaLogs";
    }
    // {

      ipAddress = mkOption {
        type = types.nullOr (types.coercedTo types.str lib.singleton (types.nonEmptyListOf types.str));
        default = null;
        example = [
          "192.0.2.10"
          "192.0.2.11"
        ];
        description = ''
          Address, or list of addresses, the listener binds; each address is a
          listener of its own on `port`, with the same settings otherwise (fields,
          tenant, certificate). Required${
            lib.optionalString (!perListener) " once the slot is enabled"
          }, with no
          default so that nothing opens by accident. `0.0.0.0` or `::` accept
          syslog from every network the host is on. An IPv6 address (contains
          `:`) is bracketed automatically and the unit is started with
          `-enableTCP6`.

          VictoriaLogs' syslog ingestion has NO authentication: anyone who can
          reach the port can write log lines, claim any hostname or program name,
          and create new streams (each distinct hostname/app_name/proc_id
          combination is one). Bind a specific address and restrict who can
          reach the port with a firewall. Evaluation warns about a listener on a
          non-loopback address (see `suppressExposureWarning`)${
            if perListener then
              ", which also sends the logs unencrypted unless the transport is `tls`"
            else
              lib.optionalString (!encrypted) ", which also sends the logs unencrypted"
          }.
        '';
      };

      port = mkOption {
        type = types.ints.between 1 65535;
        default = defaultPort;
        description = ''
          Port of the listener. A port below 1024 gives the VictoriaLogs unit
          `CAP_NET_BIND_SERVICE` (and turns off `PrivateUsers`, since a
          capability inside a user namespace does not count for binding); the
          unit keeps its empty capability set otherwise.
        '';
      };

      openFirewall = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to open the listener's port in the NixOS firewall
          (${
            if perListener then
              "`networking.firewall.allowedUDPPorts` for udp, `allowedTCPPorts` for tcp and tls"
            else
              "`networking.firewall.allowed${if proto == "udp" then "UDP" else "TCP"}Ports`"
          }) for every interface. Off by
          default, since the listener has no authentication: open it only where
          every host that can reach the port may write logs, or restrict it with
          your own firewall rules instead. It does not change the address the
          listener binds.
        '';
      };

      extraFields = mkOption {
        type = types.attrsOf types.str;
        default = {
          source = "syslog";
        };
        example = {
          source = "router";
          site = "lab";
        };
        description = ''
          Fields added to every entry received on this listener
          (`-syslog.extraFields.*`). The default labels everything `source=syslog`;
          override `source` or add fields as needed. `{ }` adds nothing.
        '';
      };

      tenant = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "lab";
        description = ''
          Name of the tenant (`services.victoriaStack.tenants.<name>`) every
          entry received on this listener is stored under
          (`-syslog.tenantID.*`). `null` keeps the default tenant 0:0.

          Syslog does not pass through vmauth, so this is the ONLY place the
          tenant of a device's logs is decided: the sender cannot choose it, and
          every device that sends to this listener lands in this tenant. Give
          devices of different tenants their own listener (their own address or
          port; `syslog.listeners` holds as many as needed).
          A name that is not a declared tenant is a build error.
        '';
      };

      suppressExposureWarning = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Silences the evaluation warning that this listener accepts ${
            if encrypted then
              "syslog from any sender"
            else if perListener then
              "unauthenticated syslog (unencrypted unless the transport is `tls`)"
            else
              "unencrypted, unauthenticated syslog"
          } from the network
          (an address other than loopback). Set it once you have confirmed that a
          firewall or a trusted network restricts who can reach the port; same idea
          as `suppressDynamicUserWarning`
          (docs/decisions/0009-dynamicuser-warning-not-assertion.md).
        '';
      };
    };

  # Shared option shape for metrics/logs/traces -- each storage service is an
  # independent systemd unit built directly on the relevant victoria-family
  # binary (see docs/decisions/0001), not a wrapper around nixpkgs' own
  # services.victoriametrics/victorialogs/victoriatraces modules.
  mkStorageServiceOptions =
    {
      name, # "victoriametrics" | "victorialogs" | "victoriatraces"
      defaultPort,
      defaultMcpPort,
      binaryName,
      # Which process an option's text names, where the service is not one
      # binary (the metrics cluster). Every key defaults to `binaryName`, so
      # logs and traces read as before. data: dataDir, retention, snapshots;
      # listen: ipAddress and port; flags: extraFlags; running: "a running <this>"
      # in startupTimeout; each: who pushes in selfMonitoring.
      processNames ? { },
      # Each binary's own default when retentionPeriod is omitted, confirmed
      # per binary via its `-help` (metrics 1 month, logs and traces 7 days;
      # none is unbounded).
      retentionPeriodNullBehavior,
      # -retention.maxDisk* exists on victoria-logs/victoria-traces only
      # (confirmed via each binary's own `-help`); an option for a flag
      # the binary rejects would render a crash-looping unit, so it is
      # not declared on metrics.
      supportsDiskRetention ? false,
      # -syslog.* exists on victoria-logs only.
      supportsSyslog ? false,
      # Text appended to the descriptions that read differently for the metrics
      # cluster (only metrics passes it).
      clusterNote ? { },
      # Replaces the stock package description (metrics: the cluster package).
      packageDescription ? "The ${binaryName} package to use. Defaults to pkgs.${name}.",
      # The extraFlags paragraph about the snapshot-key flag.
      snapshotKeyFlagNote ? ''
        While `snapshots.enable` is true, the flag that makes the snapshot
        endpoint demand a key (`-snapshotAuthKey` on VictoriaMetrics,
        `-partitionManageAuthKey` on VictoriaLogs and VictoriaTraces) is
        rejected at build time too: the snapshot timer sends no key, so it
        would fail every run. Drop the flag, or disable `snapshots.enable` and
        take snapshots yourself.
      '',
    }:
    let
      names = lib.genAttrs [ "data" "listen" "flags" "running" "each" ] (_: binaryName) // processNames;
    in
    {
      enable = mkEnableOption name;

      package = mkPackageOption' packageDescription;

      dataDir = mkOption {
        type = types.path;
        default = /var/lib/${name};
        defaultText = lib.literalExpression "/var/lib/${name}";
        description = ''
          Directory the ${names.data} binary stores its data in
          (`-storageDataPath`). Changing this away from the default
          `/var/lib/${name}` -- e.g. to point at an externally-mounted
          dataset -- requires `dynamicUser = false` (static user); see
          `suppressDynamicUserWarning` and
          docs/decisions/0009-dynamicuser-warning-not-assertion.md for why
          this is a warning, not a hard assertion.

          Only letters, digits and `. _ / -` are allowed (an absolute path
          with no space, `%` or quote); anything else fails the build for
          an enabled service, since the path is written into unit files.
        ''
        + clusterNote.dataDir or "";
      };

      dynamicUser = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether to run ${names.data} under a systemd `DynamicUser`
          (nixpkgs' own default behavior for these binaries) or a static,
          stable system user. `DynamicUser`'s `StateDirectory` handling
          tries to migrate a pre-existing `dataDir` into a private
          DynamicUser-managed copy on every start, which fails outright
          ("Device or resource busy") once `dataDir` is itself an
          externally-managed mount (e.g. a ZFS dataset) -- confirmed on two
          independent real deployments. Set this to `false` whenever
          `dataDir` is not the default `/var/lib/${name}` path.

          Changing this on a host that already holds data strands that data:
          under `DynamicUser` it lives in the root-only
          `/var/lib/private/<unit>`, which the static user cannot reach, and
          this module does not move it. Follow
          docs/runbooks/dynamicuser-migration.md before or right after the
          switch.
        '';
      };

      suppressDynamicUserWarning = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Silence the build-time warning emitted when `dataDir` has been
          customized away from `/var/lib/...` while `dynamicUser` is still
          `true`. Use once you've deliberately confirmed this combination
          is what you want (it almost never is -- see `dynamicUser`'s own
          description).
        '';
      };

      manageTmpfiles = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether this module re-asserts `dataDir`'s ownership/mode (via
          `systemd.tmpfiles.rules`) on every boot, when `dynamicUser =
          false` (the static-user branch). The default is self-healing:
          it catches drift or manual mistakes automatically, which is
          central to why the static-user path works at all for an
          externally-managed mount (docs/decisions/0001). Set to `false`
          to manage the directory's ownership/mode entirely yourself
          outside this module -- a plain escape hatch for a real reason
          this module can't anticipate, not a config mismatch, so there is
          deliberately no warning attached to disabling it.
        '';
      };

      effectiveUrl = mkOption {
        type = types.str;
        internal = true;
        description = ''
          Internal: the base URL consumers (vmauth's routes and the
          self-monitoring push) actually connect to for this backend; Grafana,
          the MCP servers and nginx dial `vmauth.ipAddress` and `vmauth.port` instead.
          `http://` plus `ipAddress:port` today, with a wildcard address
          (`0.0.0.0`, `::`) mapped to loopback because it
          is not something to connect to (set via mkDefault in
          storage-common.nix), funneled through one
          option specifically so that external/remote-backend support
          (docs/decisions/0019 -- explicitly out of scope for now) only
          ever needs to override ONE definition per service later,
          instead of every consumer call site across the module tree.
        '';
      };

      retentionPeriod = mkOption {
        type = types.nullOr (types.strMatching durationRegex);
        default = null;
        example = "30d";
        description = ''
          How long to retain data for. `null` (the default) means
          whatever ${names.data} itself does when the flag is omitted
          entirely (${retentionPeriodNullBehavior}) -- matching
          upstream's own default rather than imposing an opinionated one.

          The minimum is 1 day: a shorter value (`1h`, `23h`, `0`) makes
          ${names.data} refuse to start, and evaluation warns about it. A bare
          number means months, so `1` is one month, not one day.

          The maximum is 1200 months (a month counts as 31 days): a longer
          value (`1201`, `37231d`) makes ${names.data} refuse to start, and
          evaluation warns about it. At most 10 digits before and 9 after the
          decimal point are accepted.
        ''
        + clusterNote.retentionPeriod or "";
      };

      startupTimeout = mkOption {
        type = startupTimeout.type;
        default = "5m";
        example = "20m";
        description = ''
          How long the unit's readiness probe waits for a running ${names.running}
          to answer before the start counts as failed. systemd's `TimeoutStartSec` is
          derived from it, always one minute longer, so systemd never kills the
          unit before its own probe gives up.

          Raise it when opening the data directory is slow (a slow disk, a very
          large data directory): a value too low kills a slow but healthy start
          and the unit restart-loops. It only bounds how long a live but unready
          process is waited for: a process that exits during start fails the
          start at once, whatever this is set to.

          Format: one or more whole numbers with a unit of `s`, `m` or `h`
          (`90s`, `5m`, `1h30m`) of at most 6 digits each; zero is not
          allowed.
        ''
        + clusterNote.startupTimeout or "";
      };

      extraFlags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "-search.maxUniqueTimeseries=300000" ];
        description = ''
          Extra command-line flags passed straight through to ${names.flags},
          for anything not worth promoting to its own typed option.

          Flags that change addressing or auth (`-http.pathPrefix*`, `-tls*`,
          `-httpAuth.*`, `-httpListenAddr.*`) are rejected at build time: the module's
          readiness check and self-push use plain http on the known address and path.
          Put nginx in front of the service instead.

          ${snapshotKeyFlagNote}
        ''
        + clusterNote.extraFlags or ""
        + lib.optionalString supportsSyslog ''

          The syslog listeners (the `syslog.udp` / `syslog.tcp` / `syslog.tls` slots
          and `syslog.listeners`) own the `-syslog.listenAddr.*`,
          `-syslog.extraFields.*` and `-syslog.tenantID.*` arrays of their transport (and the
          `-syslog.tls`, `-syslog.tlsCertFile` and `-syslog.tlsKeyFile` arrays
          while a tcp or a tls listener exists): those arrays are positional with
          the listeners, so a flag of the same array here is rejected at build
          time. Every other `-syslog.*` flag, and the `unix` transport, can be
          passed here freely.

          The listeners of one transport are the entries of its arrays in order
          (the slots first, then the `listeners` by name; `tls` is tcp), so a
          `-syslog.<name>.tcp` flag given once (`streamFields`,
          `compressMethod`, ...) applies to the first listener only and the others
          keep the default; with more than one listener of the transport evaluation
          warns about it. Give such a flag once per listener, in that order
          (a blank value means the default).

          A unix socket is not a listener (and the module does not test it): pass
          `-syslog.listenAddr.unix=/run/victorialogs/syslog.sock` here
          (`unixgram:/run/victorialogs/syslog.sock` for datagrams) and give the
          unit a runtime folder yourself,
          `systemd.services.victorialogs.serviceConfig.RuntimeDirectory = "victorialogs";`.
          Mind these:

          - The unit has a private `/tmp` and a read-only file system apart from its
            data and runtime folders, so the socket must live in the runtime folder.
          - The path must stay short (about 107 characters at most).
          - The socket's mode is `0777` minus the unit's `UMask` (default `0022`),
            so by default only the unit's own user can write to it. Other programs
            can write only with `UMask = "0000"`, which makes the socket
            world-writable.
          - After a hard kill a stale socket file blocks the next start, unless the
            socket lives in `RuntimeDirectory`, which systemd empties when the unit
            stops.
        '';
      };

    }
    // mkBindOptions {
      subject = names.listen;
      inherit defaultPort;
      extra = ''

        Defaults to loopback-only -- `services.victoriaStack.vmauth` is the
        sanctioned way to reach it from outside this host. Set `0.0.0.0` to
        bypass vmauth entirely and expose it directly, if that is deliberately
        what you want.
      ''
      + clusterNote.address or "";
    }
    // lib.optionalAttrs supportsSyslog {
      syslog = {
        udp = mkSyslogSlot {
          proto = "udp";
          defaultPort = 514;
        };
        tcp = mkSyslogSlot {
          proto = "tcp";
          defaultPort = 514;
        };
        # TCP with TLS (RFC 5425 syslog over TLS). It shares VictoriaLogs' tcp
        # arrays with the `tcp` slot, after it.
        tls =
          mkSyslogSlot {
            proto = "TLS";
            defaultPort = 6514;
            encrypted = true;
          }
          // mkSyslogTlsFiles {
            subject = "the `tls` listener";
            required = "required while the slot is enabled";
          };

        listeners = mkOption {
          type = types.attrsOf (
            types.submodule (
              { config, ... }:
              {
                options =
                  mkSyslogSlot {
                    proto = null;
                    defaultPort = 514;
                  }
                  // {
                    transport = mkOption {
                      type = types.enum [
                        "udp"
                        "tcp"
                        "tls"
                      ];
                      example = "udp";
                      description = ''
                        What the listener speaks: `udp`, `tcp`, or `tls` (tcp with TLS,
                        RFC 5425; needs `certFile` and `keyFile`). No default: the
                        choice decides what an operator expects to be exposed.
                      '';
                    };

                    port = mkOption {
                      type = types.ints.between 1 65535;
                      default = if config.transport == "tls" then 6514 else 514;
                      defaultText = lib.literalMD "`514` for `udp` and `tcp`, `6514` for `tls`";
                      description = ''
                        Port of the listener. A port below 1024 gives the VictoriaLogs unit
                        `CAP_NET_BIND_SERVICE` (and turns off `PrivateUsers`, since a
                        capability inside a user namespace does not count for binding); the
                        unit keeps its empty capability set otherwise.
                      '';
                    };
                  }
                  // mkSyslogTlsFiles {
                    subject = "this listener";
                    required = "required when `transport` is `tls`, and only valid then";
                  };
              }
            )
          );
          default = { };
          example = lib.literalExpression ''
            {
              team-a-udp = { transport = "udp"; ipAddress = "192.0.2.10"; tenant = "team-a"; };
              team-b-udp = { transport = "udp"; ipAddress = "192.0.2.11"; tenant = "team-b"; };
              team-b-tls = {
                transport = "tls";
                ipAddress = "192.0.2.11";
                tenant = "team-b";
                certFile = "/run/secrets/syslog-b.pem";
                keyFile = "/run/secrets/syslog-b.key";
              };
            }
          '';
          description = ''
            Named syslog listeners of VictoriaLogs: any number, each with its own
            address, port and tenant, e.g. one address per tenant with the same
            transport. The attribute name is the listener's name (lower-case
            letters, digits and hyphens, at most 63 characters; it also names the
            listener's TLS credentials, and it must differ from the name of an
            enabled slot: `udp`, `tcp`, `tls`).

            The `udp`, `tcp` and `tls` slots are shorthand for three of these:
            both feed one ordered list, the slots first, then the listeners by
            name, and the same configuration written either way renders the same
            unit. The order is the position of a listener in VictoriaLogs'
            positional `-syslog.*` arrays, which the module generates from that
            one list, so they cannot drift apart.

            Syslog has no authentication and bypasses vmauth, so the listener a
            packet reaches is the only thing that decides its tenant: keep each
            tenant's devices on their own address (firewall or VLAN). See
            docs/decisions/0036-syslog-listeners-are-a-named-set.md.
          '';
        };
      };
    }
    // lib.optionalAttrs supportsDiskRetention {
      retentionMaxDiskSpaceUsageBytes = mkOption {
        # A number with an optional KB/MB/GB/TB/KiB/MiB/GiB/TiB suffix, the
        # binaries' own size grammar (a bare `G` or `B` is refused by them).
        type = types.nullOr (types.strMatching "[0-9]+(\\.[0-9]+)?([KMGT]i?B)?");
        default = null;
        example = "500GB";
        description = ''
          `-retention.maxDiskSpaceUsageBytes` -- the maximum disk space
          ${binaryName} may use at `dataDir` before older per-day
          partitions are dropped, in addition to `retentionPeriod`.
          Mutually exclusive with `retentionMaxDiskUsagePercent`. `null`
          (the default) omits the flag.
        '';
      };

      retentionMaxDiskUsagePercent = mkOption {
        type = types.nullOr (types.ints.between 1 100);
        default = null;
        example = 80;
        description = ''
          `-retention.maxDiskUsagePercent` -- like
          `retentionMaxDiskSpaceUsageBytes`, but as a percentage of the
          filesystem holding `dataDir`. Mutually exclusive with it.
          `null` (the default) omits the flag.
        '';
      };
    }
    // {
      selfMonitoring = mkSelfMonitoringOptions names.each;

      snapshots = {
        enable = mkEnableOption "periodic on-disk snapshot creation (a systemd timer calling ${names.data}'s own snapshot API)";

        schedule = mkOption {
          type = types.str;
          default = "daily";
          description = ''
            systemd `OnCalendar` expression for how often to create a
            snapshot. `daily` is systemd's own shorthand for midnight.

            A run is skipped (not failed) while the service is not active, and
            never starts it: stopping the service to restore or copy `dataDir`
            stays in force across timer runs, including the catch-up run at
            boot. A skipped run is not retried before the next `schedule` time.
          '';
        };

        maxAge = mkOption {
          type = types.nullOr (types.strMatching durationRegex);
          default = "30d";
          description = ''
            `-snapshotsMaxAge` -- the binary itself prunes snapshots older
            than this (not the `schedule` timer, which only creates them).
            Same format as `retentionPeriod`: a number with one optional
            unit (`s`, `h`, `d`, `w`, `M`, `y`; a bare number is months),
            or several `s`/`h`/`d`/`w` parts such as `1d12h`; `0` disables
            pruning.
            `null` disables automatic pruning (it passes
            `-snapshotsMaxAge=0`; leaving the flag out would keep each
            binary's own 3d default): snapshots then accumulate under `dataDir` until deleted
            through the service's own snapshot-delete API (never with
            `rm`/`cp`/`rsync` -- snapshots are hard links into live data,
            and touching them directly can corrupt them).

            Only takes effect while `snapshots.enable` is true.

            NOTE: a snapshot never leaves this host's disk. It protects
            against logical data loss (a bad query, an operator mistake),
            NOT disk failure -- shipping one off-host needs VictoriaMetrics'
            separate `vmbackup` tool, which this option does not wire up.
          '';
        };
      };

      mcp = {
        enable = mkEnableOption "an MCP (Model Context Protocol) server fronting this ${name} instance";

        package = mkPackageOption' "The mcp-${name} package to use. Defaults to this flake's own packages.mcp-${name}.";

        suppressExposureWarning = mkOption {
          type = types.bool;
          default = false;
          description = ''
            Silences the evaluation warning that the MCP server listens beyond
            loopback with no authentication (see `ipAddress`). Set it once
            you have confirmed that a firewall or a trusted network restricts
            who can reach the port; same idea as `suppressDynamicUserWarning`
            (docs/decisions/0009-dynamicuser-warning-not-assertion.md).
          '';
        };

        inherit
          (mkBindOptions {
            subject = "the MCP server";
            defaultPort = defaultMcpPort;
            extra = ''

              Defaults to loopback-only
              (reach it via `services.victoriaStack.vmauth`'s own `/mcp/*`
              routing); override to expose it directly if you really want
              that. Requires this service's own `enable = true` -- there is
              nothing for the MCP server to proxy to otherwise (see
              docs/decisions/0002-opt-in-everything.md). The MCP server also
              requires `vmauth.enable = true`: it reaches its backend only
              through vmauth.

              The MCP server has no authentication of its own (a session and the
              tool list are open to anyone who can reach the port; every tool
              call needs a valid token, see below), so an address beyond
              loopback warns (silence it with
              `suppressExposureWarning`). The port must be 1024 or above: the unit has no capability to bind a privileged port.

              The MCP servers forward the caller's own
              `Authorization` header to vmauth's read tier, so the caller's
              token tier, backend scope and the closed endpoint allow-list
              (docs/decisions/0021) apply to every tool call. A tool whose
              backend endpoint is outside that list fails with vmauth's
              `400 missing route`; the module hides the ones that always do
              (`alerts`, `rules`, `prettify_query`, `metric_statistics`). A request without a valid token (for
              example one sent straight to this listener) is answered with
              vmauth's 401 by the tool call.

              When reached through vmauth (e.g. `/mcp/metrics`,
              `/mcp/logs`, `/mcp/traces`): request it with NO trailing
              slash -- vmauth strips exactly 2 path parts before
              forwarding, which only lands on the MCP binary's own fixed
              `/mcp` path (not `/mcp/`) when the original request has none
              either.
            '';
          })
          ipAddress
          port
          ;

        logLevel = mkOption {
          type = types.nullOr (
            types.enum [
              "debug"
              "info"
              "warn"
              "error"
            ]
          );
          default = null;
          description = ''
            `MCP_LOG_LEVEL` -- identical across all three
            mcp-victoria* binaries. `null` (the default)
            omits the env var entirely, matching each binary's own
            upstream default (`info`).
          '';
        };

        logFormat = mkOption {
          type = types.nullOr (
            types.enum [
              "text"
              "json"
            ]
          );
          default = null;
          description = ''
            `MCP_LOG_FORMAT` -- identical across all three
            mcp-victoria* binaries. `null` (the default)
            omits the env var entirely, matching each binary's own
            upstream default (`text`).
          '';
        };

        disabledTools = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [ "documentation" ];
          description = ''
            `MCP_DISABLED_TOOLS` -- identical across all three
            mcp-victoria* binaries (a comma-separated list
            on the wire; this option takes a real Nix list and joins it).
            `[ ]` (the default) adds nothing beyond what the binary
            disables on its own and what this module disables by default:
            tools that show other users' query text or call endpoints outside
            vmauth's read allow-list (`flags` for logs; `active_queries`,
            `top_queries`, `tsdb_status`, `alerts`, `rules`,
            `metric_statistics` and `prettify_query` for metrics; none for
            traces; docs/decisions/0023). There is no option to un-hide the
            default set. Each binary's
            own README documents its available tool names -- e.g.
            `documentation` disables an embedded vector-database tool
            that's otherwise the dominant source of that MCP server's
            resource usage.

            metrics' own binary (unlike logs/traces) hardcodes 6 tools
            disabled by default when this is left entirely unset --
            including `test_rules`, which WRITES synthetic series into
            the live instance.
            Setting this option for metrics is always additive on top
            of that upstream default set (mcp.nix unions the two), never
            a replacement for it -- so the `example` above genuinely
            disables only `documentation`, it does not silently
            re-enable `test_rules`/`export`/`flags`/etc.
          '';
        };
      };
    };
in
{
  options.services.victoriaStack = {
    secretCheckInterval = (import ../secret-check-interval.nix { inherit lib; }).mkOption {
      units = "the units' (vmauth's, Grafana's and VictoriaLogs' syslog TLS)";
    };

    metrics =
      mkStorageServiceOptions {
        name = "victoriametrics";
        binaryName = "victoria-metrics";
        processNames = {
          data = "vmstorage";
          listen = "vmselect";
          flags = "vmselect";
          running = "process of the VictoriaMetrics cluster";
          each = "each process of the VictoriaMetrics cluster";
        };
        snapshotKeyFlagNote = ''
          The flag that makes the snapshot endpoint demand a key
          (`-snapshotAuthKey`) belongs to vmstorage, which serves it: it is
          rejected in `storage.extraFlags` while `snapshots.enable` is true.
        '';
        # docs/decisions/0017: sequential 4201-4207 scheme, an explicit
        # operator decision, not any binary's own upstream default.
        defaultPort = 4201;
        defaultMcpPort = 4205;
        retentionPeriodNullBehavior = "a 1 month default for vmstorage, NOT unbounded";
        packageDescription = ''
          The package with the cluster binaries (`vminsert`, `vmselect`,
          `vmstorage`). Defaults to this flake's own
          `packages/victoriametrics-cluster`, built from upstream's
          `v<version>-cluster` tag (nixpkgs has no cluster package;
          docs/decisions/0033). That package also builds `vmauth`, and it is
          the default of `vmauth.package`.
        '';
        clusterNote = {
          address = ''

            This is the READ API (vmselect). The write API is
            `insert.ipAddress` and `insert.port`; vmstorage's own HTTP address is
            `storage.ipAddress` and `storage.port`.
          '';
          extraFlags = ''

            `insert.extraFlags` and `storage.extraFlags` take the flags of the
            other two processes.
          '';
          retentionPeriod = ''

            This is vmstorage's `-retentionPeriod`.
          '';
          startupTimeout = ''

            This bounds the readiness wait and `TimeoutStartSec` of each of the
            three processes (vmstorage, vminsert, vmselect). The snapshot options
            (`snapshots.*`) apply to vmstorage.
          '';
        };
      }
      // {
        effectiveSelectUrl = mkOption {
          type = types.str;
          internal = true;
          description = ''
            Internal: the base URL of the read API, vmselect (`http://` plus
            `ipAddress` and `port`, a wildcard address mapped to loopback; equals
            `effectiveUrl`). A consumer adds `/select/<accountID>/prometheus`.
          '';
        };

        effectiveInsertUrl = mkOption {
          type = types.str;
          internal = true;
          description = ''
            Internal: the base URL of the write API, vminsert
            (`insert.ipAddress` and `insert.port`); a consumer adds `/insert/<accountID>`.
          '';
        };

        insert = {
          inherit
            (mkBindOptions {
              subject = "vminsert, the write API of the cluster,";
              defaultPort = 4209;
              extra = ''

                Loopback by default. The two internal ports between the processes
                are fixed on loopback (127.0.0.1:4211 for vminsert's store,
                127.0.0.1:4212 for vmselect's) and checked against every other
                listener.
              '';
            })
            ipAddress
            port
            ;

          extraFlags = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "-maxLabelsPerTimeseries=60" ];
            description = ''
              Extra command-line flags passed straight through to vminsert. The
              flags the module renders itself are rejected at build time:
              `-httpListenAddr*`, `-storageNode`, `-tls*`, `-http.pathPrefix*` and
              `-httpAuth.*`.
            '';
          };
        };

        storage = {
          inherit
            (mkBindOptions {
              subject = "vmstorage's own HTTP server (health, snapshots, not the data path between the processes)";
              defaultPort = 4210;
            })
            ipAddress
            port
            ;

          extraFlags = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "-dedup.minScrapeInterval=30s" ];
            description = ''
              Extra command-line flags passed straight through to vmstorage. The
              flags the module renders itself are rejected at build time:
              `-httpListenAddr*`, `-vminsertAddr`, `-vmselectAddr`,
              `-storageDataPath`, `-retentionPeriod`, `-tls*`, `-http.pathPrefix*`
              and `-httpAuth.*`.

              While `snapshots.enable` is true, `-snapshotAuthKey` is rejected
              here too: vmstorage serves the snapshot endpoint, and the snapshot
              timer sends no key.
            '';
          };
        };
      };

    logs = mkStorageServiceOptions {
      name = "victorialogs";
      binaryName = "victoria-logs";
      defaultPort = 4202;
      defaultMcpPort = 4206;
      retentionPeriodNullBehavior = "a 7 day default for this binary, NOT unbounded";
      supportsDiskRetention = true;
      supportsSyslog = true;
    };

    traces = mkStorageServiceOptions {
      name = "victoriatraces";
      binaryName = "victoria-traces";
      defaultPort = 4203;
      defaultMcpPort = 4207;
      retentionPeriodNullBehavior = "a 7 day default for this binary, NOT unbounded";
      supportsDiskRetention = true;
    };

    tenants = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            accountId = mkOption {
              type = types.ints.between 0 4294967295;
              example = 7;
              description = ''
                The AccountID this tenant's metrics, VictoriaLogs and VictoriaTraces
                data is stored under (a 32-bit unsigned number). Together with `projectId` it must be
                unique among the declared tenants. It is the permanent key of the data:
                changing it later leaves the data stored under the old number, where
                nothing reads it any more.
              '';
            };

            projectId = mkOption {
              type = types.ints.between 0 4294967295;
              default = 0;
              example = 1;
              description = ''
                The ProjectID half of the tenant's data key (a 32-bit unsigned number).
                Like `accountId`, changing it later orphans the data stored under the
                old number.
              '';
            };

            grafanaOrgId = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
              example = 2;
              description = ''
                The id of the Grafana organisation this tenant's datasources are
                provisioned into. Set together with `readTokenFile` or not at all.
                The organisation must already exist: Grafana's provisioning cannot
                create one, so you create it by hand (see
                docs/runbooks/grafana-tenant-org.md). Must differ from the id of the
                organisation the main datasources use (1) and from every other
                tenant's. Needs `grafana.enable`. While any tenant sets it, new
                Grafana users get the role `None` in the main organisation
                (`GF_USERS_AUTO_ASSIGN_ORG_ROLE`, overridable with `lib.mkForce`).
              '';
            };

            readTokenFile = mkOption {
              type = types.nullOr types.str;
              default = null;
              example = "/run/secrets/grafana-team-a-read-token";
              description = ''
                Path (a plain string, like `grafana.readTokenFile`) to a file holding
                ONE bearer token, the credential this tenant's datasources send to
                vmauth. List the same token in `vmauth.readTokensFile` with
                `tenant: <name>`; this module does not add it. Delivered with
                `LoadCredential=`, so the file need not be readable by the `grafana`
                user; replacing it restarts Grafana. Set together with
                `grafanaOrgId` or not at all. It must be an absolute path.
              '';
            };
          };
        }
      );
      default = { };
      example = {
        team-a = {
          accountId = 7;
        };
        team-b = {
          accountId = 7;
          projectId = 1;
        };
      };
      description = ''
        The tenants the stack keeps data apart for. A tenant is an
        AccountID/ProjectID pair the data is stored under; the attribute name is the
        name that vmauth token files will use to refer to it. A name is 1 to 63
        characters of lower-case letters, digits and hyphens, not starting or ending
        with a hyphen, and `all` is reserved (in a read token it means every
        declared tenant).

        The default tenant 0:0, where tokens without a tenant keep working as before,
        is implicit and cannot be declared here.

        The table takes effect once token files reference a tenant by name
        (`tenant`/`tenants`, see `vmauth.readTokensFile`).
      '';
    };

    vmauth = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to run vmauth, the auth/routing gateway in front of
          whichever of metrics/logs/traces are enabled. Auto-defaults to
          `true` (via `mkDefault`, so it stays overridable) whenever any of
          those is enabled -- see
          docs/decisions/0002-opt-in-everything.md. A `true` value here has
          no effect at all if none of metrics/logs/traces is enabled (there
          is nothing to front).
        '';
      };

      package = mkPackageOption' "The package whose `bin/vmauth` is used. Defaults (via mkDefault) to this flake's own cluster package, the same derivation as the default of `metrics.package` (vmauth is built from the same `-cluster` tag, so the two cannot skew); any package with `bin/vmauth` at version 1.138.0 or newer works, for example `pkgs.victoriametrics` -- see docs/decisions/0007-package-override-options.md and 0033.";

      # The internal data listener: nginx and local callers reach vmauth here.
      inherit
        (mkBindOptions {
          subject = "the internal data listener of vmauth";
          defaultPort = 4204; # docs/decisions/0017
          extra = ''

            nginx and local callers reach vmauth here. Public write doors are
            separate listeners (`https`, `http`). Never serves vmauth's own
            diagnostic pages (see `pages`).
          '';
        })
        ipAddress
        port
        ;

      # The listener that serves vmauth's own pages (docs/decisions/0027).
      pages = mkBindOptions {
        subject = "the listener that serves vmauth's OWN pages";
        defaultPort = 4208; # next free number after 4201-4207, docs/decisions/0017
        extra = ''

          The pages are `/health`, `/metrics`, `/flags`, `/debug/pprof/` and
          `/-/reload` (`-httpInternalListenAddr`). No data listener -- the
          internal one or the public `https`/`http` doors -- serves them, so a
          public door never exposes vmauth's statistics, flags or profiler. Keep
          it on loopback (an address that is not loopback exposes them again).
        '';
      };

      idleConnTimeout = mkOption {
        # Mirrored into nginx's proxy_*_timeout (ADR 0016): only forms both
        # accept (a Go-style fraction like 1.5m is invalid nginx syntax).
        type = types.strMatching "[0-9]+(ms|s|m|h)";
        default = "5m";
        description = ''
          vmauth's `-http.idleConnTimeout`. vmauth's own default of `1m` sits
          right on top of a typical collector's OTLP export interval
          (confirmed in production: ~52-60s), producing intermittent
          "connection reset by peer" retries as vmauth force-closes
          connections collectors are about to reuse. This module's default of
          5m gives real headroom.
        '';
      };

      selfMonitoring = mkSelfMonitoringOptions "vmauth";

      accessLog = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether vmauth writes a log line for every request from a
          credentialed user (the admin user, read tokens and write tokens).

          - `false` (the default): vmauth logs a sender's address only when
            a request FAILS (a rejected credential, or a path with no
            route). A request that succeeds -- including every normal write
            from a collector -- leaves no log line at all, so the journal
            cannot tell you where a successful write came from.
          - `true`: every request gets a log line, successful ones
            included, and it carries the sender's real network address
            (the address the connection came from, which the sender cannot
            fake the way it can fake labels in the data). Use it to notice a
            valid token being used from a machine you don't recognise. The
            cost is one extra journal line per request.

          The unauthenticated ingest door (`requireAuthForWrites = false`)
          always logs, independent of this option.
        '';
      };

      maxConcurrentRequests = mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        description = ''
          vmauth's `-maxConcurrentRequests` -- the global limit on
          concurrent requests across all configured users. `null` (the
          default) omits the flag entirely, matching vmauth's own
          upstream default.
        '';
      };

      maxConcurrentPerUserRequests = mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        description = ''
          vmauth's `-maxConcurrentPerUserRequests` -- the limit on
          concurrent requests per configured user. `null` (the default)
          omits the flag entirely, matching vmauth's own upstream
          default.
        '';
      };

      # Public write doors (docs/decisions/0025). `ipAddress`/`port` above stay
      # the internal plain listener nginx and local callers use; these are
      # additional listeners on the same vmauth process. They share vmauth's
      # one routing/auth config, so they ALSO accept reads (still behind
      # credentials) -- restrict reachability with a firewall or Tailscale if
      # that matters.
      https = {
        enable = mkEnableOption "a public HTTPS listener on vmauth, meant for collectors' writes (`writeEndpoint = \"https://host:<port>\"`)";

        ipAddress = mkOption {
          type = types.coercedTo types.str lib.singleton (types.nonEmptyListOf types.str);
          default = [ "0.0.0.0" ];
          example = [
            "127.0.0.1"
            "192.0.2.23"
          ];
          description = ''
            Address, or list of addresses, the HTTPS listener binds; each one is a
            listener of its own on `port`, all with the same certificate. An IPv6
            address (contains `:`) is bracketed automatically and vmauth is started
            with `-enableTCP6`; `::` accepts IPv4 too. A single string is read as a
            one-element list, so a config written for a string still works; code
            that reads this option now gets a list.
          '';
        };

        port = mkOption {
          type = types.ints.between 1 65535;
          default = 8443;
          description = "Port of the HTTPS listener.";
        };

        openFirewall = mkOption {
          type = types.bool;
          default = false;
          description = doorOpenFirewallDescription "HTTPS";
        };

        certFile = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Path (plain string; see `writeTokensFile`) to the PEM certificate
            chain. Staged through systemd `LoadCredential=`, so it never enters
            the Nix store. Set together with `keyFile`, or use `acmeCertName`
            instead. vmauth reads a copy (`LoadCredential=`) at start (ACME
            renewals use `reloadServices`, see `acmeCertName`).

            ${secretReplacementNote}
          '';
        };

        keyFile = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Path (plain string; see `writeTokensFile`) to the PEM private key matching `certFile`.

            ${secretReplacementNote}
          '';
        };

        acmeCertName = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = "victoria-stack.example.com";
          description = ''
            Reuse a certificate NixOS already manages: the name of an entry in
            `security.acme.certs` (typically the one nginx's `enableACME`
            uses). The operator defines the entry; this module reads
            `fullchain.pem`/`key.pem` from its directory and orders vmauth
            after it. Add `"vmauth.service"` to that cert's `reloadServices`
            so renewals restart vmauth (a warning says so if it is missing).
            Mutually exclusive with `certFile`/`keyFile`.
          '';
        };
      };

      http = {
        enable = mkEnableOption "a second, plain-HTTP public listener on vmauth (e.g. `0.0.0.0` open for writes, or `127.0.0.1` as a target for `tailscale serve`)";

        ipAddress = mkOption {
          type = types.coercedTo types.str lib.singleton (types.nonEmptyListOf types.str);
          default = [ "0.0.0.0" ];
          example = [
            "127.0.0.1"
            "192.0.2.23"
          ];
          description = ''
            Address, or list of addresses, the plain-HTTP listener binds; each one
            is a listener of its own on `port`. `127.0.0.1` keeps it local (a place
            for `tailscale serve` to forward into). An IPv6 address is bracketed
            automatically and vmauth is started with `-enableTCP6`. A single string
            is read as a one-element list, so a config written for a string still
            works; code that reads this option now gets a list.
          '';
        };

        port = mkOption {
          type = types.ints.between 1 65535;
          default = 8080;
          description = "Port of the plain-HTTP listener.";
        };

        openFirewall = mkOption {
          type = types.bool;
          default = false;
          description = doorOpenFirewallDescription "plain-HTTP";
        };
      };

      extraFlags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "-maxConcurrentRequests=100" ];
        description = ''
          Extra command-line flags passed straight through to vmauth,
          appended last, for anything not worth promoting to its own
          typed option. Same shape as the storage services' `extraFlags`.

          Flags that change addressing or auth are rejected at build time:
          `-http.pathPrefix*`, `-tls*`, `-httpAuth.*`, and
          `-httpListenAddr*` / `-httpInternalListenAddr*` (the module owns the
          listeners; its `-tls*` arrays are positional with them). The module's
          readiness check and self-push use plain http on the known address and
          path. For TLS use `https`, for listeners `ipAddress`/`port`,
          `pages`, `https` and `http`, and put nginx in front
          for a path prefix or extra auth.
        '';
      };

      backendTls = {
        insecureSkipVerify = mkOption {
          type = types.bool;
          default = false;
          description = ''
            vmauth's `-backend.tlsInsecureSkipVerify` -- skip TLS
            verification when connecting to HTTPS backends. `false` (the
            default) omits the flag entirely, matching vmauth's own
            upstream default.
          '';
        };

        caFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = ''
            vmauth's `-backend.TLSCAFile` -- CA bundle for verifying
            backend TLS certificates. A real Nix path is fine here (unlike
            the credential options below): a CA bundle is public by
            nature, not a runtime-staged secret. It is still staged through
            systemd `LoadCredential=` like every other TLS file, so the file's
            owner and mode don't matter to vmauth's dynamic user.

            ${secretReplacementNote}
          '';
        };

        certFile = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            vmauth's `-backend.TLSCertFile` -- client certificate for
            mTLS to HTTPS backends. Plain string; see `writeTokensFile`.
            Staged via `LoadCredential=` at runtime.

            ${secretReplacementNote}
          '';
        };

        keyFile = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            vmauth's `-backend.TLSKeyFile` -- the client private key
            paired with `certFile`, for mTLS to HTTPS backends. Plain string;
            see `writeTokensFile` (a private key must not reach the Nix
            store). Staged via `LoadCredential=` at runtime.

            ${secretReplacementNote}
          '';
        };
      };

      extraRequestHeaders = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "TenantID: foobar" ];
        description = ''
          vmauth's `headers` option -- extra HTTP request headers set (or,
          with an empty value, removed) before proxying to any enabled
          backend. Applied uniformly across every url_map entry this
          module builds (read, write, and MCP routes alike).
        '';
      };

      extraResponseHeaders = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "Server:" ];
        description = ''
          vmauth's `response_headers` option -- extra HTTP response
          headers set (or, with an empty value, removed) before returning
          the backend's response to the client. Applied uniformly across
          every url_map entry this module builds.
        '';
      };

      requireAuthForWrites = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether the native ingest/write paths for enabled backends
          require a write-tier credential (`writeTokensFile`). Default
          `true`. Set to `false` to open those paths to any caller that can
          reach vmauth at all, relying on a network boundary (e.g. a
          tailnet) as the only gate instead -- a single toggle, not a
          per-path list to maintain.
        '';
      };

      writeTokensFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (as a plain string, NOT a Nix path literal; this rule holds for
          every `*File` option that carries a secret, while public material
          such as `backendTls.caFile` may be a path -- interpolating
          a real Nix path forces a Nix-store copy at eval time, which
          either crashes if the file doesn't exist yet on the build
          machine (the normal case: it lands at runtime via
          LoadCredential=, see docs/decisions/0008/0020) or leaks the
          plaintext secret into the world-readable store if it does) to a
          YAML file (typically sops-nix rendered) containing a `tokens:`
          list of objects, each a bearer token authorized for the
          write/ingest paths only. Each entry may carry an inline `#`
          comment (stripped automatically) naming which host/purpose it's
          for, and an optional `backends` list (any of `metrics`, `logs`,
          `traces`) scoping that one token to only those backends' ingest
          doors; without the key the token reaches every enabled backend.
          `backends: []`, only unknown names, or only backends that are not
          enabled give NO access: vmauth logs a warning naming the entry
          number, leaves that token out of its configuration (callers get
          the same 401 as for an unknown token) and keeps running; an unknown
          name next to valid ones is ignored. An entry with an empty `token`
          is skipped with a warning too. See
          docs/decisions/0030-vmauth-token-entries-warn-dont-break.md.

          An entry may also carry `tenant: <name>`, the name of one tenant
          declared in `tenants`: whatever the client sends, its logs and
          traces data goes to that tenant. A write entry cannot carry
          `tenants` (that is the reader's choice): a warning names the entry
          number and the entry gets no access. An unknown tenant name gets
          the same warning and no access. Without a tenant key the entry
          writes to the default tenant (0:0). Metrics go to the tenant's
          own cluster path (the tenant's `projectId` is ignored for them).

          ```yaml
          tokens:
            - token: "collector-host-a-secret"   # unscoped
            - token: "tracing-only-host-secret"
              backends: ["traces"]               # scoped
            - token: "team-a-host-secret"
              tenant: team-a                     # logs, traces and metrics of tenant team-a
          ```

          **Breaking change:** entries used to be bare strings
          (`- some-token`). That format is now rejected at vmauth start
          with a message saying so; migrate each line to `- token: some-token`.
          See docs/decisions/0003-vmauth-two-credential-tiers.md. Required
          when `requireAuthForWrites = true` and at least one storage
          service is enabled -- left unset in that combination, every
          write/ingest path through vmauth rejects every request with no
          credential able to open it (vmauth itself starts and reports
          healthy regardless, so this fails silently until writes are
          actually attempted).

          ${secretReplacementNote}
        '';
      };

      readTokensFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (as a plain string -- see `writeTokensFile`'s description
          for why not a Nix path literal) to a YAML file (typically
          sops-nix rendered) containing a `tokens:` list of objects, each a
          bearer token authorized for read + MCP paths -- same shape as
          `writeTokensFile` (inline `#` comments; optional `backends`
          list scoping a token to those backends' raw API *and* that
          signal's MCP route, e.g. `backends: ["traces"]` reaches
          `/traces/*` and `/mcp/traces` only). Deliberately a SEPARATE file
          from `writeTokensFile` -- see
          docs/decisions/0003-vmauth-two-credential-tiers.md for why.

          Tenants (see `tenants`): `tenant: <name>` fixes the tenant, so the
          token reads only that tenant's data and a client-sent
          `AccountID`/`ProjectID` header is replaced (metrics are sent to the
          tenant's own cluster path; their projectId is ignored).
          `tenants: [<name>, ...]` lets the client choose among the listed
          tenants with an `AccountID` header; a missing header or an account
          outside the list is vmauth's 400 `missing route`, never a default.
          `tenants: all` is the same over every declared tenant. Two listed
          tenants with the same `accountId` are ambiguous: a warning names
          both and the first stays. An entry may not carry both `tenant` and
          `tenants` (vmauth does not start). A tenant entry gets the
          `/mcp/*` routes within its `backends`, unstamped: the MCP servers call
          the stamped read tier with the caller's own token. A tenant name that is not declared
          gets a warning and no access; `tenants: all` with no tenant
          declared too. Without a tenant key, a token reads the default
          tenant (0:0) once at least one tenant is declared, whatever header
          the client sends. The admin password is not bound to a tenant: it
          picks the logs and traces tenant with the headers and reads the
          default tenant's metrics. Routes added through
          `extraReadUrlMap`/`extraWriteUrlMap` are not tenant-bound: tenant
          tokens do not get them.

          ```yaml
          tokens:
            - token: "team-a-reader-secret"
              tenant: team-a
            - token: "ops-reader-secret"
              tenants: [team-a, team-b]
            - token: "audit-reader-secret"
              tenants: all
          ```

          ${secretReplacementNote}
        '';
      };

      adminPasswordFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (as a plain string -- see `writeTokensFile`'s description
          for why not a Nix path literal) to a file containing the
          plaintext password for vmauth's Basic Auth "admin" user (read +
          MCP paths, same access as any `readTokensFile` entry, just a
          different credential type). An empty or whitespace-only file
          creates no admin user and logs a warning; vmauth keeps running
          with the other credentials.

          ${secretReplacementNote}
        '';
      };

      openIngestPaths = mkOption {
        type = types.listOf types.attrs;
        default = [ ];
        description = ''
          vmauth `url_map` entries for the unauthenticated-write case only
          (`requireAuthForWrites = false`). Auto-derived from whichever of
          metrics/logs/traces is enabled; override to `[ ]` to close the
          anonymous write door entirely, even with `requireAuthForWrites
          = false`. Has NO effect on write-tier bearer tokens
          (`writeTokensFile`) either way -- those always route via the
          same auto-derivation, independent of this option, since a
          credentialed tier must stay reachable regardless of how the
          anonymous door is sized (docs/decisions/0003, 0014).
        '';
      };

      extraReadUrlMap = mkOption {
        type = types.listOf types.attrs;
        default = [ ];
        description = ''
          Extra vmauth url_map entries for the read/admin tier, appended after
          the auto-derived ones. Not validated against the read allow-list of
          ADR 0021 (a pattern that matches every path only draws a warning).

          Like every route this module builds, an entry drops the caller's
          `Authorization` header before forwarding (vmauth would otherwise pass
          every token and admin password to the backend); set your own
          `headers` on the entry if that route needs one.

          A token scoped with `backends` receives only those `src_paths` of
          these entries that start, at a path boundary, with its backends'
          prefixes (`/metrics`, `/logs`, `/traces`, `/mcp/<backend>`). Entries
          without `src_paths`, or paths containing `|`, are dropped for scoped
          tokens.
        '';
      };

      extraWriteUrlMap = mkOption {
        type = types.listOf types.attrs;
        default = [ ];
        example = [
          {
            src_paths = [ "/api/v1/import/prometheus" ];
            url_prefix = "http://127.0.0.1:4209/insert/0/prometheus/";
          }
        ];
        description = ''
          Like every route this module builds, these drop the caller's
          `Authorization` header before forwarding. A token scoped with
          `backends` receives only those `src_paths` that start, at a path
          boundary, with its backends' ingest prefixes (`/opentelemetry`,
          `/insert/journald`, `/insert/opentelemetry/v1/traces`); entries
          without `src_paths`, or paths containing `|`, are dropped for scoped
          tokens.

          Escape hatch: extra vmauth url_map entries appended to the
          write-tier credential's url_map (the read tier is untouched --
          see `extraReadUrlMap` for that side). Never added to the
          unauthenticated `openIngestPaths` door. Same
          operator's-own-responsibility philosophy as `extraReadUrlMap`:
          entries are NOT validated against the allow-list ADR 0021
          established for the built-in routes (a pattern matching every
          path only draws a warning). Real use: VictoriaMetrics' own
          `/api/v1/import/prometheus` or `/api/v1/write` (Prometheus remote
          write), which this module opens no door for by default; target
          vminsert, under `/insert/<accountID>/prometheus/`.
        '';
      };
    };

    grafana = {
      enable = mkEnableOption ''
        Grafana datasource provisioning for whichever of metrics/logs/traces
        is enabled. Configures services.grafana only for the datasources (and
        the `declarativePlugins` the datasources need: the VictoriaMetrics ones
        and, from Grafana 13.2, `jaeger` for traces) and,
        when `nginx.enable` is on, a default `root_url` for the `/grafana/`
        sub-path; users and passwords are left to the consumer. It also gives
        the grafana unit the read token (`LoadCredential`, `ExecStartPre`) and
        adds a unit that restarts Grafana when the token file changes. The
        datasources go through vmauth's read tier, never straight to a
        backend, so a Grafana Viewer can read but not write or delete. Needs
        `vmauth.enable` and `readTokenFile` -- see
        docs/decisions/0029-grafana-datasources-through-vmauth-read-tier.md
      '';

      readTokenFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Path (as a plain string -- see `vmauth.writeTokensFile`'s
          description for why not a Nix path literal) to a file holding ONE
          bearer token, the credential Grafana's datasources send to vmauth.
          Required when `grafana.enable` is on and at least one of
          `metrics`/`logs`/`traces` is enabled.

          The same token must also be listed in `vmauth.readTokensFile`;
          this module does not add it for you, so a mismatch makes every
          datasource query fail with 401 (closed, never open). Keep it
          separate from your other read tokens, so it can be rotated alone.

          The file is delivered to Grafana's unit with systemd
          `LoadCredential=`, so it need not be readable by the `grafana`
          user.

          ${grafanaSecretReplacementNote}
        '';
      };
    };

    nginx = {
      enable = mkEnableOption ''
        a single nginx vhost reverse-proxying to vmauth: `/victoria/` proxies
        the READ routes only (not writes), plus `/grafana/` when Grafana is
        enabled; everything else under `/victoria/` is a 404. Requires
        `vmauth.enable = true` -- see docs/decisions/0002-opt-in-everything.md

        Note: behind nginx, vmauth sees nginx's address instead of the real
        client's (its real-IP setting is Enterprise-only); nginx's own log has
        the real client. See docs/architecture.md, "Client addresses behind a
        reverse proxy".
      '';

      domain = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Optional FQDN for the vhost's `server_name`. `null` (the
          default) serves on plain IP/hostname with no domain-specific
          behavior -- this module deliberately has no ACME/TLS opinion
          either way.
        '';
      };

      maxRequestBodySize = mkOption {
        type = types.strMatching "[0-9]+[kKmMgG]?";
        default = "8m";
        example = "1m";
        description = ''
          Largest request body nginx accepts on `/victoria/` (nginx's
          `client_max_body_size`). A larger request is refused at once with a 413,
          judged from its Content-Length before any body is read. Reads need tiny
          bodies (the backends themselves refuse queries over 16 KiB), so the
          default has ample headroom. nginx also streams bodies straight through
          (`proxy_request_buffering off`), so vmauth checks the credential first
          and no temporary file is written.

          `"0"` means unlimited and removes that protection: any client could
          make nginx carry an arbitrarily large body before vmauth rejects it.
        '';
      };

      extraReadPaths = mkOption {
        type = types.listOf (types.strMatching "[A-Za-z0-9_.-]+");
        default = [ ];
        example = [ "custom-route" ];
        description = ''
          nginx's `/victoria/` is reads-only (docs/decisions/0025): only
          `/victoria/{metrics,logs,traces,mcp}/...` is proxied to vmauth,
          everything else under it is a 404. List the FIRST path segment
          of any additional READ route you added through
          `vmauth.extraReadUrlMap` (e.g. `"custom-route"` for
          `/victoria/custom-route/...`) to let it through too. Writes
          belong on vmauth's own doors (`vmauth.https` / `vmauth.http`),
          not here.
        '';
      };
    };
  };
}
