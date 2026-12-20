## services\.victoriaCollector\.alloy\.package



The Alloy package to use\. Defaults to pkgs\.grafana-alloy, set via mkDefault in config\.nix\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.dynamicUser

Whether Alloy runs as a systemd ` DynamicUser ` (nixpkgs’ own default
for it) or as a static ` alloy ` user and group\. A dynamic user can
only write inside its own ` StateDirectory ` (` /var/lib/alloy `), so a
` queue.directory ` outside it needs ` dynamicUser = false `: nothing
would otherwise own that directory for the dynamic user, and Alloy
would fail at run time\. With a static user the module creates the
directory for it (` manageTmpfiles `) and re-adds the sandboxing a
dynamic user implies\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.extraFlags



Extra command-line flags passed straight through to Alloy\.



*Type:*
list of string



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.manageTmpfiles



With ` dynamicUser = false `, whether this module creates
` queue.directory ` (mode 0750, owned by ` alloy `) on every boot via
` systemd.tmpfiles.rules `\. The directory is only created when it is
outside ` /var/lib/alloy `: inside it, the unit’s own ` StateDirectory `
already covers it\. Set to ` false ` to manage a directory outside it
yourself\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.retryOnFailure\.initialInterval



` otelcol.exporter.otlphttp `’s ` retry_on_failure.initial_interval `
on both the metrics and traces exporters\. ` null ` (the default)
omits the block entirely, matching Alloy’s own default (` 5s `)\.



*Type:*
null or string matching the pattern (\[0-9]+(ns|us|ms|s|m|h))+



*Default:*

```nix
null
```



*Example:*

```nix
"5s"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.retryOnFailure\.maxElapsedTime



` otelcol.exporter.otlphttp `’s
` retry_on_failure.max_elapsed_time ` – how long a gateway
outage can last before Alloy gives up on a batch and drops it\.
With the default ` "12h" ` a batch keeps retrying for twelve hours,
so an outage shorter than that loses nothing: the disk-backed
` queue ` holds the data and it is delivered, with its original
timestamps, once the gateway is back\. Alloy’s own default is ` 5m `,
after which it logs “Dropping data … no more retries left” even
though the queue still has room, and the queue then drains by
dropping – a long outage loses nearly everything sent during it\.

To never drop data because of how long the outage lasts, set
` "0s" `: a batch then retries until the gateway is back, and the
queue size (` queue.maxSizeBytes `, per exporter) is the only limit\.
When the queue is full Alloy rejects the newest data and keeps
what is already queued\. Set a shorter duration to give up sooner,
or ` null ` to omit the setting (Alloy’s own ` 5m `)\.

The window is only as long as the queue lasts: twelve hours of a
host’s data must fit in ` queue.maxSizeBytes `, or the newest data
is rejected before the twelve hours are up\.

Only some failures are retried: the exporter treats a 401, 403,
413 or 500 answer as a permanent error and drops that batch at
once (logged as “Dropping data … Permanent error”), whatever this
setting says – so a wrong or rotated-away ` writeTokenFile ` token
loses data from the very first batch\. 429 and 503 answers are
retried until this time has passed\.



*Type:*
null or string matching the pattern (\[0-9]+(ns|us|ms|s|m|h))+



*Default:*

```nix
"12h"
```



*Example:*

```nix
"0s"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.retryOnFailure\.maxInterval



` otelcol.exporter.otlphttp `’s ` retry_on_failure.max_interval `\.
` null ` (the default) omits the block entirely, matching
Alloy’s own default (` 30s `)\.



*Type:*
null or string matching the pattern (\[0-9]+(ns|us|ms|s|m|h))+



*Default:*

```nix
null
```



*Example:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.suppressDynamicUserWarning



Silence the build-time warning for a dynamic user with a
` queue.directory ` outside ` /var/lib/alloy ` (use once you have made
that directory writable for Alloy’s runtime user yourself)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.tlsCaFile



CA bundle for verifying the gateway’s own server certificate on
Alloy’s OTLP exporters specifically (` otelcol.exporter.otlphttp `’s
` tls.ca_file `) – a separate knob from ` trustedCertificateFile `
below, which only covers journald-upload’s own HTTPS case (a
different, non-Alloy code path)\. ` null ` (the default) omits the
block entirely, matching Alloy’s own default (system CA trust)\.
Must not contain whitespace or ` % ` (it reaches
` LoadCredential= `); the build fails otherwise\.



*Type:*
null or absolute path



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.alloy\.tlsInsecureSkipVerify



Skip TLS verification on Alloy’s OTLP exporters
(` otelcol.exporter.otlphttp `’s ` tls.insecure_skip_verify `)\.
` false ` (the default) omits the setting entirely, matching
Alloy’s own default\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.hostType



A free-form label promoted onto every metric AND trace this host
ships, as the ` host_type ` label (` {host_type="server"} ` in a
query; series stored by older versions carry ` host.type `
instead) – restricted to ` [A-Za-z0-9_.-]+ ` so it can
never break the generated Alloy config syntax it’s embedded in\.
Not an enum beyond that restriction – this module has no opinion
about what values are meaningful; that’s entirely a property of
whatever alerting rules the consumer writes on top (this module
only gets the label onto the data)\. NOT applied to logs: that
path goes through systemd-journal-upload directly, with no Alloy
pipeline to attach the label in, so it may be omitted when only
` logs.enable ` is set; it is required whenever ` metrics.enable ` or
` traces.enable ` is\.



*Type:*
null or string matching the pattern \[A-Za-z0-9_\.-]+



*Default:*

```nix
null
```



*Example:*

```nix
"server"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.journaldWriteEndpoint



Overrides ` writeEndpoint ` for journald-upload specifically\. ` null `
(the default) means “same as ` writeEndpoint `”\. Only needs setting
when the two must differ, e\.g\. an HTTPS mount for Alloy’s own OTLP
traffic vs\. a separate plain-HTTP mount for journald uploads
specifically (systemd/systemd\#39166 – an HTTP/2-only buffer bug in
systemd-journal-upload with no code-level fix as of this writing;
removing TLS/ALPN/h2 from just this one hop is the only real lever)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.logs\.enable



Whether to enable shipping this host’s journal (via systemd-journal-upload) to a victoriaStack gateway\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.metrics\.enable



Whether to enable shipping this host’s metrics (via Alloy/OTLP) to a victoriaStack gateway\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.metrics\.disabledCollectors



node_exporter collectors to disable – e\.g\. an expensive one on a
resource-constrained host\. Takes precedence over ` extraCollectors `
if a name appears in both (Alloy’s own ` disable_collectors `
semantics)\. ` [ ] ` (the default) changes nothing\.



*Type:*
list of string matching the pattern \[a-z0-9_]+



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "hwmon"
  "zfs"
]
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.metrics\.extraCollectors



Extra node_exporter collectors to enable, on top of
node_exporter’s own default-enabled set (see the “Collectors
list” table in Alloy’s ` prometheus.exporter.unix ` docs for what
that is) plus this module’s own always-on ` systemd ` collector\.
` [ ] ` (the default) changes nothing\.

Alloy ignores a collector name it does not know without an error, so
a misspelt name does nothing: check that the metrics you expect
actually appear\.



*Type:*
list of string matching the pattern \[a-z0-9_]+



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "processes"
  "textfile"
]
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.metrics\.scrapeInterval



Overrides Alloy’s own ` prometheus.scrape ` default (60s) for the
host-metrics scrape job\. ` null ` (the default) omits the argument
entirely, matching Alloy’s upstream default\. Must be longer than zero\.
Below 10s the module also sets ` scrape_timeout ` to the interval:
Alloy’s own 10s timeout default makes it exit at start when it
exceeds the interval\.



*Type:*
null or string matching the pattern (\[0-9]+(ns|us|ms|s|m|h))+



*Default:*

```nix
null
```



*Example:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.queue\.directory



Directory Alloy’s disk-backed write-back queue is stored in\. Must not
contain whitespace or ` % ` (it reaches ` ReadWritePaths= ` and a
tmpfiles rule); the build fails otherwise\.



*Type:*
absolute path



*Default:*

```nix
/var/lib/alloy/queue
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.queue\.maxSizeBytes



Size cap for Alloy’s disk-backed write-back queue, so a gateway
outage doesn’t silently drop everything past the small in-memory
default\. The cap applies to EACH exporter separately (metrics and
traces each get this much)\. When a queue is full Alloy rejects the
newest data (“Rejecting data\. sending queue is full”) and keeps what
is already queued\.

The cap must hold at least one whole batch: a cap smaller than a
single batch rejects every export without delivering anything\. One
metrics batch measured 0\.32-0\.51 MB in a minimal test VM (caps of
60000 and 400000 delivered nothing there, 1000000 did) and grows
with the host (CPUs, disks, network interfaces, systemd units), so
a value below 4194304 (4 MiB) draws a build-time warning\. A
constrained edge device may still want a small cap once it has
checked that data arrives\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
1073741824
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.secretCheckInterval



How often the write token the collector’s units loaded (Alloy’s and the journal uploader’s) secret files are compared with the copy the running
unit loaded, restarting the unit when they differ
(docs/decisions/0038)\. It is the longest a replaced secret stays in use
when the secrets manager publishes a rotation by swapping a symlink
(sops-nix, agenix); an edit in place is noticed at once by a path unit,
whatever this is set to\.

The timer exists only for a unit that has secret files, so a host with
none runs nothing\. On a host whose secrets are only ever edited in
place, raise it (` "10m" `, ` "1h" `): each run is one small oneshot of a
few ` cmp ` calls\. One check runs a minute after boot whatever this is\.

A difference is only acted on once the files have stopped changing for
3 seconds, so a certificate and its key written one after the other
restart the unit once, with both\. A longer gap between the files is not
covered\.

Format: one or more whole numbers with a unit of ` s `, ` m ` or ` h `
(` 90s `, ` 10m `, ` 1h30m `) of at most 6 digits each; zero is not allowed\.



*Type:*
string matching the pattern (\[0-9]{1,6}\[smh])+



*Default:*

```nix
"1m"
```



*Example:*

```nix
"10m"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.traces\.enable



Whether to enable shipping traces (via Alloy/OTLP) to a victoriaStack gateway\. Also
stands up a local OTLP receiver for host-local apps that already
speak OTLP – tied 1:1 to this toggle, since a receiver with nowhere
to forward collected spans is a dead end (see
docs/decisions/0002-opt-in-everything\.md’s same reasoning applied
here)\.
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.traces\.receiver\.grpcPort



Port of the local OTLP/gRPC receiver ` traces.enable ` stands up (loopback
only, for apps on this host)\. Change it when 4317 is already taken\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
4317
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.traces\.receiver\.httpPort



Port of the local OTLP/HTTP receiver (loopback only)\. Change it when 4318
is already taken\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
4318
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.trustedCertificateFile



CA bundle used to verify the gateway’s own server certificate for
journald-upload’s HTTPS case\. Defaults to the system’s normal CA
bundle\. Must not contain whitespace or ` % ` (it reaches
` LoadCredential= `); the build fails otherwise\.



*Type:*
absolute path



*Default:*

```nix
/etc/ssl/certs/ca-certificates.crt
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.writeEndpoint



Base URL of the victoriaStack vmauth gateway’s write/ingest paths\.
Carries its own scheme (http/https) – not assumed here, since
consumers differ (plain HTTP over a trusted LAN vs\. HTTPS over a
tailnet)\. Must start with ` http:// ` or ` https:// ` and carry no
query string or fragment (` ? `, ` # `): the module appends its own paths\.
Required whenever ` metrics.enable ` or ` traces.enable ` is set, and for
` logs.enable ` unless ` journaldWriteEndpoint ` is set\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"https://victoria-stack.example.com:8443"
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaCollector\.writeTokenFile



