# nixos-victoria-stack-module

A NixOS module providing a from-scratch VictoriaMetrics/VictoriaLogs/
VictoriaTraces stack with an auth gateway (vmauth), optional Grafana
datasource wiring, optional nginx reverse-proxy, optional MCP servers, and a
separate fleet-wide collector agent (`victoriaCollector`).

See [`PLAN.md`](./PLAN.md) for the historical implementation log,
[`docs/decisions/`](./docs/decisions/) for the ADRs behind each real design
decision, and [`docs/architecture.md`](./docs/architecture.md) for the
default network topology (what's reachable from where, out of the box).

**Documentation:** [options](./docs/options.md)

## Why this exists

nixpkgs' own `services.victoriametrics`/`victorialogs`/`victoriatraces`
modules always run under `DynamicUser` with storage under `/var/lib/<stateDir>`,
which conflicts with a pre-mounted dataset (e.g. ZFS), and `victorialogs` has no
first-class `retentionPeriod` at all. This module builds each service from
scratch instead, with `dataDir` and `dynamicUser` as real, independent options — see
`docs/decisions/0001-victoria-stack-built-from-scratch.md`. Switching an
existing host's `dynamicUser` needs a manual data move:
[runbook](./docs/runbooks/dynamicuser-migration.md).

## Quick start

Everything is opt-in except where there's genuinely nothing to opt out of.
The smallest valid configuration:

```nix
{
  imports = [ victoria-stack-module.nixosModules.default ];
  services.victoriaStack.metrics.enable = true;
}
```

That alone gives you the VictoriaMetrics cluster (vminsert, vmselect and
vmstorage, [0033](./docs/decisions/0033-metrics-cluster-replaces-single-node.md))
listening on loopback, plus vmauth, which starts by default whenever a backend
is on (also on loopback, with no users configured). No Grafana, no nginx, no
collector. A fuller, realistic single-host setup (metrics + logs + traces +
vmauth with both credential tiers + Grafana + nginx + MCP, plus the host
collecting its own data) is in [`examples/default.nix`](./examples/default.nix).

In your flake:

```nix
{
  inputs.victoria-stack-module.url = "github:dvaerum/nixos-victoria-stack-module";

  outputs = { nixpkgs, victoria-stack-module, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        victoria-stack-module.nixosModules.default
        ./configuration.nix
      ];
    };
  };
}
```

Or without flakes, via a plain import of `nixosModule/` (no flake-specific
code in the module itself):

```nix
{
  imports = [
    (fetchTarball "https://github.com/dvaerum/nixos-victoria-stack-module/archive/main.tar.gz" + "/nixosModule")
  ];
}
```

The MCP servers and the VictoriaMetrics cluster binaries are not in nixpkgs, so the
module builds them. Through the flake they are built with the module's own
`nixpkgs-packages` input, so your `nixpkgs` can be any recent release, stable
included, whatever Go version upstream now asks for; `inputs.<module>.inputs.nixpkgs.follows`
is fine, but do not make `nixpkgs-packages` follow anything. A plain import builds them with your `pkgs` and needs a
Go new enough for the pinned versions. Each `package` option can still be overridden
([docs/decisions/0040](./docs/decisions/0040-module-owned-package-toolchain.md)).

### Just the fleet collector agent

`services.victoriaCollector` is the agent side -- it runs on every host that
ships telemetry to a `victoriaStack` gateway (including, via loopback, the
gateway host itself -- see the collector section of `examples/default.nix`):

```nix
{
  imports = [ victoria-stack-module.nixosModules.victoriaCollector ];
  services.victoriaCollector = {
    metrics.enable = true;
    logs.enable = true;
    writeEndpoint = "https://victoria-stack.example.com:8443";
    writeTokenFile = "/run/secrets/victoria-collector-write-token";
    hostType = "server";
  };
}
```

### Grafana

Grafana's datasources go through vmauth's read tier, so a Grafana Viewer can
read but not write or delete (ADR 0029). Give Grafana its own read token and
list the same token in vmauth's read tokens:

```nix
{
  # This module provisions datasources into your Grafana; it does not enable one.
  services.grafana = {
    enable = true;
    settings.security.secret_key = "$__file{/run/secrets/grafana-secret-key}";
  };
  services.victoriaStack = {
    metrics.enable = true;   # datasources are provisioned for the enabled backends
    grafana = {
      enable = true;
      readTokenFile = "/run/secrets/grafana-read-token";  # one bearer token, plain text
    };
    vmauth.readTokensFile = "/run/secrets/vmauth-read-tokens.yaml";
    # ...whose `tokens:` list contains an entry with that same token.
  };
}
```

`grafana.readTokenFile` needs a matching token in `vmauth.readTokensFile`
(this module does not add it), and is required only when at least one backend
is enabled. `grafana.enable` also needs `services.grafana.enable` and
`vmauth.enable` (the default whenever a backend is on). With no backend enabled
the module has nothing to provision and only warns.

### Where collectors write

Collectors write to vmauth's own doors, not through nginx (which is reads
and Grafana only):

