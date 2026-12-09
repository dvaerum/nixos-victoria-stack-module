# 0041: Every listener is an `ipAddress` and a `port`, never one `host:port` string

## Decision

The nine `listenAddress` options (`metrics`, `metrics.insert`, `metrics.storage`,
`logs`, `traces`, the three `mcp` blocks, `vmauth`) and `vmauth.internalListenAddress`
are replaced by a pair each: `ipAddress` (a bare address) and `port` (an integer,
1 to 65535). The listener for vmauth's own pages is a block, `vmauth.pages`, with the same two
options (it is not another "internal" address: the data listener is as internal as it). Defaults are unchanged (`127.0.0.1` and the ports of
[0017](0017-port-renumbering.md)).

- **Breaking, no shim.** The old names do not exist any more. A rename ships with
  `mkRenamedOptionModule` ([0024](0024-option-stability-stance.md)), but this is a
  split of one option into two, which that helper cannot express; keeping a parser
  for the old string would also keep the old forms alive.
- **Only the listeners nothing dials take a list.** `vmauth.https.ipAddress`,
  `vmauth.http.ipAddress` and the `ipAddress` of every syslog slot and named listener
  accept a string or a list, one listener per address on the same port. A syslog
  address expands into one entry per address with everything else shared, so the
  positional `-syslog.*` arrays keep one entry per listener. Everywhere else the module
  dials the address itself (readiness probes, self-monitoring, nginx, the MCP servers),
  and with several addresses there would be no obvious one to dial.
- **The old special forms are gone.** A wildcard is `0.0.0.0` or `::`, not `:4201` or
  `[::]:4201`. A unix socket was never usable here: the address check already rejected
  a path.
- **Derived values stay strings internally.** `listen.bind` joins an `{ ipAddress, port }`
  pair into the `host:port` the unit flags, the collision check and the URL builders
  already work on.

## Why

The vmauth doors and the syslog slots already used `ipAddress` and `port`
([0025](0025-vmauth-public-write-doors.md), [0031](0031-victorialogs-syslog-listeners.md)),
while the rest used one string, so the same idea had two spellings and the doors could
not take wildcards the way the rest did. One style means one set of rules: IPv6 needs
no brackets, a port is validated by its type instead of parsed out of a string, and the
low-port checks read the number directly.

The collision check labels a party `services.victoriaStack.<option>.{ipAddress,port}`; a
list entry is labelled with its index (`...vmauth.http.ipAddress[1]`), because two entries
with one label would be exempt from the check against each other.