Path (as a plain string, NOT a Nix path literal – interpolating a
real Nix path forces a Nix-store copy at eval time, which either
crashes if the file doesn’t exist yet on the build machine, the
normal case, since it lands at runtime via LoadCredential= (see
docs/decisions/0008/0020), or leaks the plaintext secret into the
world-readable store if it does) to a file containing exactly one
bearer token (no YAML structure needed at this end – that’s
vmauth’s own ` writeTokensFile ` list on the gateway side)
authorizing this host’s write traffic\. Required whenever the
gateway’s own ` requireAuthForWrites ` is ` true ` (the default)\.
Must be an absolute path with no whitespace or ` % `; the build
fails otherwise\.

The file may appear after boot: until it exists Alloy’s start is skipped
and the log uploader’s token render fails, and a path unit then starts
them\.
Replacing the file restarts them the same way (a unit stopped on purpose
stays stopped), because each reads a copy taken at its start\. Unsent data
waits in the disk queue meanwhile\. No ` restartUnits ` entry is needed\.
A file that is empty or has several lines fails the start with a message
naming this option; correcting the file starts Alloy and the log
uploader again\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaCollector/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaCollector/options.nix)



## services\.victoriaStack\.grafana\.enable



Whether to enable Grafana datasource provisioning for whichever of metrics/logs/traces
is enabled\. Configures services\.grafana only for the datasources (and
the ` declarativePlugins ` the datasources need: the VictoriaMetrics ones
and, from Grafana 13\.2, ` jaeger ` for traces) and,
when ` nginx.enable ` is on, a default ` root_url ` for the ` /grafana/ `
sub-path; users and passwords are left to the consumer\. It also gives
the grafana unit the read token (` LoadCredential `, ` ExecStartPre `) and
adds a unit that restarts Grafana when the token file changes\. The
datasources go through vmauth’s read tier, never straight to a
backend, so a Grafana Viewer can read but not write or delete\. Needs
` vmauth.enable ` and ` readTokenFile ` – see
docs/decisions/0029-grafana-datasources-through-vmauth-read-tier\.md
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.grafana\.readTokenFile



Path (as a plain string – see ` vmauth.writeTokensFile `’s
description for why not a Nix path literal) to a file holding ONE
bearer token, the credential Grafana’s datasources send to vmauth\.
Required when ` grafana.enable ` is on and at least one of
` metrics `/` logs `/` traces ` is enabled\.

The same token must also be listed in ` vmauth.readTokensFile `;
this module does not add it for you, so a mismatch makes every
datasource query fail with 401 (closed, never open)\. Keep it
separate from your other read tokens, so it can be rotated alone\.

The file is delivered to Grafana’s unit with systemd
` LoadCredential= `, so it need not be readable by the ` grafana `
user\.

Writing this file, or renaming a new file over it, restarts Grafana automatically,
since Grafana reads the token only at start\. A secrets manager that instead
swaps a symlinked directory (sops-nix) does not trigger that watch, so it
must restart ` grafana.service ` itself: with sops-nix, list it in the
secret’s ` restartUnits `\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.enable



Whether to enable victorialogs\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.package



The victoria-logs package to use\. Defaults to pkgs\.victorialogs\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.dataDir



Directory the victoria-logs binary stores its data in
(` -storageDataPath `)\. Changing this away from the default
` /var/lib/victorialogs ` – e\.g\. to point at an externally-mounted
dataset – requires ` dynamicUser = false ` (static user); see
` suppressDynamicUserWarning ` and
docs/decisions/0009-dynamicuser-warning-not-assertion\.md for why
this is a warning, not a hard assertion\.

Only letters, digits and ` . _ / - ` are allowed (an absolute path
with no space, ` % ` or quote); anything else fails the build for
an enabled service, since the path is written into unit files\.



*Type:*
absolute path



*Default:*