```nix
services.victoriaStack.vmauth = {
  https = {                       # 0.0.0.0:8443 by default
    enable = true;
    certFile = "/run/secrets/gateway-cert.pem";   # or acmeCertName = "...";
    keyFile = "/run/secrets/gateway-key.pem";
  };
  http.enable = true;             # optional plain door; ipAddress = "127.0.0.1"
                                  # makes it a target for `tailscale serve`;
                                  # a list ([ "127.0.0.1" "192.0.2.23" ]) binds each
};
```

Collectors then use `writeEndpoint = "https://host:8443"`. The module opens no
firewall port by default; set `https.openFirewall = true` (or `http.openFirewall`)
to open exactly the configured port. See
[`docs/decisions/0025`](./docs/decisions/0025-vmauth-public-write-doors.md).

### Syslog from devices

Devices that can only send syslog (routers, switches, appliances) can write to
VictoriaLogs directly. Nothing listens until you name an address:

```nix
services.victoriaStack.logs.syslog = {
  udp = { enable = true; ipAddress = "192.0.2.10"; };   # port 514
  tcp = { enable = true; ipAddress = "192.0.2.10"; };   # port 514
  tls = {                                               # port 6514
    enable = true;
    ipAddress = "192.0.2.10";
    certFile = "/run/secrets/syslog-cert.pem";
    keyFile = "/run/secrets/syslog-key.pem";
  };
  # Every entry gets `source=syslog` unless you set extraFields.
  # Add openFirewall = true to a slot to open its port; the module opens none by default.
};
```