```nix
/var/lib/victorialogs
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.dynamicUser



Whether to run victoria-logs under a systemd ` DynamicUser `
(nixpkgs’ own default behavior for these binaries) or a static,
stable system user\. ` DynamicUser `’s ` StateDirectory ` handling
tries to migrate a pre-existing ` dataDir ` into a private
DynamicUser-managed copy on every start, which fails outright
(“Device or resource busy”) once ` dataDir ` is itself an
externally-managed mount (e\.g\. a ZFS dataset) – confirmed on two
independent real deployments\. Set this to ` false ` whenever
` dataDir ` is not the default ` /var/lib/victorialogs ` path\.

Changing this on a host that already holds data strands that data:
under ` DynamicUser ` it lives in the root-only
` /var/lib/private/<unit> `, which the static user cannot reach, and
this module does not move it\. Follow
docs/runbooks/dynamicuser-migration\.md before or right after the
switch\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.extraFlags



Extra command-line flags passed straight through to victoria-logs,
for anything not worth promoting to its own typed option\.

Flags that change addressing or auth (` -http.pathPrefix* `, ` -tls* `,
` -httpAuth.* `, ` -httpListenAddr.* `) are rejected at build time: the module’s
readiness check and self-push use plain http on the known address and path\.
Put nginx in front of the service instead\.

While ` snapshots.enable ` is true, the flag that makes the snapshot
endpoint demand a key (` -snapshotAuthKey ` on VictoriaMetrics,
` -partitionManageAuthKey ` on VictoriaLogs and VictoriaTraces) is
rejected at build time too: the snapshot timer sends no key, so it
would fail every run\. Drop the flag, or disable ` snapshots.enable ` and
take snapshots yourself\.

The syslog listeners (the ` syslog.udp ` / ` syslog.tcp ` / ` syslog.tls ` slots
and ` syslog.listeners `) own the ` -syslog.listenAddr.* `,
` -syslog.extraFields.* ` and ` -syslog.tenantID.* ` arrays of their transport (and the
` -syslog.tls `, ` -syslog.tlsCertFile ` and ` -syslog.tlsKeyFile ` arrays
while a tcp or a tls listener exists): those arrays are positional with
the listeners, so a flag of the same array here is rejected at build
time\. Every other ` -syslog.* ` flag, and the ` unix ` transport, can be
passed here freely\.

The listeners of one transport are the entries of its arrays in order
(the slots first, then the ` listeners ` by name; ` tls ` is tcp), so a
` -syslog.<name>.tcp ` flag given once (` streamFields `,
` compressMethod `, …) applies to the first listener only and the others
keep the default; with more than one listener of the transport evaluation
warns about it\. Give such a flag once per listener, in that order
(a blank value means the default)\.

A unix socket is not a listener (and the module does not test it): pass
` -syslog.listenAddr.unix=/run/victorialogs/syslog.sock ` here
(` unixgram:/run/victorialogs/syslog.sock ` for datagrams) and give the
unit a runtime folder yourself,
` systemd.services.victorialogs.serviceConfig.RuntimeDirectory = "victorialogs"; `\.
Mind these:

 - The unit has a private ` /tmp ` and a read-only file system apart from its
   data and runtime folders, so the socket must live in the runtime folder\.
 - The path must stay short (about 107 characters at most)\.
 - The socket’s mode is ` 0777 ` minus the unit’s ` UMask ` (default ` 0022 `),
   so by default only the unit’s own user can write to it\. Other programs
   can write only with ` UMask = "0000" `, which makes the socket
   world-writable\.
 - After a hard kill a stale socket file blocks the next start, unless the
   socket lives in ` RuntimeDirectory `, which systemd empties when the unit
   stops\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-search.maxUniqueTimeseries=300000"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.ipAddress



Address victoria-logs binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only – ` services.victoriaStack.vmauth ` is the
sanctioned way to reach it from outside this host\. Set ` 0.0.0.0 ` to
bypass vmauth entirely and expose it directly, if that is deliberately
what you want\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.manageTmpfiles



Whether this module re-asserts ` dataDir `’s ownership/mode (via
` systemd.tmpfiles.rules `) on every boot, when ` dynamicUser = false ` (the static-user branch)\. The default is self-healing:
it catches drift or manual mistakes automatically, which is
central to why the static-user path works at all for an
externally-managed mount (docs/decisions/0001)\. Set to ` false `
to manage the directory’s ownership/mode entirely yourself
outside this module – a plain escape hatch for a real reason
this module can’t anticipate, not a config mismatch, so there is
deliberately no warning attached to disabling it\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.enable



Whether to enable an MCP (Model Context Protocol) server fronting this victorialogs instance\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.package



The mcp-victorialogs package to use\. Defaults to this flake’s own packages\.mcp-victorialogs\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.disabledTools



` MCP_DISABLED_TOOLS ` – identical across all three
mcp-victoria\* binaries (a comma-separated list
on the wire; this option takes a real Nix list and joins it)\.
` [ ] ` (the default) adds nothing beyond what the binary
disables on its own and what this module disables by default:
tools that show other users’ query text or call endpoints outside
vmauth’s read allow-list (` flags ` for logs; ` active_queries `,
` top_queries `, ` tsdb_status `, ` alerts `, ` rules `,
` metric_statistics ` and ` prettify_query ` for metrics; none for
traces; docs/decisions/0023)\. There is no option to un-hide the
default set\. Each binary’s
own README documents its available tool names – e\.g\.
` documentation ` disables an embedded vector-database tool
that’s otherwise the dominant source of that MCP server’s
resource usage\.

metrics’ own binary (unlike logs/traces) hardcodes 6 tools
disabled by default when this is left entirely unset –
including ` test_rules `, which WRITES synthetic series into
the live instance\.
Setting this option for metrics is always additive on top
of that upstream default set (mcp\.nix unions the two), never
a replacement for it – so the ` example ` above genuinely
disables only ` documentation `, it does not silently
re-enable ` test_rules `/` export `/` flags `/etc\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "documentation"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.ipAddress



Address the MCP server binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only
(reach it via ` services.victoriaStack.vmauth `’s own ` /mcp/* `
routing); override to expose it directly if you really want
that\. Requires this service’s own ` enable = true ` – there is
nothing for the MCP server to proxy to otherwise (see
docs/decisions/0002-opt-in-everything\.md)\. The MCP server also
requires ` vmauth.enable = true `: it reaches its backend only
through vmauth\.

The MCP server has no authentication of its own (a session and the
tool list are open to anyone who can reach the port; every tool
call needs a valid token, see below), so an address beyond
loopback warns (silence it with
` suppressExposureWarning `)\. The port must be 1024 or above: the unit has no capability to bind a privileged port\.

The MCP servers forward the caller’s own
` Authorization ` header to vmauth’s read tier, so the caller’s
token tier, backend scope and the closed endpoint allow-list
(docs/decisions/0021) apply to every tool call\. A tool whose
backend endpoint is outside that list fails with vmauth’s
` 400 missing route `; the module hides the ones that always do
(` alerts `, ` rules `, ` prettify_query `, ` metric_statistics `)\. A request without a valid token (for
example one sent straight to this listener) is answered with
vmauth’s 401 by the tool call\.

When reached through vmauth (e\.g\. ` /mcp/metrics `,
` /mcp/logs `, ` /mcp/traces `): request it with NO trailing
slash – vmauth strips exactly 2 path parts before
forwarding, which only lands on the MCP binary’s own fixed
` /mcp ` path (not ` /mcp/ `) when the original request has none
either\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.logFormat



` MCP_LOG_FORMAT ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` text `)\.



*Type:*
null or one of “text”, “json”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.logLevel



` MCP_LOG_LEVEL ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` info `)\.



*Type:*
null or one of “debug”, “info”, “warn”, “error”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.port



Port the MCP server binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4206
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.mcp\.suppressExposureWarning



Silences the evaluation warning that the MCP server listens beyond
loopback with no authentication (see ` ipAddress `)\. Set it once
you have confirmed that a firewall or a trusted network restricts
who can reach the port; same idea as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.port



Port victoria-logs binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4202
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.retentionMaxDiskSpaceUsageBytes



` -retention.maxDiskSpaceUsageBytes ` – the maximum disk space
victoria-logs may use at ` dataDir ` before older per-day
partitions are dropped, in addition to ` retentionPeriod `\.
Mutually exclusive with ` retentionMaxDiskUsagePercent `\. ` null `
(the default) omits the flag\.



*Type:*
null or string matching the pattern \[0-9]+(\\\.\[0-9]+)?(\[KMGT]i?B)?



*Default:*

```nix
null
```



*Example:*

```nix
"500GB"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.retentionMaxDiskUsagePercent



` -retention.maxDiskUsagePercent ` – like
` retentionMaxDiskSpaceUsageBytes `, but as a percentage of the
filesystem holding ` dataDir `\. Mutually exclusive with it\.
` null ` (the default) omits the flag\.



*Type:*
null or integer between 1 and 100 (both inclusive)



*Default:*

```nix
null
```



*Example:*

```nix
80
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.retentionPeriod



How long to retain data for\. ` null ` (the default) means
whatever victoria-logs itself does when the flag is omitted
entirely (a 7 day default for this binary, NOT unbounded) – matching
upstream’s own default rather than imposing an opinionated one\.

The minimum is 1 day: a shorter value (` 1h `, ` 23h `, ` 0 `) makes
victoria-logs refuse to start, and evaluation warns about it\. A bare
number means months, so ` 1 ` is one month, not one day\.

The maximum is 1200 months (a month counts as 31 days): a longer
value (` 1201 `, ` 37231d `) makes victoria-logs refuse to start, and
evaluation warns about it\. At most 10 digits before and 9 after the
decimal point are accepted\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
null
```



*Example:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.selfMonitoring\.enable



Whether victoria-logs pushes its own ` /metrics ` page into the local
VictoriaMetrics instance\. The push goes straight to vminsert’s address
(` metrics.insert.ipAddress ` and ` .port `, tenant 0), not through vmauth\.

 - On by default whenever ` services.victoriaStack.metrics.enable ` is
   true (there is then a database to push into)\.
 - Off by default when the metrics database is not enabled on this
   host, so logs-only or traces-only setups need no change\.
 - Set it to ` false ` to opt a service out\. Setting it to ` true `
   without ` metrics.enable ` is an error: there is nothing to push to\.



*Type:*
boolean



*Default:*

```nix
config.services.victoriaStack.metrics.enable
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.selfMonitoring\.interval



How often victoria-logs pushes its own metrics (` -pushmetrics.interval `)\.
Only used when ` selfMonitoring.enable ` is true\. The series carry a
` job ` label naming the service, so the services stay apart, and an
` instance ` label with the host name (` networking.hostName `), which the
upstream VictoriaMetrics dashboards select on\.



*Type:*
string matching the pattern (\[0-9]+(ms|s|m|h))+



*Default:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.snapshots\.enable



Whether to enable periodic on-disk snapshot creation (a systemd timer calling victoria-logs’s own snapshot API)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.snapshots\.maxAge



` -snapshotsMaxAge ` – the binary itself prunes snapshots older
than this (not the ` schedule ` timer, which only creates them)\.
Same format as ` retentionPeriod `: a number with one optional
unit (` s `, ` h `, ` d `, ` w `, ` M `, ` y `; a bare number is months),
or several ` s `/` h `/` d `/` w ` parts such as ` 1d12h `; ` 0 ` disables
pruning\.
` null ` disables automatic pruning (it passes
` -snapshotsMaxAge=0 `; leaving the flag out would keep each
binary’s own 3d default): snapshots then accumulate under ` dataDir ` until deleted
through the service’s own snapshot-delete API (never with
` rm `/` cp `/` rsync ` – snapshots are hard links into live data,
and touching them directly can corrupt them)\.

Only takes effect while ` snapshots.enable ` is true\.

NOTE: a snapshot never leaves this host’s disk\. It protects
against logical data loss (a bad query, an operator mistake),
NOT disk failure – shipping one off-host needs VictoriaMetrics’
separate ` vmbackup ` tool, which this option does not wire up\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.snapshots\.schedule



systemd ` OnCalendar ` expression for how often to create a
snapshot\. ` daily ` is systemd’s own shorthand for midnight\.

A run is skipped (not failed) while the service is not active, and
never starts it: stopping the service to restore or copy ` dataDir `
stays in force across timer runs, including the catch-up run at
boot\. A skipped run is not retried before the next ` schedule ` time\.



*Type:*
string



*Default:*

```nix
"daily"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.startupTimeout



How long the unit’s readiness probe waits for a running victoria-logs
to answer before the start counts as failed\. systemd’s ` TimeoutStartSec ` is
derived from it, always one minute longer, so systemd never kills the
unit before its own probe gives up\.

Raise it when opening the data directory is slow (a slow disk, a very
large data directory): a value too low kills a slow but healthy start
and the unit restart-loops\. It only bounds how long a live but unready
process is waited for: a process that exits during start fails the
start at once, whatever this is set to\.

Format: one or more whole numbers with a unit of ` s `, ` m ` or ` h `
(` 90s `, ` 5m `, ` 1h30m `) of at most 6 digits each; zero is not
allowed\.



*Type:*
string matching the pattern (\[0-9]{1,6}\[smh])+



*Default:*

```nix
"5m"
```



*Example:*

```nix
"20m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.suppressDynamicUserWarning



Silence the build-time warning emitted when ` dataDir ` has been
customized away from ` /var/lib/... ` while ` dynamicUser ` is still
` true `\. Use once you’ve deliberately confirmed this combination
is what you want (it almost never is – see ` dynamicUser `’s own
description)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners



Named syslog listeners of VictoriaLogs: any number, each with its own
address, port and tenant, e\.g\. one address per tenant with the same
transport\. The attribute name is the listener’s name (lower-case
letters, digits and hyphens, at most 63 characters; it also names the
listener’s TLS credentials, and it must differ from the name of an
enabled slot: ` udp `, ` tcp `, ` tls `)\.

The ` udp `, ` tcp ` and ` tls ` slots are shorthand for three of these:
both feed one ordered list, the slots first, then the listeners by
name, and the same configuration written either way renders the same
unit\. The order is the position of a listener in VictoriaLogs’
positional ` -syslog.* ` arrays, which the module generates from that
one list, so they cannot drift apart\.

Syslog has no authentication and bypasses vmauth, so the listener a
packet reaches is the only thing that decides its tenant: keep each
tenant’s devices on their own address (firewall or VLAN)\. See
docs/decisions/0036-syslog-listeners-are-a-named-set\.md\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```



*Example:*

```nix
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

```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.certFile



Path (plain string; see ` vmauth.writeTokensFile `) to the PEM
certificate chain of this listener\. Set together with ` keyFile `;
required when ` transport ` is ` tls `, and only valid then\. Staged through systemd
` LoadCredential= `, so it never enters the Nix store and the unit’s
dynamic user needs no access to the file\.

TLS only encrypts: VictoriaLogs has no client-certificate option for
syslog, so a client with no certificate is accepted, and the
minimum version is TLS 1\.3 (` -syslog.tlsMinVersion=TLS12 ` in
` extraFlags ` allows older devices)\.

Writing this file, or renaming a new file over it, restarts VictoriaLogs automatically,
since the unit reads a copy made at start\. A secrets manager that instead
swaps a symlinked directory (sops-nix) does not trigger that watch, so it
must restart ` victorialogs.service ` itself: with sops-nix, list it in the
secret’s ` restartUnits `\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.extraFields



Fields added to every entry received on this listener
(` -syslog.extraFields.* `)\. The default labels everything ` source=syslog `;
override ` source ` or add fields as needed\. ` { } ` adds nothing\.



*Type:*
attribute set of string



*Default:*

```nix
{
  source = "syslog";
}
```



*Example:*

```nix
{
  site = "lab";
  source = "router";
}
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.ipAddress



Address, or list of addresses, the listener binds; each address is a
listener of its own on ` port `, with the same settings otherwise (fields,
tenant, certificate)\. Required, with no
default so that nothing opens by accident\. ` 0.0.0.0 ` or ` :: ` accept
syslog from every network the host is on\. An IPv6 address (contains
` : `) is bracketed automatically and the unit is started with
` -enableTCP6 `\.

VictoriaLogs’ syslog ingestion has NO authentication: anyone who can
reach the port can write log lines, claim any hostname or program name,
and create new streams (each distinct hostname/app_name/proc_id
combination is one)\. Bind a specific address and restrict who can
reach the port with a firewall\. Evaluation warns about a listener on a
non-loopback address (see ` suppressExposureWarning `), which also sends the logs unencrypted unless the transport is ` tls `\.



*Type:*
null or ((non-empty (list of string)) or string convertible to it)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "192.0.2.10"
  "192.0.2.11"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.keyFile



Path (plain string) to the PEM private key matching ` certFile `\.

Writing this file, or renaming a new file over it, restarts VictoriaLogs automatically,
since the unit reads a copy made at start\. A secrets manager that instead
swaps a symlinked directory (sops-nix) does not trigger that watch, so it
must restart ` victorialogs.service ` itself: with sops-nix, list it in the
secret’s ` restartUnits `\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.openFirewall



Whether to open the listener’s port in the NixOS firewall
(` networking.firewall.allowedUDPPorts ` for udp, ` allowedTCPPorts ` for tcp and tls) for every interface\. Off by
default, since the listener has no authentication: open it only where
every host that can reach the port may write logs, or restrict it with
your own firewall rules instead\. It does not change the address the
listener binds\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.port



Port of the listener\. A port below 1024 gives the VictoriaLogs unit
` CAP_NET_BIND_SERVICE ` (and turns off ` PrivateUsers `, since a
capability inside a user namespace does not count for binding); the
unit keeps its empty capability set otherwise\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*
` 514 ` for ` udp ` and ` tcp `, ` 6514 ` for ` tls `

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.suppressExposureWarning



Silences the evaluation warning that this listener accepts unauthenticated syslog (unencrypted unless the transport is ` tls `) from the network
(an address other than loopback)\. Set it once you have confirmed that a
firewall or a trusted network restricts who can reach the port; same idea
as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.tenant



Name of the tenant (` services.victoriaStack.tenants.<name> `) every
entry received on this listener is stored under
(` -syslog.tenantID.* `)\. ` null ` keeps the default tenant 0:0\.

Syslog does not pass through vmauth, so this is the ONLY place the
tenant of a device’s logs is decided: the sender cannot choose it, and
every device that sends to this listener lands in this tenant\. Give
devices of different tenants their own listener (their own address or
port; ` syslog.listeners ` holds as many as needed)\.
A name that is not a declared tenant is a build error\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"lab"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.listeners\.\<name>\.transport



What the listener speaks: ` udp `, ` tcp `, or ` tls ` (tcp with TLS,
RFC 5425; needs ` certFile ` and ` keyFile `)\. No default: the
choice decides what an operator expects to be exposed\.



*Type:*
one of “udp”, “tcp”, “tls”



*Example:*

```nix
"udp"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.enable



Whether to enable the tcp syslog listener of VictoriaLogs\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.extraFields



Fields added to every entry received on this listener
(` -syslog.extraFields.* `)\. The default labels everything ` source=syslog `;
override ` source ` or add fields as needed\. ` { } ` adds nothing\.



*Type:*
attribute set of string



*Default:*

```nix
{
  source = "syslog";
}
```



*Example:*

```nix
{
  site = "lab";
  source = "router";
}
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.ipAddress



Address, or list of addresses, the listener binds; each address is a
listener of its own on ` port `, with the same settings otherwise (fields,
tenant, certificate)\. Required once the slot is enabled, with no
default so that nothing opens by accident\. ` 0.0.0.0 ` or ` :: ` accept
syslog from every network the host is on\. An IPv6 address (contains
` : `) is bracketed automatically and the unit is started with
` -enableTCP6 `\.

VictoriaLogs’ syslog ingestion has NO authentication: anyone who can
reach the port can write log lines, claim any hostname or program name,
and create new streams (each distinct hostname/app_name/proc_id
combination is one)\. Bind a specific address and restrict who can
reach the port with a firewall\. Evaluation warns about a listener on a
non-loopback address (see ` suppressExposureWarning `), which also sends the logs unencrypted\.



*Type:*
null or ((non-empty (list of string)) or string convertible to it)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "192.0.2.10"
  "192.0.2.11"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.openFirewall



Whether to open the listener’s port in the NixOS firewall
(` networking.firewall.allowedTCPPorts `) for every interface\. Off by
default, since the listener has no authentication: open it only where
every host that can reach the port may write logs, or restrict it with
your own firewall rules instead\. It does not change the address the
listener binds\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.port



Port of the listener\. A port below 1024 gives the VictoriaLogs unit
` CAP_NET_BIND_SERVICE ` (and turns off ` PrivateUsers `, since a
capability inside a user namespace does not count for binding); the
unit keeps its empty capability set otherwise\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
514
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.suppressExposureWarning



Silences the evaluation warning that this listener accepts unencrypted, unauthenticated syslog from the network
(an address other than loopback)\. Set it once you have confirmed that a
firewall or a trusted network restricts who can reach the port; same idea
as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tcp\.tenant



Name of the tenant (` services.victoriaStack.tenants.<name> `) every
entry received on this listener is stored under
(` -syslog.tenantID.* `)\. ` null ` keeps the default tenant 0:0\.

Syslog does not pass through vmauth, so this is the ONLY place the
tenant of a device’s logs is decided: the sender cannot choose it, and
every device that sends to this listener lands in this tenant\. Give
devices of different tenants their own listener (their own address or
port; ` syslog.listeners ` holds as many as needed)\.
A name that is not a declared tenant is a build error\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"lab"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.enable



Whether to enable the TLS syslog listener of VictoriaLogs\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.certFile



Path (plain string; see ` vmauth.writeTokensFile `) to the PEM
certificate chain of the ` tls ` listener\. Set together with ` keyFile `;
required while the slot is enabled\. Staged through systemd
` LoadCredential= `, so it never enters the Nix store and the unit’s
dynamic user needs no access to the file\.

TLS only encrypts: VictoriaLogs has no client-certificate option for
syslog, so a client with no certificate is accepted, and the
minimum version is TLS 1\.3 (` -syslog.tlsMinVersion=TLS12 ` in
` extraFlags ` allows older devices)\.

Writing this file, or renaming a new file over it, restarts VictoriaLogs automatically,
since the unit reads a copy made at start\. A secrets manager that instead
swaps a symlinked directory (sops-nix) does not trigger that watch, so it
must restart ` victorialogs.service ` itself: with sops-nix, list it in the
secret’s ` restartUnits `\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.extraFields



Fields added to every entry received on this listener
(` -syslog.extraFields.* `)\. The default labels everything ` source=syslog `;
override ` source ` or add fields as needed\. ` { } ` adds nothing\.



*Type:*
attribute set of string



*Default:*

```nix
{
  source = "syslog";
}
```



*Example:*

```nix
{
  site = "lab";
  source = "router";
}
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.ipAddress



Address, or list of addresses, the listener binds; each address is a
listener of its own on ` port `, with the same settings otherwise (fields,
tenant, certificate)\. Required once the slot is enabled, with no
default so that nothing opens by accident\. ` 0.0.0.0 ` or ` :: ` accept
syslog from every network the host is on\. An IPv6 address (contains
` : `) is bracketed automatically and the unit is started with
` -enableTCP6 `\.

VictoriaLogs’ syslog ingestion has NO authentication: anyone who can
reach the port can write log lines, claim any hostname or program name,
and create new streams (each distinct hostname/app_name/proc_id
combination is one)\. Bind a specific address and restrict who can
reach the port with a firewall\. Evaluation warns about a listener on a
non-loopback address (see ` suppressExposureWarning `)\.



*Type:*
null or ((non-empty (list of string)) or string convertible to it)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "192.0.2.10"
  "192.0.2.11"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.keyFile



Path (plain string) to the PEM private key matching ` certFile `\.

Writing this file, or renaming a new file over it, restarts VictoriaLogs automatically,
since the unit reads a copy made at start\. A secrets manager that instead
swaps a symlinked directory (sops-nix) does not trigger that watch, so it
must restart ` victorialogs.service ` itself: with sops-nix, list it in the
secret’s ` restartUnits `\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.openFirewall



Whether to open the listener’s port in the NixOS firewall
(` networking.firewall.allowedTCPPorts `) for every interface\. Off by
default, since the listener has no authentication: open it only where
every host that can reach the port may write logs, or restrict it with
your own firewall rules instead\. It does not change the address the
listener binds\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.port



Port of the listener\. A port below 1024 gives the VictoriaLogs unit
` CAP_NET_BIND_SERVICE ` (and turns off ` PrivateUsers `, since a
capability inside a user namespace does not count for binding); the
unit keeps its empty capability set otherwise\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
6514
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.suppressExposureWarning



Silences the evaluation warning that this listener accepts syslog from any sender from the network
(an address other than loopback)\. Set it once you have confirmed that a
firewall or a trusted network restricts who can reach the port; same idea
as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.tls\.tenant



Name of the tenant (` services.victoriaStack.tenants.<name> `) every
entry received on this listener is stored under
(` -syslog.tenantID.* `)\. ` null ` keeps the default tenant 0:0\.

Syslog does not pass through vmauth, so this is the ONLY place the
tenant of a device’s logs is decided: the sender cannot choose it, and
every device that sends to this listener lands in this tenant\. Give
devices of different tenants their own listener (their own address or
port; ` syslog.listeners ` holds as many as needed)\.
A name that is not a declared tenant is a build error\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"lab"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.enable



Whether to enable the udp syslog listener of VictoriaLogs\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.extraFields



Fields added to every entry received on this listener
(` -syslog.extraFields.* `)\. The default labels everything ` source=syslog `;
override ` source ` or add fields as needed\. ` { } ` adds nothing\.



*Type:*
attribute set of string



*Default:*

```nix
{
  source = "syslog";
}
```



*Example:*

```nix
{
  site = "lab";
  source = "router";
}
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.ipAddress



Address, or list of addresses, the listener binds; each address is a
listener of its own on ` port `, with the same settings otherwise (fields,
tenant, certificate)\. Required once the slot is enabled, with no
default so that nothing opens by accident\. ` 0.0.0.0 ` or ` :: ` accept
syslog from every network the host is on\. An IPv6 address (contains
` : `) is bracketed automatically and the unit is started with
` -enableTCP6 `\.

VictoriaLogs’ syslog ingestion has NO authentication: anyone who can
reach the port can write log lines, claim any hostname or program name,
and create new streams (each distinct hostname/app_name/proc_id
combination is one)\. Bind a specific address and restrict who can
reach the port with a firewall\. Evaluation warns about a listener on a
non-loopback address (see ` suppressExposureWarning `), which also sends the logs unencrypted\.



*Type:*
null or ((non-empty (list of string)) or string convertible to it)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "192.0.2.10"
  "192.0.2.11"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.openFirewall



Whether to open the listener’s port in the NixOS firewall
(` networking.firewall.allowedUDPPorts `) for every interface\. Off by
default, since the listener has no authentication: open it only where
every host that can reach the port may write logs, or restrict it with
your own firewall rules instead\. It does not change the address the
listener binds\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.port



Port of the listener\. A port below 1024 gives the VictoriaLogs unit
` CAP_NET_BIND_SERVICE ` (and turns off ` PrivateUsers `, since a
capability inside a user namespace does not count for binding); the
unit keeps its empty capability set otherwise\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
514
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.suppressExposureWarning



Silences the evaluation warning that this listener accepts unencrypted, unauthenticated syslog from the network
(an address other than loopback)\. Set it once you have confirmed that a
firewall or a trusted network restricts who can reach the port; same idea
as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.logs\.syslog\.udp\.tenant



Name of the tenant (` services.victoriaStack.tenants.<name> `) every
entry received on this listener is stored under
(` -syslog.tenantID.* `)\. ` null ` keeps the default tenant 0:0\.

Syslog does not pass through vmauth, so this is the ONLY place the
tenant of a device’s logs is decided: the sender cannot choose it, and
every device that sends to this listener lands in this tenant\. Give
devices of different tenants their own listener (their own address or
port; ` syslog.listeners ` holds as many as needed)\.
A name that is not a declared tenant is a build error\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"lab"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.enable



Whether to enable victoriametrics\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.package



The package with the cluster binaries (` vminsert `, ` vmselect `,
` vmstorage `)\. Defaults to this flake’s own
` packages/victoriametrics-cluster `, built from upstream’s
` v<version>-cluster ` tag (nixpkgs has no cluster package;
docs/decisions/0033)\. That package also builds ` vmauth `, and it is
the default of ` vmauth.package `\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.dataDir



Directory the vmstorage binary stores its data in
(` -storageDataPath `)\. Changing this away from the default
` /var/lib/victoriametrics ` – e\.g\. to point at an externally-mounted
dataset – requires ` dynamicUser = false ` (static user); see
` suppressDynamicUserWarning ` and
docs/decisions/0009-dynamicuser-warning-not-assertion\.md for why
this is a warning, not a hard assertion\.

Only letters, digits and ` . _ / - ` are allowed (an absolute path
with no space, ` % ` or quote); anything else fails the build for
an enabled service, since the path is written into unit files\.



*Type:*
absolute path



*Default:*

```nix
/var/lib/victoriametrics
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.dynamicUser



Whether to run vmstorage under a systemd ` DynamicUser `
(nixpkgs’ own default behavior for these binaries) or a static,
stable system user\. ` DynamicUser `’s ` StateDirectory ` handling
tries to migrate a pre-existing ` dataDir ` into a private
DynamicUser-managed copy on every start, which fails outright
(“Device or resource busy”) once ` dataDir ` is itself an
externally-managed mount (e\.g\. a ZFS dataset) – confirmed on two
independent real deployments\. Set this to ` false ` whenever
` dataDir ` is not the default ` /var/lib/victoriametrics ` path\.

Changing this on a host that already holds data strands that data:
under ` DynamicUser ` it lives in the root-only
` /var/lib/private/<unit> `, which the static user cannot reach, and
this module does not move it\. Follow
docs/runbooks/dynamicuser-migration\.md before or right after the
switch\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.extraFlags



Extra command-line flags passed straight through to vmselect,
for anything not worth promoting to its own typed option\.

Flags that change addressing or auth (` -http.pathPrefix* `, ` -tls* `,
` -httpAuth.* `, ` -httpListenAddr.* `) are rejected at build time: the module’s
readiness check and self-push use plain http on the known address and path\.
Put nginx in front of the service instead\.

The flag that makes the snapshot endpoint demand a key
(` -snapshotAuthKey `) belongs to vmstorage, which serves it: it is
rejected in ` storage.extraFlags ` while ` snapshots.enable ` is true\.

` insert.extraFlags ` and ` storage.extraFlags ` take the flags of the
other two processes\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-search.maxUniqueTimeseries=300000"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.insert\.extraFlags



Extra command-line flags passed straight through to vminsert\. The
flags the module renders itself are rejected at build time:
` -httpListenAddr* `, ` -storageNode `, ` -tls* `, ` -http.pathPrefix* ` and
` -httpAuth.* `\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-maxLabelsPerTimeseries=60"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.insert\.ipAddress



Address vminsert, the write API of the cluster, binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Loopback by default\. The two internal ports between the processes
are fixed on loopback (127\.0\.0\.1:4211 for vminsert’s store,
127\.0\.0\.1:4212 for vmselect’s) and checked against every other
listener\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.insert\.port



Port vminsert, the write API of the cluster, binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4209
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.ipAddress



Address vmselect binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only – ` services.victoriaStack.vmauth ` is the
sanctioned way to reach it from outside this host\. Set ` 0.0.0.0 ` to
bypass vmauth entirely and expose it directly, if that is deliberately
what you want\.

This is the READ API (vmselect)\. The write API is
` insert.ipAddress ` and ` insert.port `; vmstorage’s own HTTP address is
` storage.ipAddress ` and ` storage.port `\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.manageTmpfiles



Whether this module re-asserts ` dataDir `’s ownership/mode (via
` systemd.tmpfiles.rules `) on every boot, when ` dynamicUser = false ` (the static-user branch)\. The default is self-healing:
it catches drift or manual mistakes automatically, which is
central to why the static-user path works at all for an
externally-managed mount (docs/decisions/0001)\. Set to ` false `
to manage the directory’s ownership/mode entirely yourself
outside this module – a plain escape hatch for a real reason
this module can’t anticipate, not a config mismatch, so there is
deliberately no warning attached to disabling it\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.enable



Whether to enable an MCP (Model Context Protocol) server fronting this victoriametrics instance\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.package



The mcp-victoriametrics package to use\. Defaults to this flake’s own packages\.mcp-victoriametrics\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.disabledTools



` MCP_DISABLED_TOOLS ` – identical across all three
mcp-victoria\* binaries (a comma-separated list
on the wire; this option takes a real Nix list and joins it)\.
` [ ] ` (the default) adds nothing beyond what the binary
disables on its own and what this module disables by default:
tools that show other users’ query text or call endpoints outside
vmauth’s read allow-list (` flags ` for logs; ` active_queries `,
` top_queries `, ` tsdb_status `, ` alerts `, ` rules `,
` metric_statistics ` and ` prettify_query ` for metrics; none for
traces; docs/decisions/0023)\. There is no option to un-hide the
default set\. Each binary’s
own README documents its available tool names – e\.g\.
` documentation ` disables an embedded vector-database tool
that’s otherwise the dominant source of that MCP server’s
resource usage\.

metrics’ own binary (unlike logs/traces) hardcodes 6 tools
disabled by default when this is left entirely unset –
including ` test_rules `, which WRITES synthetic series into
the live instance\.
Setting this option for metrics is always additive on top
of that upstream default set (mcp\.nix unions the two), never
a replacement for it – so the ` example ` above genuinely
disables only ` documentation `, it does not silently
re-enable ` test_rules `/` export `/` flags `/etc\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "documentation"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.ipAddress



Address the MCP server binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only
(reach it via ` services.victoriaStack.vmauth `’s own ` /mcp/* `
routing); override to expose it directly if you really want
that\. Requires this service’s own ` enable = true ` – there is
nothing for the MCP server to proxy to otherwise (see
docs/decisions/0002-opt-in-everything\.md)\. The MCP server also
requires ` vmauth.enable = true `: it reaches its backend only
through vmauth\.

The MCP server has no authentication of its own (a session and the
tool list are open to anyone who can reach the port; every tool
call needs a valid token, see below), so an address beyond
loopback warns (silence it with
` suppressExposureWarning `)\. The port must be 1024 or above: the unit has no capability to bind a privileged port\.

The MCP servers forward the caller’s own
` Authorization ` header to vmauth’s read tier, so the caller’s
token tier, backend scope and the closed endpoint allow-list
(docs/decisions/0021) apply to every tool call\. A tool whose
backend endpoint is outside that list fails with vmauth’s
` 400 missing route `; the module hides the ones that always do
(` alerts `, ` rules `, ` prettify_query `, ` metric_statistics `)\. A request without a valid token (for
example one sent straight to this listener) is answered with
vmauth’s 401 by the tool call\.

When reached through vmauth (e\.g\. ` /mcp/metrics `,
` /mcp/logs `, ` /mcp/traces `): request it with NO trailing
slash – vmauth strips exactly 2 path parts before
forwarding, which only lands on the MCP binary’s own fixed
` /mcp ` path (not ` /mcp/ `) when the original request has none
either\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.logFormat



` MCP_LOG_FORMAT ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` text `)\.



*Type:*
null or one of “text”, “json”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.logLevel

` MCP_LOG_LEVEL ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` info `)\.



*Type:*
null or one of “debug”, “info”, “warn”, “error”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.port



Port the MCP server binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4205
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.mcp\.suppressExposureWarning



Silences the evaluation warning that the MCP server listens beyond
loopback with no authentication (see ` ipAddress `)\. Set it once
you have confirmed that a firewall or a trusted network restricts
who can reach the port; same idea as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.port



Port vmselect binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4201
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.retentionPeriod



How long to retain data for\. ` null ` (the default) means
whatever vmstorage itself does when the flag is omitted
entirely (a 1 month default for vmstorage, NOT unbounded) – matching
upstream’s own default rather than imposing an opinionated one\.

The minimum is 1 day: a shorter value (` 1h `, ` 23h `, ` 0 `) makes
vmstorage refuse to start, and evaluation warns about it\. A bare
number means months, so ` 1 ` is one month, not one day\.

The maximum is 1200 months (a month counts as 31 days): a longer
value (` 1201 `, ` 37231d `) makes vmstorage refuse to start, and
evaluation warns about it\. At most 10 digits before and 9 after the
decimal point are accepted\.

This is vmstorage’s ` -retentionPeriod `\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
null
```



*Example:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.selfMonitoring\.enable



Whether each process of the VictoriaMetrics cluster pushes its own ` /metrics ` page into the local
VictoriaMetrics instance\. The push goes straight to vminsert’s address
(` metrics.insert.ipAddress ` and ` .port `, tenant 0), not through vmauth\.

 - On by default whenever ` services.victoriaStack.metrics.enable ` is
   true (there is then a database to push into)\.
 - Off by default when the metrics database is not enabled on this
   host, so logs-only or traces-only setups need no change\.
 - Set it to ` false ` to opt a service out\. Setting it to ` true `
   without ` metrics.enable ` is an error: there is nothing to push to\.



*Type:*
boolean



*Default:*

```nix
config.services.victoriaStack.metrics.enable
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.selfMonitoring\.interval



How often each process of the VictoriaMetrics cluster pushes its own metrics (` -pushmetrics.interval `)\.
Only used when ` selfMonitoring.enable ` is true\. The series carry a
` job ` label naming the service, so the services stay apart, and an
` instance ` label with the host name (` networking.hostName `), which the
upstream VictoriaMetrics dashboards select on\.



*Type:*
string matching the pattern (\[0-9]+(ms|s|m|h))+



*Default:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.snapshots\.enable



Whether to enable periodic on-disk snapshot creation (a systemd timer calling vmstorage’s own snapshot API)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.snapshots\.maxAge



` -snapshotsMaxAge ` – the binary itself prunes snapshots older
than this (not the ` schedule ` timer, which only creates them)\.
Same format as ` retentionPeriod `: a number with one optional
unit (` s `, ` h `, ` d `, ` w `, ` M `, ` y `; a bare number is months),
or several ` s `/` h `/` d `/` w ` parts such as ` 1d12h `; ` 0 ` disables
pruning\.
` null ` disables automatic pruning (it passes
` -snapshotsMaxAge=0 `; leaving the flag out would keep each
binary’s own 3d default): snapshots then accumulate under ` dataDir ` until deleted
through the service’s own snapshot-delete API (never with
` rm `/` cp `/` rsync ` – snapshots are hard links into live data,
and touching them directly can corrupt them)\.

Only takes effect while ` snapshots.enable ` is true\.

NOTE: a snapshot never leaves this host’s disk\. It protects
against logical data loss (a bad query, an operator mistake),
NOT disk failure – shipping one off-host needs VictoriaMetrics’
separate ` vmbackup ` tool, which this option does not wire up\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.snapshots\.schedule



systemd ` OnCalendar ` expression for how often to create a
snapshot\. ` daily ` is systemd’s own shorthand for midnight\.

A run is skipped (not failed) while the service is not active, and
never starts it: stopping the service to restore or copy ` dataDir `
stays in force across timer runs, including the catch-up run at
boot\. A skipped run is not retried before the next ` schedule ` time\.



*Type:*
string



*Default:*

```nix
"daily"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.startupTimeout



How long the unit’s readiness probe waits for a running process of the VictoriaMetrics cluster
to answer before the start counts as failed\. systemd’s ` TimeoutStartSec ` is
derived from it, always one minute longer, so systemd never kills the
unit before its own probe gives up\.

Raise it when opening the data directory is slow (a slow disk, a very
large data directory): a value too low kills a slow but healthy start
and the unit restart-loops\. It only bounds how long a live but unready
process is waited for: a process that exits during start fails the
start at once, whatever this is set to\.

Format: one or more whole numbers with a unit of ` s `, ` m ` or ` h `
(` 90s `, ` 5m `, ` 1h30m `) of at most 6 digits each; zero is not
allowed\.

This bounds the readiness wait and ` TimeoutStartSec ` of each of the
three processes (vmstorage, vminsert, vmselect)\. The snapshot options
(` snapshots.* `) apply to vmstorage\.



*Type:*
string matching the pattern (\[0-9]{1,6}\[smh])+



*Default:*

```nix
"5m"
```



*Example:*

```nix
"20m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.storage\.extraFlags



Extra command-line flags passed straight through to vmstorage\. The
flags the module renders itself are rejected at build time:
` -httpListenAddr* `, ` -vminsertAddr `, ` -vmselectAddr `,
` -storageDataPath `, ` -retentionPeriod `, ` -tls* `, ` -http.pathPrefix* `
and ` -httpAuth.* `\.

While ` snapshots.enable ` is true, ` -snapshotAuthKey ` is rejected
here too: vmstorage serves the snapshot endpoint, and the snapshot
timer sends no key\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-dedup.minScrapeInterval=30s"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.storage\.ipAddress



Address vmstorage’s own HTTP server (health, snapshots, not the data path between the processes) binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.storage\.port



Port vmstorage’s own HTTP server (health, snapshots, not the data path between the processes) binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4210
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.metrics\.suppressDynamicUserWarning



Silence the build-time warning emitted when ` dataDir ` has been
customized away from ` /var/lib/... ` while ` dynamicUser ` is still
` true `\. Use once you’ve deliberately confirmed this combination
is what you want (it almost never is – see ` dynamicUser `’s own
description)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.nginx\.enable



Whether to enable a single nginx vhost reverse-proxying to vmauth: ` /victoria/ ` proxies
the READ routes only (not writes), plus ` /grafana/ ` when Grafana is
enabled; everything else under ` /victoria/ ` is a 404\. Requires
` vmauth.enable = true ` – see docs/decisions/0002-opt-in-everything\.md

Note: behind nginx, vmauth sees nginx’s address instead of the real
client’s (its real-IP setting is Enterprise-only); nginx’s own log has
the real client\. See docs/architecture\.md, “Client addresses behind a
reverse proxy”\.
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.nginx\.domain



Optional FQDN for the vhost’s ` server_name `\. ` null ` (the
default) serves on plain IP/hostname with no domain-specific
behavior – this module deliberately has no ACME/TLS opinion
either way\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.nginx\.extraReadPaths



nginx’s ` /victoria/ ` is reads-only (docs/decisions/0025): only
` /victoria/{metrics,logs,traces,mcp}/... ` is proxied to vmauth,
everything else under it is a 404\. List the FIRST path segment
of any additional READ route you added through
` vmauth.extraReadUrlMap ` (e\.g\. ` "custom-route" ` for
` /victoria/custom-route/... `) to let it through too\. Writes
belong on vmauth’s own doors (` vmauth.https ` / ` vmauth.http `),
not here\.



*Type:*
list of string matching the pattern \[A-Za-z0-9_\.-]+



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "custom-route"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.nginx\.maxRequestBodySize



Largest request body nginx accepts on ` /victoria/ ` (nginx’s
` client_max_body_size `)\. A larger request is refused at once with a 413,
judged from its Content-Length before any body is read\. Reads need tiny
bodies (the backends themselves refuse queries over 16 KiB), so the
default has ample headroom\. nginx also streams bodies straight through
(` proxy_request_buffering off `), so vmauth checks the credential first
and no temporary file is written\.

` "0" ` means unlimited and removes that protection: any client could
make nginx carry an arbitrarily large body before vmauth rejects it\.



*Type:*
string matching the pattern \[0-9]+\[kKmMgG]?



*Default:*

```nix
"8m"
```



*Example:*

```nix
"1m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.secretCheckInterval



How often the units’ (vmauth’s, Grafana’s and VictoriaLogs’ syslog TLS) secret files are compared with the copy the running
unit loaded, restarting the unit when they differ
(docs/decisions/0038)\. It is the longest a replaced secret stays in use
when the secrets manager publishes a rotation by swapping a symlink
(sops-nix, agenix); an edit in place is noticed at once by a path unit,
whatever this is set to\.

The timer exists only for a unit that has secret files, so a host with
none runs nothing\. On a host whose secrets are only ever edited in
place, raise it (` "10m" `, ` "1h" `): each run is one small oneshot of a
few ` cmp ` calls\. One check runs a minute after boot whatever this is\.

A difference is only acted on once the files have stopped changing for
3 seconds, so a certificate and its key written one after the other
restart the unit once, with both\. A longer gap between the files is not
covered\.

Format: one or more whole numbers with a unit of ` s `, ` m ` or ` h `
(` 90s `, ` 10m `, ` 1h30m `) of at most 6 digits each; zero is not allowed\.



*Type:*
string matching the pattern (\[0-9]{1,6}\[smh])+



*Default:*

```nix
"1m"
```



*Example:*

```nix
"10m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.tenants



The tenants the stack keeps data apart for\. A tenant is an
AccountID/ProjectID pair the data is stored under; the attribute name is the
name that vmauth token files will use to refer to it\. A name is 1 to 63
characters of lower-case letters, digits and hyphens, not starting or ending
with a hyphen, and ` all ` is reserved (in a read token it means every
declared tenant)\.

The default tenant 0:0, where tokens without a tenant keep working as before,
is implicit and cannot be declared here\.

The table takes effect once token files reference a tenant by name
(` tenant `/` tenants `, see ` vmauth.readTokensFile `)\.



*Type:*
attribute set of (submodule)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  team-a = {
    accountId = 7;
  };
  team-b = {
    accountId = 7;
    projectId = 1;
  };
}
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.tenants\.\<name>\.accountId



The AccountID this tenant’s metrics, VictoriaLogs and VictoriaTraces
data is stored under (a 32-bit unsigned number)\. Together with ` projectId ` it must be
unique among the declared tenants\. It is the permanent key of the data:
changing it later leaves the data stored under the old number, where
nothing reads it any more\.



*Type:*
integer between 0 and 4294967295 (both inclusive)



*Example:*

```nix
7
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.tenants\.\<name>\.grafanaOrgId



The id of the Grafana organisation this tenant’s datasources are
provisioned into\. Set together with ` readTokenFile ` or not at all\.
The organisation must already exist: Grafana’s provisioning cannot
create one, so you create it by hand (see
docs/runbooks/grafana-tenant-org\.md)\. Must differ from the id of the
organisation the main datasources use (1) and from every other
tenant’s\. Needs ` grafana.enable `\. While any tenant sets it, new
Grafana users get the role ` None ` in the main organisation
(` GF_USERS_AUTO_ASSIGN_ORG_ROLE `, overridable with ` lib.mkForce `)\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```



*Example:*

```nix
2
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.tenants\.\<name>\.projectId



The ProjectID half of the tenant’s data key (a 32-bit unsigned number)\.
Like ` accountId `, changing it later orphans the data stored under the
old number\.



*Type:*
integer between 0 and 4294967295 (both inclusive)



*Default:*

```nix
0
```



*Example:*

```nix
1
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.tenants\.\<name>\.readTokenFile



Path (a plain string, like ` grafana.readTokenFile `) to a file holding
ONE bearer token, the credential this tenant’s datasources send to
vmauth\. List the same token in ` vmauth.readTokensFile ` with
` tenant: <name> `; this module does not add it\. Delivered with
` LoadCredential= `, so the file need not be readable by the ` grafana `
user; replacing it restarts Grafana\. Set together with
` grafanaOrgId ` or not at all\. It must be an absolute path\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"/run/secrets/grafana-team-a-read-token"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.enable



Whether to enable victoriatraces\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.package



The victoria-traces package to use\. Defaults to pkgs\.victoriatraces\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.dataDir



Directory the victoria-traces binary stores its data in
(` -storageDataPath `)\. Changing this away from the default
` /var/lib/victoriatraces ` – e\.g\. to point at an externally-mounted
dataset – requires ` dynamicUser = false ` (static user); see
` suppressDynamicUserWarning ` and
docs/decisions/0009-dynamicuser-warning-not-assertion\.md for why
this is a warning, not a hard assertion\.

Only letters, digits and ` . _ / - ` are allowed (an absolute path
with no space, ` % ` or quote); anything else fails the build for
an enabled service, since the path is written into unit files\.



*Type:*
absolute path



*Default:*

```nix
/var/lib/victoriatraces
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.dynamicUser



Whether to run victoria-traces under a systemd ` DynamicUser `
(nixpkgs’ own default behavior for these binaries) or a static,
stable system user\. ` DynamicUser `’s ` StateDirectory ` handling
tries to migrate a pre-existing ` dataDir ` into a private
DynamicUser-managed copy on every start, which fails outright
(“Device or resource busy”) once ` dataDir ` is itself an
externally-managed mount (e\.g\. a ZFS dataset) – confirmed on two
independent real deployments\. Set this to ` false ` whenever
` dataDir ` is not the default ` /var/lib/victoriatraces ` path\.

Changing this on a host that already holds data strands that data:
under ` DynamicUser ` it lives in the root-only
` /var/lib/private/<unit> `, which the static user cannot reach, and
this module does not move it\. Follow
docs/runbooks/dynamicuser-migration\.md before or right after the
switch\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.extraFlags



Extra command-line flags passed straight through to victoria-traces,
for anything not worth promoting to its own typed option\.

Flags that change addressing or auth (` -http.pathPrefix* `, ` -tls* `,
` -httpAuth.* `, ` -httpListenAddr.* `) are rejected at build time: the module’s
readiness check and self-push use plain http on the known address and path\.
Put nginx in front of the service instead\.

While ` snapshots.enable ` is true, the flag that makes the snapshot
endpoint demand a key (` -snapshotAuthKey ` on VictoriaMetrics,
` -partitionManageAuthKey ` on VictoriaLogs and VictoriaTraces) is
rejected at build time too: the snapshot timer sends no key, so it
would fail every run\. Drop the flag, or disable ` snapshots.enable ` and
take snapshots yourself\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-search.maxUniqueTimeseries=300000"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.ipAddress



Address victoria-traces binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only – ` services.victoriaStack.vmauth ` is the
sanctioned way to reach it from outside this host\. Set ` 0.0.0.0 ` to
bypass vmauth entirely and expose it directly, if that is deliberately
what you want\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.manageTmpfiles



Whether this module re-asserts ` dataDir `’s ownership/mode (via
` systemd.tmpfiles.rules `) on every boot, when ` dynamicUser = false ` (the static-user branch)\. The default is self-healing:
it catches drift or manual mistakes automatically, which is
central to why the static-user path works at all for an
externally-managed mount (docs/decisions/0001)\. Set to ` false `
to manage the directory’s ownership/mode entirely yourself
outside this module – a plain escape hatch for a real reason
this module can’t anticipate, not a config mismatch, so there is
deliberately no warning attached to disabling it\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.enable



Whether to enable an MCP (Model Context Protocol) server fronting this victoriatraces instance\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.package



The mcp-victoriatraces package to use\. Defaults to this flake’s own packages\.mcp-victoriatraces\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.disabledTools



` MCP_DISABLED_TOOLS ` – identical across all three
mcp-victoria\* binaries (a comma-separated list
on the wire; this option takes a real Nix list and joins it)\.
` [ ] ` (the default) adds nothing beyond what the binary
disables on its own and what this module disables by default:
tools that show other users’ query text or call endpoints outside
vmauth’s read allow-list (` flags ` for logs; ` active_queries `,
` top_queries `, ` tsdb_status `, ` alerts `, ` rules `,
` metric_statistics ` and ` prettify_query ` for metrics; none for
traces; docs/decisions/0023)\. There is no option to un-hide the
default set\. Each binary’s
own README documents its available tool names – e\.g\.
` documentation ` disables an embedded vector-database tool
that’s otherwise the dominant source of that MCP server’s
resource usage\.

metrics’ own binary (unlike logs/traces) hardcodes 6 tools
disabled by default when this is left entirely unset –
including ` test_rules `, which WRITES synthetic series into
the live instance\.
Setting this option for metrics is always additive on top
of that upstream default set (mcp\.nix unions the two), never
a replacement for it – so the ` example ` above genuinely
disables only ` documentation `, it does not silently
re-enable ` test_rules `/` export `/` flags `/etc\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "documentation"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.ipAddress



Address the MCP server binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

Defaults to loopback-only
(reach it via ` services.victoriaStack.vmauth `’s own ` /mcp/* `
routing); override to expose it directly if you really want
that\. Requires this service’s own ` enable = true ` – there is
nothing for the MCP server to proxy to otherwise (see
docs/decisions/0002-opt-in-everything\.md)\. The MCP server also
requires ` vmauth.enable = true `: it reaches its backend only
through vmauth\.

The MCP server has no authentication of its own (a session and the
tool list are open to anyone who can reach the port; every tool
call needs a valid token, see below), so an address beyond
loopback warns (silence it with
` suppressExposureWarning `)\. The port must be 1024 or above: the unit has no capability to bind a privileged port\.

The MCP servers forward the caller’s own
` Authorization ` header to vmauth’s read tier, so the caller’s
token tier, backend scope and the closed endpoint allow-list
(docs/decisions/0021) apply to every tool call\. A tool whose
backend endpoint is outside that list fails with vmauth’s
` 400 missing route `; the module hides the ones that always do
(` alerts `, ` rules `, ` prettify_query `, ` metric_statistics `)\. A request without a valid token (for
example one sent straight to this listener) is answered with
vmauth’s 401 by the tool call\.

When reached through vmauth (e\.g\. ` /mcp/metrics `,
` /mcp/logs `, ` /mcp/traces `): request it with NO trailing
slash – vmauth strips exactly 2 path parts before
forwarding, which only lands on the MCP binary’s own fixed
` /mcp ` path (not ` /mcp/ `) when the original request has none
either\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.logFormat



` MCP_LOG_FORMAT ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` text `)\.



*Type:*
null or one of “text”, “json”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.logLevel



` MCP_LOG_LEVEL ` – identical across all three
mcp-victoria\* binaries\. ` null ` (the default)
omits the env var entirely, matching each binary’s own
upstream default (` info `)\.



*Type:*
null or one of “debug”, “info”, “warn”, “error”



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.port



Port the MCP server binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4207
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.mcp\.suppressExposureWarning



Silences the evaluation warning that the MCP server listens beyond
loopback with no authentication (see ` ipAddress `)\. Set it once
you have confirmed that a firewall or a trusted network restricts
who can reach the port; same idea as ` suppressDynamicUserWarning `
(docs/decisions/0009-dynamicuser-warning-not-assertion\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.port



Port victoria-traces binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4203
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.retentionMaxDiskSpaceUsageBytes



` -retention.maxDiskSpaceUsageBytes ` – the maximum disk space
victoria-traces may use at ` dataDir ` before older per-day
partitions are dropped, in addition to ` retentionPeriod `\.
Mutually exclusive with ` retentionMaxDiskUsagePercent `\. ` null `
(the default) omits the flag\.



*Type:*
null or string matching the pattern \[0-9]+(\\\.\[0-9]+)?(\[KMGT]i?B)?



*Default:*

```nix
null
```



*Example:*

```nix
"500GB"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.retentionMaxDiskUsagePercent



` -retention.maxDiskUsagePercent ` – like
` retentionMaxDiskSpaceUsageBytes `, but as a percentage of the
filesystem holding ` dataDir `\. Mutually exclusive with it\.
` null ` (the default) omits the flag\.



*Type:*
null or integer between 1 and 100 (both inclusive)



*Default:*

```nix
null
```



*Example:*

```nix
80
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.retentionPeriod



How long to retain data for\. ` null ` (the default) means
whatever victoria-traces itself does when the flag is omitted
entirely (a 7 day default for this binary, NOT unbounded) – matching
upstream’s own default rather than imposing an opinionated one\.

The minimum is 1 day: a shorter value (` 1h `, ` 23h `, ` 0 `) makes
victoria-traces refuse to start, and evaluation warns about it\. A bare
number means months, so ` 1 ` is one month, not one day\.

The maximum is 1200 months (a month counts as 31 days): a longer
value (` 1201 `, ` 37231d `) makes victoria-traces refuse to start, and
evaluation warns about it\. At most 10 digits before and 9 after the
decimal point are accepted\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
null
```



*Example:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.selfMonitoring\.enable



Whether victoria-traces pushes its own ` /metrics ` page into the local
VictoriaMetrics instance\. The push goes straight to vminsert’s address
(` metrics.insert.ipAddress ` and ` .port `, tenant 0), not through vmauth\.

 - On by default whenever ` services.victoriaStack.metrics.enable ` is
   true (there is then a database to push into)\.
 - Off by default when the metrics database is not enabled on this
   host, so logs-only or traces-only setups need no change\.
 - Set it to ` false ` to opt a service out\. Setting it to ` true `
   without ` metrics.enable ` is an error: there is nothing to push to\.



*Type:*
boolean



*Default:*

```nix
config.services.victoriaStack.metrics.enable
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.selfMonitoring\.interval



How often victoria-traces pushes its own metrics (` -pushmetrics.interval `)\.
Only used when ` selfMonitoring.enable ` is true\. The series carry a
` job ` label naming the service, so the services stay apart, and an
` instance ` label with the host name (` networking.hostName `), which the
upstream VictoriaMetrics dashboards select on\.



*Type:*
string matching the pattern (\[0-9]+(ms|s|m|h))+



*Default:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.snapshots\.enable



Whether to enable periodic on-disk snapshot creation (a systemd timer calling victoria-traces’s own snapshot API)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.snapshots\.maxAge



` -snapshotsMaxAge ` – the binary itself prunes snapshots older
than this (not the ` schedule ` timer, which only creates them)\.
Same format as ` retentionPeriod `: a number with one optional
unit (` s `, ` h `, ` d `, ` w `, ` M `, ` y `; a bare number is months),
or several ` s `/` h `/` d `/` w ` parts such as ` 1d12h `; ` 0 ` disables
pruning\.
` null ` disables automatic pruning (it passes
` -snapshotsMaxAge=0 `; leaving the flag out would keep each
binary’s own 3d default): snapshots then accumulate under ` dataDir ` until deleted
through the service’s own snapshot-delete API (never with
` rm `/` cp `/` rsync ` – snapshots are hard links into live data,
and touching them directly can corrupt them)\.

Only takes effect while ` snapshots.enable ` is true\.

NOTE: a snapshot never leaves this host’s disk\. It protects
against logical data loss (a bad query, an operator mistake),
NOT disk failure – shipping one off-host needs VictoriaMetrics’
separate ` vmbackup ` tool, which this option does not wire up\.



*Type:*
null or string matching the pattern \[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdwMy]?|(\[0-9]{1,10}(\\\.\[0-9]{1,9})?\[shdw])+



*Default:*

```nix
"30d"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.snapshots\.schedule



systemd ` OnCalendar ` expression for how often to create a
snapshot\. ` daily ` is systemd’s own shorthand for midnight\.

A run is skipped (not failed) while the service is not active, and
never starts it: stopping the service to restore or copy ` dataDir `
stays in force across timer runs, including the catch-up run at
boot\. A skipped run is not retried before the next ` schedule ` time\.



*Type:*
string



*Default:*

```nix
"daily"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.startupTimeout



How long the unit’s readiness probe waits for a running victoria-traces
to answer before the start counts as failed\. systemd’s ` TimeoutStartSec ` is
derived from it, always one minute longer, so systemd never kills the
unit before its own probe gives up\.

Raise it when opening the data directory is slow (a slow disk, a very
large data directory): a value too low kills a slow but healthy start
and the unit restart-loops\. It only bounds how long a live but unready
process is waited for: a process that exits during start fails the
start at once, whatever this is set to\.

Format: one or more whole numbers with a unit of ` s `, ` m ` or ` h `
(` 90s `, ` 5m `, ` 1h30m `) of at most 6 digits each; zero is not
allowed\.



*Type:*
string matching the pattern (\[0-9]{1,6}\[smh])+



*Default:*

```nix
"5m"
```



*Example:*

```nix
"20m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.traces\.suppressDynamicUserWarning



Silence the build-time warning emitted when ` dataDir ` has been
customized away from ` /var/lib/... ` while ` dynamicUser ` is still
` true `\. Use once you’ve deliberately confirmed this combination
is what you want (it almost never is – see ` dynamicUser `’s own
description)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.enable



Whether to run vmauth, the auth/routing gateway in front of
whichever of metrics/logs/traces are enabled\. Auto-defaults to
` true ` (via ` mkDefault `, so it stays overridable) whenever any of
those is enabled – see
docs/decisions/0002-opt-in-everything\.md\. A ` true ` value here has
no effect at all if none of metrics/logs/traces is enabled (there
is nothing to front)\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.package



The package whose ` bin/vmauth ` is used\. Defaults (via mkDefault) to this flake’s own cluster package, the same derivation as the default of ` metrics.package ` (vmauth is built from the same ` -cluster ` tag, so the two cannot skew); any package with ` bin/vmauth ` at version 1\.138\.0 or newer works, for example ` pkgs.victoriametrics ` – see docs/decisions/0007-package-override-options\.md and 0033\.



*Type:*
package

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.accessLog



Whether vmauth writes a log line for every request from a
credentialed user (the admin user, read tokens and write tokens)\.

 - ` false ` (the default): vmauth logs a sender’s address only when
   a request FAILS (a rejected credential, or a path with no
   route)\. A request that succeeds – including every normal write
   from a collector – leaves no log line at all, so the journal
   cannot tell you where a successful write came from\.
 - ` true `: every request gets a log line, successful ones
   included, and it carries the sender’s real network address
   (the address the connection came from, which the sender cannot
   fake the way it can fake labels in the data)\. Use it to notice a
   valid token being used from a machine you don’t recognise\. The
   cost is one extra journal line per request\.

The unauthenticated ingest door (` requireAuthForWrites = false `)
always logs, independent of this option\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.adminPasswordFile



Path (as a plain string – see ` writeTokensFile `’s description
for why not a Nix path literal) to a file containing the
plaintext password for vmauth’s Basic Auth “admin” user (read +
MCP paths, same access as any ` readTokensFile ` entry, just a
different credential type)\. An empty or whitespace-only file
creates no admin user and logs a warning; vmauth keeps running
with the other credentials\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.backendTls\.caFile



vmauth’s ` -backend.TLSCAFile ` – CA bundle for verifying
backend TLS certificates\. A real Nix path is fine here (unlike
the credential options below): a CA bundle is public by
nature, not a runtime-staged secret\. It is still staged through
systemd ` LoadCredential= ` like every other TLS file, so the file’s
owner and mode don’t matter to vmauth’s dynamic user\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or absolute path



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.backendTls\.certFile



vmauth’s ` -backend.TLSCertFile ` – client certificate for
mTLS to HTTPS backends\. Plain string; see ` writeTokensFile `\.
Staged via ` LoadCredential= ` at runtime\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.backendTls\.insecureSkipVerify



vmauth’s ` -backend.tlsInsecureSkipVerify ` – skip TLS
verification when connecting to HTTPS backends\. ` false ` (the
default) omits the flag entirely, matching vmauth’s own
upstream default\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.backendTls\.keyFile



vmauth’s ` -backend.TLSKeyFile ` – the client private key
paired with ` certFile `, for mTLS to HTTPS backends\. Plain string;
see ` writeTokensFile ` (a private key must not reach the Nix
store)\. Staged via ` LoadCredential= ` at runtime\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.extraFlags



Extra command-line flags passed straight through to vmauth,
appended last, for anything not worth promoting to its own
typed option\. Same shape as the storage services’ ` extraFlags `\.

Flags that change addressing or auth are rejected at build time:
` -http.pathPrefix* `, ` -tls* `, ` -httpAuth.* `, and
` -httpListenAddr* ` / ` -httpInternalListenAddr* ` (the module owns the
listeners; its ` -tls* ` arrays are positional with them)\. The module’s
readiness check and self-push use plain http on the known address and
path\. For TLS use ` https `, for listeners ` ipAddress `/` port `,
` pages `, ` https ` and ` http `, and put nginx in front
for a path prefix or extra auth\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "-maxConcurrentRequests=100"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.extraReadUrlMap



Extra vmauth url_map entries for the read/admin tier, appended after
the auto-derived ones\. Not validated against the read allow-list of
ADR 0021 (a pattern that matches every path only draws a warning)\.

Like every route this module builds, an entry drops the caller’s
` Authorization ` header before forwarding (vmauth would otherwise pass
every token and admin password to the backend); set your own
` headers ` on the entry if that route needs one\.

A token scoped with ` backends ` receives only those ` src_paths ` of
these entries that start, at a path boundary, with its backends’
prefixes (` /metrics `, ` /logs `, ` /traces `, ` /mcp/<backend> `)\. Entries
without ` src_paths `, or paths containing ` | `, are dropped for scoped
tokens\.



*Type:*
list of (attribute set)



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.extraRequestHeaders



vmauth’s ` headers ` option – extra HTTP request headers set (or,
with an empty value, removed) before proxying to any enabled
backend\. Applied uniformly across every url_map entry this
module builds (read, write, and MCP routes alike)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "TenantID: foobar"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.extraResponseHeaders



vmauth’s ` response_headers ` option – extra HTTP response
headers set (or, with an empty value, removed) before returning
the backend’s response to the client\. Applied uniformly across
every url_map entry this module builds\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "Server:"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.extraWriteUrlMap



Like every route this module builds, these drop the caller’s
` Authorization ` header before forwarding\. A token scoped with
` backends ` receives only those ` src_paths ` that start, at a path
boundary, with its backends’ ingest prefixes (` /opentelemetry `,
` /insert/journald `, ` /insert/opentelemetry/v1/traces `); entries
without ` src_paths `, or paths containing ` | `, are dropped for scoped
tokens\.

Escape hatch: extra vmauth url_map entries appended to the
write-tier credential’s url_map (the read tier is untouched –
see ` extraReadUrlMap ` for that side)\. Never added to the
unauthenticated ` openIngestPaths ` door\. Same
operator’s-own-responsibility philosophy as ` extraReadUrlMap `:
entries are NOT validated against the allow-list ADR 0021
established for the built-in routes (a pattern matching every
path only draws a warning)\. Real use: VictoriaMetrics’ own
` /api/v1/import/prometheus ` or ` /api/v1/write ` (Prometheus remote
write), which this module opens no door for by default; target
vminsert, under ` /insert/<accountID>/prometheus/ `\.



*Type:*
list of (attribute set)



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  {
    src_paths = [
      "/api/v1/import/prometheus"
    ];
    url_prefix = "http://127.0.0.1:4209/insert/0/prometheus/";
  }
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.http\.enable



Whether to enable a second, plain-HTTP public listener on vmauth (e\.g\. ` 0.0.0.0 ` open for writes, or ` 127.0.0.1 ` as a target for ` tailscale serve `)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.http\.ipAddress



Address, or list of addresses, the plain-HTTP listener binds; each one
is a listener of its own on ` port `\. ` 127.0.0.1 ` keeps it local (a place
for ` tailscale serve ` to forward into)\. An IPv6 address is bracketed
automatically and vmauth is started with ` -enableTCP6 `\. A single string
is read as a one-element list, so a config written for a string still
works; code that reads this option now gets a list\.



*Type:*
(non-empty (list of string)) or string convertible to it



*Default:*

```nix
[
  "0.0.0.0"
]
```



*Example:*

```nix
[
  "127.0.0.1"
  "192.0.2.23"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.http\.openFirewall



Whether to open this door’s port in the NixOS firewall
(` networking.firewall.allowedTCPPorts `) for every interface\. Off by
default: the module opens nothing unless asked\. The door serves every
client holding a valid token, so open it only where that is intended, or
restrict it with your own firewall rules instead\. It does not change the
address the plain-HTTP listener binds; the data listener
(` ipAddress ` and ` port `) and the pages listener (` pages `) are never
opened\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.http\.port



Port of the plain-HTTP listener\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
8080
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.enable



Whether to enable a public HTTPS listener on vmauth, meant for collectors’ writes (` writeEndpoint = "https://host:<port>" `)\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.acmeCertName



Reuse a certificate NixOS already manages: the name of an entry in
` security.acme.certs ` (typically the one nginx’s ` enableACME `
uses)\. The operator defines the entry; this module reads
` fullchain.pem `/` key.pem ` from its directory and orders vmauth
after it\. Add ` "vmauth.service" ` to that cert’s ` reloadServices `
so renewals restart vmauth (a warning says so if it is missing)\.
Mutually exclusive with ` certFile `/` keyFile `\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"victoria-stack.example.com"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.certFile



Path (plain string; see ` writeTokensFile `) to the PEM certificate
chain\. Staged through systemd ` LoadCredential= `, so it never enters
the Nix store\. Set together with ` keyFile `, or use ` acmeCertName `
instead\. vmauth reads a copy (` LoadCredential= `) at start (ACME
renewals use ` reloadServices `, see ` acmeCertName `)\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.ipAddress



Address, or list of addresses, the HTTPS listener binds; each one is a
listener of its own on ` port `, all with the same certificate\. An IPv6
address (contains ` : `) is bracketed automatically and vmauth is started
with ` -enableTCP6 `; ` :: ` accepts IPv4 too\. A single string is read as a
one-element list, so a config written for a string still works; code
that reads this option now gets a list\.



*Type:*
(non-empty (list of string)) or string convertible to it



*Default:*

```nix
[
  "0.0.0.0"
]
```



*Example:*

```nix
[
  "127.0.0.1"
  "192.0.2.23"
]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.keyFile



Path (plain string; see ` writeTokensFile `) to the PEM private key matching ` certFile `\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.openFirewall



Whether to open this door’s port in the NixOS firewall
(` networking.firewall.allowedTCPPorts `) for every interface\. Off by
default: the module opens nothing unless asked\. The door serves every
client holding a valid token, so open it only where that is intended, or
restrict it with your own firewall rules instead\. It does not change the
address the HTTPS listener binds; the data listener
(` ipAddress ` and ` port `) and the pages listener (` pages `) are never
opened\.



*Type:*
boolean



*Default:*

```nix
false
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.https\.port



Port of the HTTPS listener\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
8443
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.idleConnTimeout



vmauth’s ` -http.idleConnTimeout `\. vmauth’s own default of ` 1m ` sits
right on top of a typical collector’s OTLP export interval
(confirmed in production: ~52-60s), producing intermittent
“connection reset by peer” retries as vmauth force-closes
connections collectors are about to reuse\. This module’s default of
5m gives real headroom\.



*Type:*
string matching the pattern \[0-9]+(ms|s|m|h)



*Default:*

```nix
"5m"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.ipAddress



Address the internal data listener of vmauth binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

nginx and local callers reach vmauth here\. Public write doors are
separate listeners (` https `, ` http `)\. Never serves vmauth’s own
diagnostic pages (see ` pages `)\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.maxConcurrentPerUserRequests



vmauth’s ` -maxConcurrentPerUserRequests ` – the limit on
concurrent requests per configured user\. ` null ` (the default)
omits the flag entirely, matching vmauth’s own upstream
default\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.maxConcurrentRequests



vmauth’s ` -maxConcurrentRequests ` – the global limit on
concurrent requests across all configured users\. ` null ` (the
default) omits the flag entirely, matching vmauth’s own
upstream default\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.openIngestPaths



vmauth ` url_map ` entries for the unauthenticated-write case only
(` requireAuthForWrites = false `)\. Auto-derived from whichever of
metrics/logs/traces is enabled; override to ` [ ] ` to close the
anonymous write door entirely, even with ` requireAuthForWrites = false `\. Has NO effect on write-tier bearer tokens
(` writeTokensFile `) either way – those always route via the
same auto-derivation, independent of this option, since a
credentialed tier must stay reachable regardless of how the
anonymous door is sized (docs/decisions/0003, 0014)\.



*Type:*
list of (attribute set)



*Default:*

```nix
[ ]
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.pages\.ipAddress



Address the listener that serves vmauth’s OWN pages binds: a bare address, not ` host:port ` (the port is
` port `)\. ` 0.0.0.0 ` listens on every IPv4 interface, ` :: ` on every IPv6 one\.
An IPv6 address is bracketed automatically and the unit is started with
` -enableTCP6 `, which the binary needs to bind IPv6 at all (an
operator-supplied ` -enableTCP6 ` in ` extraFlags ` is not repeated)\.

The pages are ` /health `, ` /metrics `, ` /flags `, ` /debug/pprof/ ` and
` /-/reload ` (` -httpInternalListenAddr `)\. No data listener – the
internal one or the public ` https `/` http ` doors – serves them, so a
public door never exposes vmauth’s statistics, flags or profiler\. Keep
it on loopback (an address that is not loopback exposes them again)\.



*Type:*
string



*Default:*

```nix
"127.0.0.1"
```



*Example:*

```nix
"192.0.2.23"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.pages\.port



Port the listener that serves vmauth’s OWN pages binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4208
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.port



Port the internal data listener of vmauth binds\.



*Type:*
integer between 1 and 65535 (both inclusive)



*Default:*

```nix
4204
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.readTokensFile



Path (as a plain string – see ` writeTokensFile `’s description
for why not a Nix path literal) to a YAML file (typically
sops-nix rendered) containing a ` tokens: ` list of objects, each a
bearer token authorized for read + MCP paths – same shape as
` writeTokensFile ` (inline ` # ` comments; optional ` backends `
list scoping a token to those backends’ raw API *and* that
signal’s MCP route, e\.g\. ` backends: ["traces"] ` reaches
` /traces/* ` and ` /mcp/traces ` only)\. Deliberately a SEPARATE file
from ` writeTokensFile ` – see
docs/decisions/0003-vmauth-two-credential-tiers\.md for why\.

Tenants (see ` tenants `): ` tenant: <name> ` fixes the tenant, so the
token reads only that tenant’s data and a client-sent
` AccountID `/` ProjectID ` header is replaced (metrics are sent to the
tenant’s own cluster path; their projectId is ignored)\.
` tenants: [<name>, ...] ` lets the client choose among the listed
tenants with an ` AccountID ` header; a missing header or an account
outside the list is vmauth’s 400 ` missing route `, never a default\.
` tenants: all ` is the same over every declared tenant\. Two listed
tenants with the same ` accountId ` are ambiguous: a warning names
both and the first stays\. An entry may not carry both ` tenant ` and
` tenants ` (vmauth does not start)\. A tenant entry gets the
` /mcp/* ` routes within its ` backends `, unstamped: the MCP servers call
the stamped read tier with the caller’s own token\. A tenant name that is not declared
gets a warning and no access; ` tenants: all ` with no tenant
declared too\. Without a tenant key, a token reads the default
tenant (0:0) once at least one tenant is declared, whatever header
the client sends\. The admin password is not bound to a tenant: it
picks the logs and traces tenant with the headers and reads the
default tenant’s metrics\. Routes added through
` extraReadUrlMap `/` extraWriteUrlMap ` are not tenant-bound: tenant
tokens do not get them\.

```yaml
tokens:
  - token: "team-a-reader-secret"
    tenant: team-a
  - token: "ops-reader-secret"
    tenants: [team-a, team-b]
  - token: "audit-reader-secret"
    tenants: all
```

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.requireAuthForWrites



Whether the native ingest/write paths for enabled backends
require a write-tier credential (` writeTokensFile `)\. Default
` true `\. Set to ` false ` to open those paths to any caller that can
reach vmauth at all, relying on a network boundary (e\.g\. a
tailnet) as the only gate instead – a single toggle, not a
per-path list to maintain\.



*Type:*
boolean



*Default:*

```nix
true
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.selfMonitoring\.enable



Whether vmauth pushes its own ` /metrics ` page into the local
VictoriaMetrics instance\. The push goes straight to vminsert’s address
(` metrics.insert.ipAddress ` and ` .port `, tenant 0), not through vmauth\.

 - On by default whenever ` services.victoriaStack.metrics.enable ` is
   true (there is then a database to push into)\.
 - Off by default when the metrics database is not enabled on this
   host, so logs-only or traces-only setups need no change\.
 - Set it to ` false ` to opt a service out\. Setting it to ` true `
   without ` metrics.enable ` is an error: there is nothing to push to\.



*Type:*
boolean



*Default:*

```nix
config.services.victoriaStack.metrics.enable
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.selfMonitoring\.interval



How often vmauth pushes its own metrics (` -pushmetrics.interval `)\.
Only used when ` selfMonitoring.enable ` is true\. The series carry a
` job ` label naming the service, so the services stay apart, and an
` instance ` label with the host name (` networking.hostName `), which the
upstream VictoriaMetrics dashboards select on\.



*Type:*
string matching the pattern (\[0-9]+(ms|s|m|h))+



*Default:*

```nix
"30s"
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)



## services\.victoriaStack\.vmauth\.writeTokensFile



Path (as a plain string, NOT a Nix path literal; this rule holds for
every ` *File ` option that carries a secret, while public material
such as ` backendTls.caFile ` may be a path – interpolating
a real Nix path forces a Nix-store copy at eval time, which
either crashes if the file doesn’t exist yet on the build
machine (the normal case: it lands at runtime via
LoadCredential=, see docs/decisions/0008/0020) or leaks the
plaintext secret into the world-readable store if it does) to a
YAML file (typically sops-nix rendered) containing a ` tokens: `
list of objects, each a bearer token authorized for the
write/ingest paths only\. Each entry may carry an inline ` # `
comment (stripped automatically) naming which host/purpose it’s
for, and an optional ` backends ` list (any of ` metrics `, ` logs `,
` traces `) scoping that one token to only those backends’ ingest
doors; without the key the token reaches every enabled backend\.
` backends: [] `, only unknown names, or only backends that are not
enabled give NO access: vmauth logs a warning naming the entry
number, leaves that token out of its configuration (callers get
the same 401 as for an unknown token) and keeps running; an unknown
name next to valid ones is ignored\. An entry with an empty ` token `
is skipped with a warning too\. See
docs/decisions/0030-vmauth-token-entries-warn-dont-break\.md\.

An entry may also carry ` tenant: <name> `, the name of one tenant
declared in ` tenants `: whatever the client sends, its logs and
traces data goes to that tenant\. A write entry cannot carry
` tenants ` (that is the reader’s choice): a warning names the entry
number and the entry gets no access\. An unknown tenant name gets
the same warning and no access\. Without a tenant key the entry
writes to the default tenant (0:0)\. Metrics go to the tenant’s
own cluster path (the tenant’s ` projectId ` is ignored for them)\.

```yaml
tokens:
  - token: "collector-host-a-secret"   # unscoped
  - token: "tracing-only-host-secret"
    backends: ["traces"]               # scoped
  - token: "team-a-host-secret"
    tenant: team-a                     # logs, traces and metrics of tenant team-a
```

**Breaking change:** entries used to be bare strings
(` - some-token `)\. That format is now rejected at vmauth start
with a message saying so; migrate each line to ` - token: some-token `\.
See docs/decisions/0003-vmauth-two-credential-tiers\.md\. Required
when ` requireAuthForWrites = true ` and at least one storage
service is enabled – left unset in that combination, every
write/ingest path through vmauth rejects every request with no
credential able to open it (vmauth itself starts and reports
healthy regardless, so this fails silently until writes are
actually attempted)\.

Writing this file, or renaming a new file over it, restarts vmauth automatically,
since vmauth reads its secret files only at start; the same holds for
` writeTokensFile `, ` readTokensFile `, ` adminPasswordFile `, ` https.certFile `, ` https.keyFile `, ` backendTls.certFile `,
` backendTls.keyFile ` and ` backendTls.caFile ` (unless it is a Nix store
path)\. A secrets manager that instead swaps a symlinked directory
(sops-nix) does not trigger that watch, so it must restart vmauth itself:
with sops-nix, list ` vmauth.service ` in the secret’s ` restartUnits `\. A file
that is invalid after the replacement makes vmauth fail at start with the
validation message (it fails closed)\.



*Type:*
null or string



*Default:*

```nix
null
```

*Declared by:*
 - [nixosModule/victoriaStack/options\.nix](https://github.com/dvaerum/nixos-victoria-stack-module/blob/main/nixosModule/victoriaStack/options.nix)