VictoriaLogs' syslog ingestion has **no authentication** (TLS only encrypts):
anyone who can reach a port can write logs and create streams, so bind a
specific address and restrict who can reach it. Evaluation warns about a
listener on a non-loopback address until you set that slot's
`suppressExposureWarning` (a plain udp or tcp listener lets anyone write logs;
the `tls` slot is encrypted but still unauthenticated, so its warning says so).
Ports below 1024 give the
VictoriaLogs unit `CAP_NET_BIND_SERVICE` and nothing else. A slot's
`tenant` names the declared tenant its rows are stored under (default: tenant 0:0).
A slot's `ipAddress` also takes a list (`[ "192.0.2.10" "198.51.100.10" ]`): one
listener per address on the same port, with the same settings.
For more than one listener of a transport (one address per tenant, say) use
`logs.syslog.listeners`, a set of named listeners that take the same options plus a
`transport`; the three slots are shorthand for three of them (see [Tenants](#tenants)).
Unix sockets and stream fields go through `logs.extraFlags`. See
[`docs/decisions/0031`](./docs/decisions/0031-victorialogs-syslog-listeners.md) and
[`docs/decisions/0036`](./docs/decisions/0036-syslog-listeners-are-a-named-set.md).

### Tenants

A tenant keeps logs, traces and metrics of different teams or sites apart: its data is
stored under an AccountID/ProjectID pair (metrics: AccountID only), and a token only reads or writes the
tenant it names. Declare the tenants once; token files refer to them by name
(the number is the permanent key of the stored data, so it lives in one place):

```nix
# gateway host
{
  imports = [ victoria-stack-module.nixosModules.victoriaStack ];
  services.victoriaStack = {
    tenants = {
      team-a.accountId = 7;
      team-b.accountId = 8;
    };
    logs = {
      enable = true;
      # No authentication on syslog: the slot decides the tenant of every device on it.
      syslog.udp = {
        enable = true;
        ipAddress = "192.0.2.10";
        tenant = "team-a";
      };
    };
    traces.enable = true;
    vmauth = {
      writeTokensFile = "/run/secrets/victoria-write-tokens.yaml";
      readTokensFile = "/run/secrets/victoria-read-tokens.yaml";
    };
  };
}
```

Devices that only speak syslog bypass vmauth, so the listener a packet reaches is
the only thing that decides its tenant. Give each tenant's devices their own address
and a listener of their own (any number, any transport); keep the network from
letting one tenant's devices reach another's address (firewall or VLAN). The
same transport on two addresses is two listeners:

```nix
{
  imports = [ victoria-stack-module.nixosModules.victoriaStack ];
  services.victoriaStack = {
    tenants = {
      team-a.accountId = 7;
      team-b.accountId = 8;
    };
    logs.enable = true;
    logs.syslog.listeners = {
      team-a-udp = { transport = "udp"; ipAddress = "192.0.2.10"; tenant = "team-a"; };
      team-b-udp = { transport = "udp"; ipAddress = "192.0.2.11"; tenant = "team-b"; };
      team-a-tcp = { transport = "tcp"; ipAddress = "192.0.2.10"; port = 1514; tenant = "team-a"; };
      team-b-tls = {
        transport = "tls";
        ipAddress = "192.0.2.11";
        tenant = "team-b";
        certFile = "/run/secrets/syslog-b.pem";
        keyFile = "/run/secrets/syslog-b.key";
      };
    };
  };
}
```

The full example is [`examples/syslog-tenants.nix`](./examples/syslog-tenants.nix),
the design [`docs/decisions/0036`](./docs/decisions/0036-syslog-listeners-are-a-named-set.md).

```yaml
# victoria-write-tokens.yaml: one tenant per write token
tokens:
  - token: "team-a-host-secret"
    tenant: team-a
  - token: "team-b-host-secret"
    tenant: team-b
```

```yaml
# victoria-read-tokens.yaml
tokens:
  - token: "team-a-reader-secret"
    tenant: team-a                # reads team-a only
  - token: "ops-reader-secret"
    tenants: [team-a, team-b]     # the client picks; `tenants: all` lists every tenant
```

A collector host belongs to the tenant of its write token, so it needs nothing
else; it ships logs and traces only:

```nix
# a team-a host: its write token file holds team-a-host-secret (tenant team-a)
{
  imports = [ victoria-stack-module.nixosModules.victoriaCollector ];
  services.victoriaCollector = {
    logs.enable = true;
    traces.enable = true;
    writeEndpoint = "https://victoria-gateway.example.internal:8443";
    writeTokenFile = "/run/secrets/victoria-collector-write-token";
    hostType = "server";
  };
}
```

A client with a `tenants` token picks the tenant with the `AccountID` header (the
number from the table). A missing header, or an account outside the list, gets
vmauth's `400 missing route`:

```sh
curl -H "Authorization: Bearer $(cat /run/secrets/ops-reader-token)" -H "AccountID: 8" \
  --data-urlencode 'query=*' \
  https://victoria-gateway.example.internal:8443/logs/select/logsql/query
```

To let a tenant's users see only that tenant in Grafana, give the tenant its own
Grafana organisation (you create it by hand, Grafana OSS cannot provision one) and
a read token; the module then provisions the tenant's datasources into it, with
that token, through vmauth's read tier:

```nix
{
  imports = [ victoria-stack-module.nixosModules.victoriaStack ];
  services.victoriaStack.tenants.team-a = {
    accountId = 7;
    grafanaOrgId = 2;                                      # the organisation you created
    readTokenFile = "/run/secrets/grafana-team-a-token";   # also in vmauth.readTokensFile with `tenant: team-a`
  };
}
```

Create the organisation before setting `grafanaOrgId` (Grafana does not start
with a datasource for an organisation that is missing); the steps, checks and
the reason are in the
[runbook](./docs/runbooks/grafana-tenant-org.md). While a tenant has `grafanaOrgId`,
new Grafana users get the role `None` in the main organisation (no access to
the main datasources) and you add them to their tenant organisation as Viewer or
Editor; the runbook covers existing users and the limits.

Metrics follow the same tokens: vmauth sends a `tenant` token's metrics reads and
writes to that tenant's own path of the metrics cluster (`/select/<accountId>/...`,
`/insert/<accountId>/...`), and a `tenants` token picks with the same `AccountID`
header. Metrics have no project, so a tenant's `projectId` is ignored for them.
The admin password reads the default tenant's metrics.

The MCP servers work with tenant tokens: a `tenant` token reaches `/mcp/metrics`,
`/mcp/logs` and `/mcp/traces` (within its `backends`) and sees only its tenant,
because the server sends the caller's own token on to vmauth's read tier, which
stamps it; the `tenant` argument of a metrics, logs or traces tool changes nothing for it.
A `tenants` token reaches the MCP routes too and picks a listed tenant with the `tenant`
argument of any of the three servers (`1` or `1:0`; the metrics server needs the patch
`packages/mcp-victoriametrics/tenant.patch`, which the module's package carries); a missing or
unlisted tenant is vmauth's 400.

Limits: tenant tokens get none of the routes added through
`extraReadUrlMap`/`extraWriteUrlMap`; tokens without a tenant keep working and are
stamped tenant 0:0 once any tenant is declared; the admin password is not bound to
a tenant. The rules and the reasons:
[`docs/decisions/0032`](./docs/decisions/0032-tenants-in-token-files.md).

### Fleet topology

One gateway host running `victoriaStack`, N other hosts running
`victoriaCollector` with their own `hostType` and write token:
[`examples/fleet.nix`](./examples/fleet.nix).

The file is a function returning `{ gateway; collector; }`, not a module, so
`imports = [ ./fleet.nix ]` fails. Import it first and use its parts as modules.
The parts do not import the module itself; add it as shown:

```nix
# gateway host
let fleet = import ./fleet.nix { }; in
{
  imports = [
    victoria-stack-module.nixosModules.victoriaStack
    fleet.gateway
  ];
}
```

```nix
# every other host
let fleet = import ./fleet.nix { }; in
{
  imports = [
    victoria-stack-module.nixosModules.victoriaCollector
    (fleet.collector {
      hostType = "server";
      writeTokenFile = "/run/secrets/victoria-collector-write-token";
    })
  ];
}
```

The gateway sets no read tokens and no admin password, so nobody can query it
until you add `vmauth.readTokensFile` and/or `vmauth.adminPasswordFile`.

## Secrets

Every credential option is a plain file-path (`...File`) option -- this
module has no opinion about how the file got there. Secret `*File` options are
plain strings, never Nix path literals: a path literal is copied into the
world-readable Nix store at build time. Public material, such as the CA bundle
`vmauth.backendTls.caFile`, may be a path (see
[`vmauth.writeTokensFile`](./docs/options.md) for the full rule). It composes cleanly with
sops-nix's own native "one encrypted file, many individually-addressed
secrets" support (`sops.secrets."group/key".path`), or agenix, or anything
else -- see `docs/decisions/0008-agnostic-secrets-file-options.md`.

**Rotation.** A unit reads its secret files once, at start, so a replaced file
restarts it (a unit you stopped stays stopped). This also holds for sops-nix and
agenix, which publish a rotation by swapping a symlink rather than editing the
file: the module compares each file with the copy its unit loaded every minute
(`services.victoriaStack.secretCheckInterval` and
`services.victoriaCollector.secretCheckInterval`, default `"1m"`; raise it on a
host whose secrets are only edited in place), so the old secret stays in use for
at most about that long after the switch. A certificate and its key written one
after the other restart the unit once, with both: a difference is acted on after
the files have held still for 3 seconds. A `restartUnits` entry in sops-nix only
makes it immediate. See
[`docs/decisions/0038`](./docs/decisions/0038-secret-rotation-is-noticed-by-content-not-by-events.md).

## Coexisting with your own Alloy / journald-upload config

The collector takes over a few things; everything else on those services stays yours.

- **Alloy** (when `metrics` or `traces` is enabled): sets `services.alloy.enable`,
  `package` (default), `extraFlags` (appends to yours), `checkConfig = false` (default
  priority, only on nixpkgs that has the option; its build-time `alloy validate` cannot pass
  `--stability.level`, see [`docs/decisions/0037`](./docs/decisions/0037-alloy-checkconfig-off-for-the-collector-config.md)) and, when `writeTokenFile` is set,
  the unit's `LoadCredential=` (the token never goes through `environmentFile`). The generated pipeline is written to
  `environment.etc."alloy/config.alloy".text`, a text option whose definitions are
  concatenated with any text you add there. Block labels must be unique across the
  combined file, so a clash (the same `otelcol.*` or `prometheus.*` label in yours and
  ours) is only caught when Alloy loads the config at run time, not at build time.
- **systemd-journal-upload** (when `logs` is enabled): sets
  `services.journald.upload.enable` and `settings.Upload.URL` (plus the three TLS keys
  for an `https://` endpoint), so your own `Upload.URL` conflicts with it. The write token reaches the uploader through the drop-in
  `/run/systemd/journal-upload.conf.d/50-write-token.conf`, which
  `victoria-collector-journal-upload-token.service` renders before the uploader
  first starts; a changed token file re-renders it and restarts the uploader
  ([0012](./docs/decisions/0012-journal-upload-oneshot-helper.md)).

## Upgrading / breaking changes

What changed incompatibly, and what to do:

- **The collector gives up on a batch after 12 hours, not never**
  (`services.victoriaCollector.alloy.retryOnFailure.maxElapsedTime`, default
  `"12h"`, was `"0s"`). A gateway outage shorter than that loses nothing; a longer
  one now drops the oldest batches instead of retrying until the queue is full.
  Set `"0s"` to keep the old behaviour. Alloy's own default of 5 minutes (what
  `null` gives) drops the data of any longer outage.

- **Every listener is an `ipAddress` and a `port`**
  ([0041](./docs/decisions/0041-listeners-are-ip-address-and-port.md)): the
  `listenAddress = "host:port"` options are gone, with no compatibility shim.
  Write `ipAddress = "127.0.0.1"; port = 4201;` instead, on `metrics`,
  `metrics.insert`, `metrics.storage`, `logs`, `traces`, the three `mcp` blocks
  and `vmauth` (`internalListenAddress` became `pages.ipAddress` and
  `pages.port`). The address is bare (an IPv6 address needs no brackets) and a
  wildcard is `0.0.0.0` or `::`; the forms `:4201`, `[::]:4201` and `unix:` are
  gone. `vmauth.https.ipAddress`, `vmauth.http.ipAddress` and the syslog `ipAddress`
  options also take a list.
- **Metrics is a cluster**
  ([0033](./docs/decisions/0033-metrics-cluster-replaces-single-node.md)):
  `victoriametrics.service` is replaced by `vmstorage`, `vminsert` and `vmselect`
  (`vmstorage-snapshot` for snapshots). Writes straight to a backend go to
  `:4209` under `/insert/0/...`, reads to `:4201` under `/select/0/prometheus/...`;
  vmauth's client paths are unchanged. Routes you add in `extraWriteUrlMap`,
  `extraReadUrlMap` or `openIngestPaths` must point at those paths, and
  `extraFlags` is per process (`insert.extraFlags`, `storage.extraFlags`).
- **Ports renumbered** ([0017](./docs/decisions/0017-port-renumbering.md)):
  services now default to `:4201`-`:4212` (see
  [`docs/architecture.md`](./docs/architecture.md); `:4208` is vmauth's pages
  listener). Check firewalls and anything that dialled
  `:8428`/`:9428`/`:10428`/`:8880`, or pin the old ports through each `port`.
- **Writes no longer go through nginx**
  ([0025](./docs/decisions/0025-vmauth-public-write-doors.md)): point collectors'
  `writeEndpoint` at vmauth's own door (`vmauth.https` or `vmauth.http`).
- **Grafana needs a read token**
  ([0029](./docs/decisions/0029-grafana-datasources-through-vmauth-read-tier.md)):
  set `grafana.readTokenFile` and list the same token in `vmauth.readTokensFile`.
- **Entries that grant no access are skipped**
  ([0030](./docs/decisions/0030-vmauth-token-entries-warn-dont-break.md)):
  `backends: []` now means no access (it used to mean all), and an empty or
  whitespace-only token or admin password creates no user. Read the vmauth journal for the warnings.
- **`vmauth.extraFlags` is shell-escaped**
  ([0028](./docs/decisions/0028-vmauth-extra-flags-are-escaped.md)): one list
  element is one argument; remove any extra quoting you added to work around the
  old splitting.

## Escape hatches for things this module deliberately doesn't wrap

Four things have no first-class option because generic NixOS mechanisms
already cover them:

- **Systemd resource limits** (`MemoryMax`, `CPUQuota`, etc.) for the
  storage services: `systemd.services.<name>.serviceConfig` already does
  this for every NixOS service. The unit names are a stable contract you
  can target directly: `vmstorage`, `vminsert`, `vmselect`, `victorialogs`,
  `victoriatraces`, `vmauth`, `mcp-victoriametrics`, `mcp-victorialogs`, `mcp-victoriatraces`.
  For example:

  ```nix
  systemd.services.vmstorage.serviceConfig.MemoryMax = "4G";
  ```

- **Grafana datasource tuning** (which datasource is `isDefault`, custom
  `jsonData` like TLS skip-verify or scrape intervals) beyond what
  `services.victoriaStack.grafana.enable` auto-provisions:
  `services.grafana.provision.datasources.settings` is a fully generic,
  already-existing NixOS option tree this module's own datasource wiring
  is a plain (non-`mkForce`) definition against. Adding a *new* datasource
  this way merges cleanly; tweaking one of the *auto-provisioned*
  entries (VictoriaMetrics/VictoriaLogs/VictoriaTraces) needs
  `lib.mkForce` on the whole `datasources` list, since list-typed options
  don't merge per-entry -- re-declare every enabled backend's entry, and copy
  the auto entries' vmauth read-tier URL and read-token header
  ([0029](./docs/decisions/0029-grafana-datasources-through-vmauth-read-tier.md)),
  or Grafana gets 401. A new datasource must not set `isDefault = true` while
  the module's VictoriaMetrics one is also default: Grafana refuses two defaults, and
  evaluation warns naming both.

- **nginx TLS/HTTPS** (`services.victoriaStack.nginx.enable = true`):
  this module has no ACME/TLS option of its own -- `nginx`'s own real
  options already do this job well.
  `services.nginx.virtualHosts."victoria-stack"` is a stable,
  intentional extension point (docs/decisions/0022); add HTTPS directly
  on it:

  ```nix
  services.nginx.virtualHosts."victoria-stack" = {
    forceSSL = true;   # or addSSL = true to keep plain HTTP available too
    enableACME = true; # or sslCertificate/sslCertificateKey/useACMEHost
  };
  security.acme = {  # needed by enableACME
    acceptTerms = true;
    defaults.email = "admin@example.com";
  };
  ```

- **Relabelling OTLP resource attributes** (`instance`/`job` from
  `service.instance.id`/`service.name`): `metrics.insert.extraFlags` takes
  vminsert's `-relabelConfig`, which applies to the OTLP path. OTLP
  resource attributes arrive as labels with their dots kept, so the rules name
  `service.instance.id` and `service.name`. Keep the `(.+)` guard, or series without
  the attribute get an empty `instance`/`job`. Tested in `tests/relabel-otlp.nix`.

  ```nix
  services.victoriaStack.metrics.insert.extraFlags = [
    "-relabelConfig=${(pkgs.formats.yaml { }).generate "relabel.yaml" [
      { source_labels = [ "service.instance.id" ]; regex = "(.+)"; target_label = "instance"; }
      { source_labels = [ "service.name" ]; regex = "(.+)"; target_label = "job"; }
    ]}"
  ];
  ```

## Running the tests

The suite is about 630 checks (`nix flake check -L`), most of them VM or
container boots. Evaluating it in one process takes about 12 minutes (731 s
measured); a cold full `nix flake check` takes about 20 minutes. `nix run .#gate`
evaluates it in parallel instead and builds only what changed (a cold run takes
about 9 minutes on 32 threads).

```sh
nix run .#gate -- --all                    # per task: every check, fail-closed
nix run .#gate -- --list-sections          # a section = one tests/*.nix file
nix run .#gate -- --sections tenants,vmauth  # while editing: not a gate
GATE_REMOTE=builder nix run .#gate -- --all  # ship the tree to an ssh host, run there
nix flake check -L                         # per stage: the final full gate
```

`--all` exits non-zero on any evaluation error, any failed build, or if the
evaluated checks differ in number from the flake's `checks`. Tuning:
`--workers`, `--max-memory-size`, `--max-jobs 0` (build on remote builders
only), `--parallel N` (boot tests built at once). The boot tests start slowest
first, from the timings in `tests/durations.json`; refresh them from the logs of
a full run with `nix run .#update-durations -- gate.log > tests/durations.json`.
See [ADR 0034](docs/decisions/0034-parallel-evaluation-test-gate.md).

## License

MIT, see [`LICENSE`](./LICENSE).
