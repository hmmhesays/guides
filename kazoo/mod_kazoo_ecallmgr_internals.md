# mod_kazoo 4.4 Configuration Guide (kazoo.conf.xml)

This guide covers mod_kazoo `v4.4.0-0 (openkazoo)` (`kazoo_ei.h:9-10`) as used with the ecallmgr source provided. Every statement is traced to the source files; `file:line` references point to them. Where the source cannot confirm something, the guide says so.

---

## Contents

1. [Quick start: what you must get right](#1-quick-start-what-you-must-get-right)
2. [How kazoo.conf is loaded](#2-how-kazooconf-is-loaded)
3. [Legacy mode vs non-legacy mode](#3-legacy-mode-vs-non-legacy-mode)
4. [`<settings>` reference](#4-settings-reference)
5. [Tuning the settings](#5-tuning-the-settings)
6. [`<tweaks>`](#6-tweaks)
7. [`<variables>`](#7-variables)
8. [`<event-filter>`](#8-event-filter)
9. [`<definitions>`, `<event-handlers>`, `<fetch-handlers>`](#9-definitions-event-handlers-fetch-handlers)
10. [Filters, fields and logging](#10-filters-fields-and-logging)
11. [Timeouts explained](#11-timeouts-explained)
12. [Connection failures and recovery](#12-connection-failures-and-recovery)
13. [The shipped kazoo.conf.xml](#13-the-shipped-kazooconfxml)
14. [FreeSWITCH CLI commands](#14-freeswitch-cli-commands)
15. [Multiple connected nodes: which one handles an inbound call](#15-multiple-connected-nodes-which-one-handles-an-inbound-call)
16. [Known issues found in the source](#16-known-issues-found-in-the-source)
17. [What this guide could not verify](#17-what-this-guide-could-not-verify)
18. [ecallmgr authz](#18-ecallmgr-authz)
19. [Reliability recommendations](#19-reliability-recommendations)
20. [Suggested redundancy plan (future build)](#20-suggested-redundancy-plan-future-build)
21. [ecallmgr fetch handling](#21-ecallmgr-fetch-handling)
22. [Event streams and firewalls](#22-event-streams-and-firewalls)

---

## 1. Quick start: what you must get right

| Item | Why |
|---|---|
| `legacy-events` = `true` (or ecallmgr runs `erlang node <node> option enable-legacy true` via `fs_cmds`) | The provided ecallmgr only decodes the legacy event and fetch formats. Without it, events and XML fetches are silently ignored. See [section 3](#3-legacy-mode-vs-non-legacy-mode). |
| A real cookie, preferably via `cookie-file` (mode 0600) | The shipped file uses `change_me`. With no cookie the module falls back to `ClueCon`. |
| A fixed `listen-port` | Predictable firewall rules. Event streams still use random ports on `listen-ip`. |
| Low `receive-timeout` (shipped: 1 ms) | Every outbound message, including XML fetch requests, waits on this loop. See [section 5.1](#51-the-node-loop). |
| `event-stream-framing` / ecallmgr `tcp_packet_type` = 4 | Events larger than the frame limit are dropped. ecallmgr sets this per node automatically (default 4). |

Settings are read **only when the module loads**. Changing `<settings>` or `<tweaks>` requires reloading mod_kazoo.

---

## 2. How kazoo.conf is loaded

### 2.1 Load order
1. `mod_kazoo_load` → `kazoo_load_config()` opens `kazoo.conf` (`mod_kazoo.c:47`, `kazoo_ei_config.c:528-538`).
2. `kazoo_ei_config(cfg)` reads `<settings>`, `<tweaks>`, `<variables>` and `<event-filter>`.
3. `kazoo_config_handlers(cfg)` reads `<variables>`, `<definitions>`, `<fetch-handlers>` and `<event-handlers>`. Any missing section falls back to the **embedded default** (below).
4. Later, when a Kazoo node asks for config or first binds the `configuration` section, mod_kazoo waits `delay-before-initial-fetch` and then fetches `kazoo.conf` from Kazoo (`kazoo_ei_utils.c:943-971`, `kazoo_node.c:805-827`):
   - if any connected node is legacy: `Action=request-filter`, which reloads only `<event-filter>`;
   - if any node is non-legacy: `Action=request-handlers`, which reloads definitions, handlers and variables.

`<settings>` and `<tweaks>` are never re-read after load.

### 2.2 The embedded default
`kazoo_definitions.S` compiles `kazoo.conf.xml` into the binary as `kz_default_config` (`.incbin "kazoo.conf.xml"`). It is used only as a fallback for `<variables>`, `<definitions>`, `<fetch-handlers>` and `<event-handlers>` (`kazoo_ei_config.c:436-496`):

- Its `<settings>` are **never** read; only the live file's settings are used (`kazoo_ei_config.c:537`).
- Sections are replaced whole, not merged. If your live file has its own `<definitions>`, none of the embedded definitions exist, and a `type="reference"` to one logs `Referenced field … not found` (`kazoo_config.c:306`).
- If your live `<event-handlers>` has no profile named `default`, the embedded event-handlers are used (`kazoo_ei_config.c:488-495`).

### 2.3 X-PRE-PROCESS
`<X-PRE-PROCESS cmd="set" data="name=value"/>` inside kazoo.conf sets a FreeSWITCH global variable (`kazoo_utils.c:559-583`).

---

## 3. Legacy mode vs non-legacy mode

"Legacy" is a per-node flag (`ei_node->legacy`) that picks the message format mod_kazoo uses with that Kazoo node.

### 3.1 Where the flag comes from
- Each new node copies `legacy-events` at connect time (`kazoo_node.c:1756`). Default: `false`.
- Per node at runtime: `erlang node <nodename> option enable-legacy true|false`; read it with `erlang node <nodename> option enable-legacy` (`kazoo_api.c:50, 546-552`). It applies from the next event.

### 3.2 Differences
| | Non-legacy (default) | Legacy |
|---|---|---|
| Event format | `{event, json\|map, JSON}`, built from the `default` profile in `<event-handlers>` (`kazoo_event_stream.c:138-160`) | `{event, [UUID \| Headers]}`, raw FreeSWITCH headers (`kazoo_ei_utils.c:448`) |
| Headers sent | Whatever the profile `<filters>`/`<fields>` produce | `<event-filter>` list + `kazoo-var-prefix` matches + all if `send-all-headers` + `sip_h_`/`P-`/`X-` if `send-all-private-headers` (`kazoo_event_stream.c:97-100`) |
| Event dropping | Profile/event `<filters>` can drop events | No event-level filtering |
| Fetch request format | `{fetch, JSON}` from the fetch profile `<fields>` (`kazoo_fetch_agent.c:220-226`) | `{fetch, Section, Tag, KeyName, KeyValue, UUID, Headers}` (`kazoo_fetch_agent.c:212-219`) |
| Config re-fetch | `Action=request-handlers` | `Action=request-filter` (`kazoo_ei_utils.c:950-968`) |

### 3.3 The provided ecallmgr requires legacy mode
- Events: `ecallmgr_fs_event_stream.erl:138-145` only matches `{'event', [UUID | Props]}`. The non-legacy 3-tuple falls through to `io:format` and is dropped.
- Fetches: every handler only matches the legacy 7-tuple (`ecallmgr_fs_route.erl:101,122`, `ecallmgr_fs_config.erl:91-104`, `ecallmgr_fs_authn.erl:97-119`, `ecallmgr_fs_channel.erl:482-485`). A non-legacy `{fetch, JSON}` gets no reply, and FreeSWITCH times out after 3 s.
- Config: for `kazoo.conf`, ecallmgr only answers `request-filter` (`ecallmgr_fs_config.erl:533-536`) and replies "not handled" to `request-handlers` (`:539-541`).
- ecallmgr never sets `enable-legacy` itself. Its default start commands are `load mod_sofia` and `reloadacl` (`ecallmgr_fs_node.erl:48-50`).

**With this ecallmgr, these kazoo.conf parts are in use:** `<settings>`, `<tweaks>`, `<variables>`, `<event-filter>`, `send-all-headers`, `send-all-private-headers`, `kazoo-var-prefix`.
**Effectively unused:** `<definitions>`, `<event-handlers>`, fetch-profile `<fields>`, `json-term-encoding` (only used on non-legacy paths: `kazoo_event_stream.c:155`, `kazoo_fetch_agent.c:227`).

---

## 4. `<settings>` reference

Syntax: `<param name="…" value="…"/>`. An unknown name logs `Unknown config option`; each recognized one logs `Set …` at INFO (`kazoo_ei_config.c`). Defaults are the hard-coded values in `kazoo_ei_config()`.

### 4.1 Identity and network
| Param | Default | Description |
|---|---|---|
| `listen-ip` | `0.0.0.0` | Bind address for the Erlang listener **and** every event-stream socket (`kazoo_ei_utils.c:334`). |
| `listen-port` | `0` | Erlang listener port. `0` lets the OS pick a port. The port is published to epmd; if epmd is not running the module tries `epmd -daemon` (`kazoo_ei_utils.c:583-596`). |
| `cookie` | – | Erlang distribution cookie. Must match Kazoo. |
| `cookie-file` | – | Reads the cookie from a file. The file must be owner-only (no group/other bits) and no longer than an atom (`kazoo_ei_config.c` `read_cookie_from_file`). If neither cookie option works, `$HOME/.erlang.cookie` is tried, then `ClueCon` is used. |
| `nodename` | `freeswitch` | Erlang node name. Without `@host`, the FreeSWITCH hostname is appended; with `name@host` that host is used as given (`kazoo_ei_utils.c:372-385`). |
| `shortname` | `false` | Cuts the full node name at the first `.` (`kazoo_ei_utils.c:387-392`). |
| `compat-rel` | unset | Calls `ei_set_compat_rel`. Values below 7 are rejected. |
| `nat-map` | `false` | Adds a NAT/uPnP TCP mapping for the socket's port (`kazoo_ei_utils.c:354`). |

### 4.2 Node loop and throughput
| Param | Default | Description |
|---|---|---|
| `receive-timeout` | `200` (ms) | How long the node loop blocks waiting for inbound data before it loops back to send queued messages (`kazoo_node.c:1620`). |
| `send-msg-batch-size` | `10` | Most outbound messages sent per loop pass (`kazoo_node.c:1592`). Below 1 resets to 10. |
| `node-sender-queue-timeout` | `0` (µs) | How long the loop waits on an empty outbound queue. `0` = don't wait. |
| `node-worker-threads` | `10` | Worker threads **per connected node** that process inbound requests (`kazoo_node.c:1788`). |
| `node-receiver-queue-timeout` | `100000` (µs) | How long an idle worker waits for work before looping. |
| `connection-timeout` | `500` (ms) | Accept-loop timeout for new Erlang connections. Only affects how often the listener checks for shutdown (`kazoo_ei_utils.c:1074`). |

### 4.3 Event stream
| Param | Default | Description |
|---|---|---|
| `event-stream-framing` | `2` | Length-prefix size in bytes (1 to 4). Must match ecallmgr `tcp_packet_type`. ecallmgr overrides it per node (section 5.2). |
| `event-stream-keep-alive` | `true` | Sets SO_KEEPALIVE on event-stream sockets (`kazoo_event_stream.c:292`). |
| `event-stream-queue-timeout` | `200000` (µs) | How long the stream thread waits for an event. When idle, it also limits how fast a new stream client is accepted (`kazoo_event_stream.c:278-330`). |

### 4.4 Buffers
| Param | Default | Description |
|---|---|---|
| `receive-msg-preallocate` | `2000` | Initial `malloc` size for each inbound message (`kazoo_node.c:1577`). `0` = use ei's own growth. |
| `event-stream-preallocate` | `8192` | Initial size for each encoded event (`kazoo_event_stream.c:192`). |

Buffers grow automatically; these affect performance, not correctness.

### 4.5 Resilience
| Param | Default | Description |
|---|---|---|
| `io-fault-tolerance` | `3` | Consecutive EIO receive errors before the node is dropped (`kazoo_node.c:1661-1673`). If set below 1 the code resets it to **10**, not 3. |
| `io-fault-tolerance-sleep-micro` / `-ms` / `-sec` | 100 ms | Sleep between EIO retries. Alternative units for one value; the last one wins. |

### 4.6 Config fetch and data
| Param | Default | Description |
|---|---|---|
| `delay-before-initial-fetch-micro` / `-ms` / `-sec` | 10 s | Delay before mod_kazoo fetches config from Kazoo (`kazoo_ei_utils.c:950`). |
| `expand-headers-on-fetch` | `true` | Replaces `$${var}` in XML returned by Kazoo with FreeSWITCH **global** variables (`kazoo_fetch_agent.c:58-95, 321`). |
| `json-term-encoding` | tuple | `map` = Erlang maps; anything else = `{[{K,V}]}`. Non-legacy only. |
| `legacy-events` | `false` | Default legacy flag for new nodes (section 3). |
| `send-all-headers` | `false` | Legacy only: send every header, skip `<event-filter>`. |
| `send-all-private-headers` | `true` | Legacy only: always send headers starting with `variable_sip_h_`, `sip_h_`, `P-`, `X-`. |
| `kazoo-var-prefix` | `ecallmgr_;cav_` | `;`-separated prefixes. Matching `variable_<prefix>*` headers are always kept in legacy events (`kazoo_event_stream.c:97`) and listed by `erlang event_filter` (`kazoo_api.c:197`). |
| `set-profile-vars-prefix` | `effective_;origination_` | `;`-separated prefixes. When a variable with one of these prefixes is set through mod_kazoo's own setters (`kz_set`/`kz_multiset`/`kz_uuid_multiset` apps, `kz_uuid_setvar*` APIs), the matching caller-profile field is also set (`kazoo_utils.c:50-61`, `kazoo_dptools.c:105`, `kazoo_commands.c:151,225`). |

### 4.7 Runtime node options
`erlang node <nodename> option <name> [value]` (`kazoo_api.c:50, 89-118`):

| Option | Values |
|---|---|
| `event-stream-framing` | 1, 2 or 4 (the config accepts 1 to 4) |
| `event-stream-keepalive` | true/false |
| `enable-legacy` | true/false |

---

## 5. Tuning the settings

All of these depend on traffic. Treat them as starting points to check under load.

### 5.1 The node loop
Each connected node has one `handle_node` thread plus N workers (`kazoo_node.c:1788-1799`). The loop repeatedly sends up to `send-msg-batch-size` queued messages, then blocks in receive for up to `receive-timeout` (`kazoo_node.c:1592-1620`).

Everything mod_kazoo sends to Kazoo goes through that queue: replies to every request (`kazoo_node.c:1340`), bgapi results (`:354`, `:409`) and **XML fetch requests** (`kazoo_fetch_agent.c:244`). So when Kazoo is quiet, an outbound message can wait a full `receive-timeout`. At the defaults an idle node sends at most ~10 messages per 200 ms.

- **Keep `receive-timeout` low** (shipped: 1 ms). It is the biggest latency lever and it eats into the 3 s fetch limit. Avoid `0`: what erl_interface does with a 0 ms timeout is not in these files.
- **Raise `send-msg-batch-size`** (e.g. 50–100) for bursty outbound traffic. Trade-off: a large batch delays reading the next inbound message.
- **Keep `node-sender-queue-timeout` at 0.** Anything else makes the loop wait on an empty queue before it reads inbound data.
- **Never set `node-receiver-queue-timeout` to 0.** At 0 the code uses a non-blocking pop (`kazoo_ei_utils.c:1107`), so every idle worker spins and burns CPU.
- **`node-worker-threads`** multiplies by connected nodes. Raise it if inbound requests back up; lower it with many nodes and little load.

### 5.2 Event stream
- An event at or above 2^(8×framing) bytes is **dropped** with only an error log (`kazoo_event_stream.c:337-341`). At framing 2 that is about 64 KB. `KZ_CDR` carries `_json_callflow`, `_json_channel_stats` and `_json_application_log`, so long calls can exceed it. **Use 4.**
- ecallmgr reads `tcp_packet_type` (default 4), sets `event-stream-framing` on each FreeSWITCH node, then connects with the same `{packet, N}` (`ecallmgr_fs_event_stream_sup.erl:16,62`, `ecallmgr_fs_event_stream.erl:84-86`). The kazoo.conf value is overridden once ecallmgr connects.
- **Never set `event-stream-queue-timeout` to 0** (same spin, per stream).
- Event-stream sockets bind to `listen-ip` on **random ports** (`kazoo_event_stream.c:444`). Firewalls must allow them.

### 5.3 Buffers
With DEBUG logging, look for `Increased received message buffer size to N` and `Increased event stream buffer size to N`. If frequent, raise the preallocation toward the typical size. Each in-flight message costs that much memory.

### 5.4 Identity and security
- Use a fixed `listen-port` (shipped: 6031).
- Use `cookie-file` (0600) and remove the inline `cookie`. The cookie is printed in plain text: at load (`Set cookie: …` / `Set cookie from file …` at INFO), by the `erlang` status API (`kazoo_api.c:140`) and in failed-connection warnings (`kazoo_ei_utils.c:1085`).
- `nat-map` only makes sense with a fixed `listen-port`. Event streams request a mapping on port 0, so they never get a usable one.

### 5.5 Resilience
Raise `io-fault-tolerance` and/or the sleep to ride through brief network trouble; lower them to fail over faster. Note that each retry pass blocks that node's outbound queue for the sleep. See [section 12](#12-connection-failures-and-recovery).

### 5.6 Config fetch
- Lower `delay-before-initial-fetch-*` (e.g. 2–3 s) to get Kazoo's event-filter sooner after a reconnect.
- Disable `expand-headers-on-fetch` only if Kazoo's XML must pass a literal `$${…}` through unchanged.

### 5.7 Suggested starting point
1. `legacy-events=true` (with the provided ecallmgr).
2. Keep `receive-timeout=1`, `event-stream-framing=4`, `node-sender-queue-timeout=0`.
3. `cookie-file` (0600) instead of `cookie`.
4. Fixed `listen-port`; open the event-stream port range on `listen-ip`.
5. Raise `send-msg-batch-size` if outbound bursts are common.
6. Size the preallocate values from the debug logs.
7. Keep both queue timeouts above 0.
8. Set `io-fault-tolerance` to match your failover preference.

---

## 6. `<tweaks>`

```xml
<tweaks default="true|false">
  <tweak name="…" value="true|false"/>
</tweaks>
```

All 12 tweaks are on by default (`kazoo_ei_config.c` `kz_set_tweak` calls). `default` sets all of them first; each `<tweak>` then overrides one.

| Tweak | Effect |
|---|---|
| `interaction-id` | Creates and propagates `Call-Interaction-ID` to peer, outgoing, loopback and transferred legs. |
| `switch-uri` | Sets `Switch-URL` and `Switch-URI` from `sofia_profile_url`. |
| `caller-id` | On inbound legs, overrides caller ID from `Endpoint-Caller-ID-Name/Number`. |
| `replaces-call-id` | Copies bridge variables from the call named in a SIP Replaces. |
| `loopback-vars` | On loopback B-legs, turns `Export-Loopback-*` and `sip_loopback_*` into real variables and clears `ecallmgr_*`. |
| `transfers` | Handles attended-transfer events and carries the interaction ID across; other transfer handlers only log. |
| `bridge` | Master switch for the next two. |
| `bridge-replaces-call-id` | Fires a synthetic CHANNEL_BRIDGE, and an UNBRIDGE on hangup, for Replaces bridges. |
| `bridge-variables` | Copies Call-Control-*, interaction ID, Switch-URI and similar variables from the older leg to the newer one on bridge. |
| `restore-caller-id-on-blind-xfer` | Sets `execute_on_blind_transfer=kz_restore_caller_id`. |
| `export-vars` | Parsed, but no code in the provided files checks it. No effect. |
| `bridge-replaces-aleg` | Parsed, but no code in the provided files checks it. No effect. |

Source: `kazoo_tweaks.c`.

---

## 7. `<variables>`

```xml
<variables>
  <variable name="…" value="…"/>
</variables>
```

Sets FreeSWITCH global (core) variables at load. If the live file has no `<variables>`, the embedded default's are used (`kazoo_ei_config.c:442-457`).

---

## 8. `<event-filter>`

```xml
<event-filter>
  <header name="…"/>
</event-filter>
```

The whitelist of headers sent in **legacy** events. If absent, a large built-in list is used (`create_default_filter`, `kazoo_ei_utils.c`). Attributes on `<event-filter>` itself are ignored.

With the provided ecallmgr, Kazoo supplies this list: mod_kazoo fetches it with `Action=request-filter` after `delay-before-initial-fetch`, and ecallmgr answers with its `FS_EVENT_FILTERS` list (`ecallmgr_fs_config.erl:533-536`, `ecallmgr.hrl:544-549`). Until that fetch completes, the built-in C list applies.

---

## 9. `<definitions>`, `<event-handlers>`, `<fetch-handlers>`

These sections drive **non-legacy** mode only. With the provided ecallmgr they are effectively unused (section 3.3).

### 9.1 `<definitions>`
```xml
<definitions>
  <definition name="…">
    <filters>…</filters>
    <field …/>…
  </definition>
</definitions>
```
Named, reusable blocks of filters and fields. A field uses one with `<field name="<definition>" type="reference"/>`. References are resolved at parse time, so a definition must be defined before any definition that references it.

### 9.2 `<event-handlers>`
```xml
<event-handlers>
  <profile name="default">
    <filters>…</filters>
    <fields>…</fields>
    <logging>…</logging>
    <events>
      <event name="EVENT_NAME or subclass::name">
        <filters>…</filters>
        <fields>…</fields>
        <logging>…</logging>
      </event>
    </events>
  </profile>
</event-handlers>
```
- Only the profile named **`default`** is used.
- Processing order for each event (`kazoo_message.c:403-461`): profile filters → event filters → JSON init (verbose copy) → `Event-Timestamp` → profile fields → event fields.
- An event bound by Kazoo with no `<event>` entry logs `Event binding to an event without profile in non legacy mode` (`kazoo_event_stream.c:600`) and can crash FreeSWITCH (section 14).

### 9.3 `<fetch-handlers>`
```xml
<fetch-handlers>
  <profile name="dialplan">
    <params>
      <param name="fetch-timeout" value="…"/>
      <param name="fetch-section" value="dialplan"/>
    </params>
    <fields>…</fields>
    <logging>…</logging>
  </profile>
</fetch-handlers>
```
- The profile name selects the XML section (`configuration`, `directory`, `dialplan`, `channels`, `languages`, `chatplan`) unless `fetch-section` overrides it.
- `fetch-timeout` default 2000000. **Only sent to Kazoo as the `Fetch-Timeout` header** (`kazoo_fetch_agent.c:201`); see section 11.
- Fetch profiles do not read `<filters>`.

---

## 10. Filters, fields and logging

### 10.1 `<filters>`
```xml
<filter name="…" value="…" type="include|exclude" compare="…"/>
```
| Attribute | Values |
|---|---|
| `type` | `exclude` (default): drop on match. `include`: drop on no match. |
| `compare` | `value` (default): exact match. `prefix`: any header **name** starts with `value` (`name` ignored). `list`: header value starts with any `\|`-separated item. `exists`: header present (forced when there is no `value`). `field`: equals another header's value. `regex`: **not implemented**, always false. |
| `name` | Header name. A name starting with `$` is expanded as a `${…}` expression first. |

Filters are evaluated in order; the first one that triggers stops processing (`kazoo_message.c:126-140`).

### 10.2 `<fields>`
```xml
<fields verbose="true|false">
  <field name="…" value="…" as="…" type="…" serialize-as="…" as-array="…" exclude-prefix="…"/>
</fields>
```
- `verbose` (default `true`): copy **all** event headers first, then apply the fields.

| Attribute | Description |
|---|---|
| `name` | Source header (or output key for `static`). `_body` copies the event body. |
| `value` | Used by `static`, `expand`, `first-of`. |
| `as` | Output key. Ignored by `static`. |
| `type` | `copy` (default), `static`, `first-of` (`\|` list; an item starting with `#` is a literal), `expand` (`${}` expression), `prefix` (all headers starting with `name`), `group` (children go into the parent object), `reference` (a definition). Unknown types fall back to `copy`. |
| `serialize-as` | `string` (default), `number`, `boolean`, `object`, `raw` (parsed JSON). |
| `as-array` | Wraps a single value in an array. |
| `exclude-prefix` | For `prefix` fields, removes the prefix from key names. |

A field may nest its own `<filters>` and `<fields>`.

### 10.3 `<logging>`
```xml
<logging>
  <log name="trace|filtered-event|filtered-field|…" value="SWITCH_LOG_DEBUG or number"/>
</logging>
```
Allowed in a profile, an event or a fetch profile. Names are prefix-matched: success, failed, info, warn, time, filtered-event, filtered-field, trace, debug, error, hashing. **Only `trace`, `filtered-event` and `filtered-field` are used by the code**; the rest are parsed and ignored.

---

## 11. Timeouts explained

Three values are called "fetch timeout", plus `receive-timeout`:

| Name | Where | Value | What it does |
|---|---|---|---|
| `fetch-timeout` param | kazoo.conf fetch profile → `kazoo_fetch_agent.c:201` | shipped 3500000 | **Nothing functional.** Sent as the `Fetch-Timeout` header, which ecallmgr never reads. |
| mod_kazoo real wait | `kazoo_fetch_agent.c:281` | **3 s, hard-coded** | How long a FreeSWITCH thread waits for the XML reply. |
| ecallmgr `fetch_timeout` | `ecallmgr.hrl:17`, `ecallmgr_fs_node.erl:264-271` | 2600 ms default (Kazoo DB) | How long ecallmgr waits over AMQP for the Kazoo apps. A TODO at line 270 notes it should eventually come from mod_kazoo. |
| `receive-timeout` | `kazoo_node.c:1620` | 200 ms default | Node-loop polling interval (section 5.1). Not a failure timeout. |

### 11.1 The hard-coded 3 s
File: `kazoo_fetch_agent.c`, function `fetch_handler` (starts at `:104`). This one function serves every fetch section (dialplan, directory, configuration, channels, languages, chatplan), so the same 3 s applies to all of them.

**The wait** (verbatim, `kazoo_fetch_agent.c:270-294`):
```c
	switch_mutex_lock(agent->replies_mutex);

	switch_thread_rwlock_unlock(agent->lock);

	if (!sent) {
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_ERROR,
						  "Unable to queue %s XML request (%s) to any handler on node %s\n", section, reply.uuid_str,
						  client_node);
	} else if (!reply.xml_str) {
		switch_time_t timeout;

		timeout = switch_micro_time_now() + 3000000;
		while (switch_micro_time_now() < timeout) {
			/* unlock the replies list and go to sleep, calculate a three second timeout before we started the loop
			 * plus 100ms to add a little hysteresis between the timeout and the while loop */
			switch_thread_cond_timedwait(agent->new_reply, agent->replies_mutex,
										 (timeout - switch_micro_time_now() + 100000));

			/* if we woke up (and therefore have locked replies again) check if we got our reply
			 * otherwise we either timed-out (the while condition will fail) or one of
			 * our sibling processes got a reply and we should go back to sleep */
			if (reply.xml_str) {
				break;
			}
		}
```

**What happens when it expires** (verbatim, `kazoo_fetch_agent.c:329-340`):
```c
	} else if (sent) {
		if (sent_pid_set) {
			switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE,
							  "Request for %s XML (%s) to node %s handler %s <%d.%d.%d> timed-out after %dms\n",
							  section, reply.uuid_str, sent_node, sent_pid.node, sent_pid.creation, sent_pid.num,
							  sent_pid.serial,
							  (unsigned int)(switch_micro_time_now() - now) / 1000);
		} else {
			switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "Request for %s XML (%s) timed-out after %dms\n",
							  section, reply.uuid_str, (unsigned int)(switch_micro_time_now() - now) / 1000);
		}
	}
```

- `3000000` is in microseconds (3 s). There is no setting for it; `profile->fetch_timeout` is not used here (11.2).
- The clock starts after the request is queued to the node's send queue, not when ecallmgr receives it.
- On expiry the function returns no XML. A late reply is discarded: the pending entry is removed (`:296-315`), and `fetch_reply()` returns `SWITCH_STATUS_NOTFOUND` (`:782-806`). The NOTICE log line above is the one to search for: `Request for dialplan XML (<uuid>) to node <node> handler ... timed-out after <ms>ms`.

### 11.2 The `fetch-timeout` param in the code
The `fetch-timeout` param in a `<fetch-handlers>` profile is read, stored and sent to Kazoo as a header. Nothing uses it to time the wait.

**1. Parsed from kazoo.conf.xml** (`kazoo_ei_config.c`, `kazoo_config_fetch_handler`, starting at `:582`):
```c
// kazoo_ei_config.c:588
int fetch_timeout = 2000000;
...
// kazoo_ei_config.c:631-635
if (!strncmp(var, "fetch-timeout", 13)) {
    fetch_timeout = atoi(val);
} else if (!strncmp(var, "fetch-section", 13)) {
    fetch_section = switch_xml_parse_section_string(val);
}
...
// kazoo_ei_config.c:647
profile->fetch_timeout = fetch_timeout;
```
The default when the param is absent is 2000000 (the shipped kazoo.conf.xml sets 3500000; section 13).

**2. Stored on the fetch profile** (`kazoo_fields.h`):
```c
// kazoo_fields.h:177
int fetch_timeout;
```

**3. Only use: a header on the fetch request** (`kazoo_fetch_agent.c`):
```c
// kazoo_fetch_agent.c:201
switch_event_add_header(event, SWITCH_STACK_BOTTOM, "Fetch-Timeout", "%u", profile->fetch_timeout);
```
These are the only references to `fetch_timeout` in the mod_kazoo sources. The provided ecallmgr never reads the `Fetch-Timeout` header.

**4. The wait itself is hard-coded** (`kazoo_fetch_agent.c:278-294`, shown in 11.1): `timeout = switch_micro_time_now() + 3000000;` does not reference `profile->fetch_timeout`.

### 11.3 One dialplan fetch, end to end
1. FreeSWITCH needs XML; mod_kazoo queues the request and starts its 3 s clock.
2. The request waits in the node's outbound queue, up to `receive-timeout` if Kazoo is quiet.
3. ecallmgr asks the Kazoo apps, waiting up to 2.6 s; authz runs in parallel under the same limit (`ecallmgr_fs_router_util.erl:42-47`, `ecallmgr_fs_authz.erl:157-161`).
4. ecallmgr returns XML. Inside 3 s it is used; otherwise it is discarded.

That leaves about 400 ms for mod_kazoo queueing, network hops and XML building. ecallmgr sends **no reply at all** (FreeSWITCH waits the full 3 s) when:
- no route response arrives in time (`ecallmgr_fs_router_util.erl:52-53`);
- the node's SIP URL is not yet known (`ecallmgr_fs_route.erl:105-107`).

---

## 12. Connection failures and recovery

### 12.1 How `io-fault-tolerance` works
It is mod_kazoo's own counter around one receive call, not Erlang distribution retrying (`kazoo_node.c:1620-1673`):
1. The loop calls `ei_xreceive_msg_tmo` once per pass.
2. On `EIO`, `fault_count` is incremented and logged.
3. Below the limit: sleep, send queued messages, try the receive again on the same socket. Nothing is resent or reconnected.
4. At the limit: the node is torn down.
5. The count resets on any tick, message, or ETIMEDOUT/EAGAIN, so only **consecutive** EIO errors count.

Defaults (3 × 100 ms) drop a node after the third EIO in a row.

**Not covered by `io-fault-tolerance`:**
- A failed **send** drops the node immediately (`kazoo_node.c:1594-1603`). The socket has a hard-coded 3 s send timeout (`KZ_NODE_SEND_TIMEOUT_MS`, `kazoo_node.c:40,86`).
- `EMSGSIZE` and other errors drop the node immediately (`kazoo_node.c:1657-1661, 1676-1686`).

### 12.2 What a dropped node loses
`destroy_node_handler` (`kazoo_node.c:120-150`):
- closes all the node's event streams;
- removes it as an XML fetch client;
- **discards** every queued inbound and outbound message.

### 12.3 Recovery on the ecallmgr side
- On `nodedown`, ecallmgr sleeps 3 s and pings. On success it restarts the node handlers (event streams, fetch bindings, a `config` request); otherwise a pinger retries every 2 s (`ecallmgr_fs_nodes.erl:603-620`, `ecallmgr_fs_pinger.erl:29,100-111`).
- Call control waits `max_timeout_for_node_restart` (default 10 s) for controlled calls (`ecallmgr.hrl:155`, `ecallmgr_call_control.erl:252-258`). Channels are flushed after `node_down_grace_period` (default 10 s, `ecallmgr_fs_pinger.erl:91`).
- During the gap (at least 3 s), every fetch returns nothing immediately: `No %s XML erlang handler currently available` (`kazoo_fetch_agent.c:147-152`).
- After reconnect, the built-in event-filter applies until `delay-before-initial-fetch` passes.

Settings can only widen the EIO margin. Making the link robust (send retries, keeping queued messages across reconnects) would take code changes.

---

## 13. The shipped kazoo.conf.xml

### 13.1 Settings in the file
| Param | File value | Code default |
|---|---|---|
| `listen-ip` | `0.0.0.0` | same |
| `listen-port` | `6031` | `0` |
| `cookie` | `change_me` | ClueCon fallback |
| `shortname` | `false` | same |
| `nodename` | `freeswitch` | same |
| `send-all-headers` | `false` | same |
| `event-stream-preallocate` | `8192` | same |
| `receive-msg-preallocate` | `8192` | `2000` |
| `node-worker-threads` | `5` | `10` |
| `receive-timeout` | `1` | `200` |
| `event-stream-framing` | `4` | `2` |

Commented out: `cookie-file`, `kazoo-var-prefix`, `compat-rel`. Not set: `legacy-events` (so it defaults to false).

### 13.2 Other contents
- `<variables>`: `UNIX_EPOCH_IN_GREGORIAN=62167219200`.
- `<definitions>`: 54. All 161 references resolve, with no forward references. Unreferenced: `interaction-id`, `transfer-source`.
- `<event-handlers>`: profile `default`, 38 events, no profile-level filters/fields/logging. It covers every event in ecallmgr's default bind list (`ecallmgr.hrl:380-414`).
- `<fetch-handlers>`: configuration, dialplan, directory, channels, languages, chatplan; each `fetch-timeout=3500000` and a matching `fetch-section`.
- Not present: `<tweaks>` (all on), `<event-filter>` (built-in list).

### 13.3 Things in the file the code does not act on
| Item | Why |
|---|---|
| `<routing-key><param name="format_fields" …>` on the four `sofia::` events | No code reads `routing-key`. |
| `profile-type="fetch"` on the dialplan profile | Attribute not read. |
| `type="start-with"` in HEARTBEAT | Unknown type, falls back to `copy` of a header named `FreeSWITCH` (`kazoo_config.c:292`). |
| `<logging>` `info`/`success`/`time` on configuration and chatplan | Those levels are never used. |
| `fetch-timeout=3500000` | Header only; real wait is 3 s. |
| HEARTBEAT fields such as `Event-Category=myfreeswitch-category`, `First-/Second-Check-First-Of` | Present in the file; they look like test data. |

---

## 14. FreeSWITCH CLI commands

mod_kazoo registers these API commands. All of them can be run from `fs_cli` (and through any API interface, including ecallmgr). Sources: `kazoo_api.c`, `kazoo_commands.c`, `kz_node.c`.

| Command | Purpose |
|---|---|
| `erlang …` | Status and control of the Erlang side (section 14.1) |
| `kz_uuid_setvar`, `kz_uuid_setvar_encoded` | Set one channel variable |
| `kz_uuid_setvar_multi`, `kz_uuid_setvar_multi_encoded` | Set several channel variables at once |
| `kz_http_put` | Upload a local file over HTTP PUT |
| `kz_expand` | Expand a string with mod_kazoo's expander |
| `kz_eval` | Expand a string against a channel |
| `first-of` | Return the first header/variable that exists |
| `kz_contact` | Look up a Kazoo endpoint's contact through the directory |
| `node.info` | JSON API: node information |

### 14.1 `erlang`

Running `erlang` with no arguments, or with an unknown sub-command, prints the usage text (`kazoo_api.c:482-496`).

| Command | What it does |
|---|---|
| `erlang status` | Version, listener IP:port, **cookie** (plain text), registered node name, compat-rel if set, and each connected node with uptime (`kazoo_api.c:126-171`). |
| `erlang event_filter` | Lists the `<event-filter>` headers plus `<prefix>*` for each `kazoo-var-prefix` (`kazoo_api.c:175-205`). Only relevant in legacy mode. |
| `erlang nodes list` | One line per connected node: `name (ip)`. |
| `erlang nodes count` | Number of connected nodes. |
| `erlang node <node> disconnect` | Clears the node's RUNNING flag, so its loop exits and the node is torn down (section 12.2). Prints `Disconnecting erlang node …`. |
| `erlang node <node> connection` | Uptime, local and remote address of that node's connection. |
| `erlang node <node> event_streams` | For each event stream: `local -> remote for <uptime>` (or `ip:port -> disconnected`), then its event bindings, `CUSTOM <subclass>` for custom events (`kazoo_api.c:264-312`). |
| `erlang node <node> fetch_bindings` | One line per XML section the node is bound to: `XML <section> handler <creation.num.serial>` (`kazoo_fetch_agent.c:649-681, 809-816`). |
| `erlang node <node> option <name>` | Reads a runtime option; prints `+OK <value>` (`kazoo_api.c:63-87`). |
| `erlang node <node> option <name> <value>` | Sets a runtime option for that node only (`kazoo_api.c:89-118`). |

Runtime options (`kazoo_api.c:50`):

| Option | Values | Notes |
|---|---|---|
| `event-stream-framing` | `1`, `2`, `4` | Anything else: `-ERR Invalid event stream framing value`. Applies to streams created afterwards (`kazoo_event_stream.c:437`). ecallmgr sets this itself (section 5.2). |
| `event-stream-keepalive` | true/false | Applies to streams created afterwards. |
| `enable-legacy` | true/false | Switches the node's format from the next event (section 3). |

An unknown option prints `-ERR invalid option <name>`.

Things to know:
- **`<node>` must be the full Erlang node name** (e.g. `ecallmgr@kazoo1.example.com`). The match is `strncmp(peer_nodename, typed, strlen(peer_nodename))` (`kazoo_api.c:383-385`), so a shortened name does not match. Tab completion offers the connected names.
- **An unknown node prints nothing.** The "not found" result is ignored by the command handler (`kazoo_api.c:533-553`).
- `option` is not listed in mod_kazoo's built-in usage text (`kazoo_api.c:482-496`) or tab completion (`:568-575`); its full behaviour is documented above.
- `erlang status` prints the cookie. Restrict who can run API commands.
- Uptime is shown as years/days/hours/minutes/seconds, but days are calculated `% 7` (`kazoo_api.c:162`, `:292`, `:355`), so a node up 10 days shows `3 days`.

### 14.2 `kz_uuid_setvar` / `kz_uuid_setvar_encoded`
```
kz_uuid_setvar <uuid> <var> [value]
```
- Sets one variable on the channel. With no value, NULL is passed as the value.
- `_encoded` URL-decodes the value first.
- Also applies `set-profile-vars-prefix` (section 4.6) and fires a `CHANNEL_DATA` event so Kazoo sees the change.
- Output: `+OK`, `-ERR No such channel!`, `-ERR No variable specified`, or `-USAGE: <uuid> <var> [value]` (`kazoo_commands.c:119-176`).

### 14.3 `kz_uuid_setvar_multi` / `kz_uuid_setvar_multi_encoded`
```
kz_uuid_setvar_multi <uuid> <var>=<value>;<var>=<value>...
kz_uuid_setvar_multi <uuid> ^^|<var>=<value>|<var>=<value>
```
- Default separator `;`. Start the list with `^^X` to use `X` as the separator instead.
- A pair without `=` sets the value to NULL.
- `_encoded` URL-decodes each value.
- Applies `set-profile-vars-prefix` and fires one `CHANNEL_DATA` event (`kazoo_commands.c:186-246`).
- Output: `+OK` if at least one variable was set, `-ERR No such channel!`, otherwise `-USAGE`. **If there is no space after the UUID, it prints nothing** (`goto done` at `kazoo_commands.c:198`).
- ecallmgr uses this command for its multi-variable sets (`ecallmgr_fs_command.erl:19`, `ecallmgr_fs_transfer.erl:61`).

### 14.4 `kz_http_put`
```
kz_http_put <url> <localfile>
```
- **The argument order is URL first, then file.** The built-in syntax string says `localfile url`, but the code takes `url=argv[0]`, `filename=argv[1]` (`kazoo_commands.c:327-336`).
- Exactly two space-separated arguments.
- The URL may start with `{key=value,...}`. Those parameters are parsed but not used (`kazoo_commands.c:328-333`).
- Sends a PUT with `Content-Type` from the file extension (default `application/octet-stream`), follows up to 10 redirects, user agent `freeswitch-kazoo/1.0`.
- **TLS certificate verification is disabled** (`CURLOPT_SSL_VERIFYPEER 0`, `kazoo_commands.c:392`).
- On HTTP 200, 201, 202 or 204: prints `+OK <file> saved to <url>` and **deletes the local file** (`kazoo_commands.c:398-405, 414-417`).
- Otherwise: `-ERR Received HTTP error <code> trying to save <file> to <url>`, and the file is kept.

### 14.5 `kz_expand`
```
kz_expand <string>
kz_expand uuid:<uuid> <string>
```
- Expands `${…}` in the string using all FreeSWITCH global variables, plus the channel's data if `uuid:` is given (`kazoo_utils.c:447-462`).
- Uses mod_kazoo's own expander, the same one used for `type="expand"` fields and `$`-prefixed filter names.
- Output: `+OK <result>`. A `uuid:` with no string after it gives `-ERR invalid argument`. An unknown UUID is silently ignored (globals only).

### 14.6 `kz_eval`
```
kz_eval uuid:<uuid> <string>
```
- Expands the string with FreeSWITCH's standard channel-variable expansion on that channel (`switch_channel_expand_variables_check`, `kazoo_commands.c:519`).
- From the CLI the `uuid:` form is required. Without it there is no session, so it returns `-ERR invalid argument`.
- Unknown UUID: `-ERR invalid session`. Success: `+OK <result>`.

### 14.7 `first-of`
```
first-of <name>|<name>|#default
first-of ^^,<name>,<name>,#default
```
- Returns the value of the first name that exists. With a session it checks channel variables first (also without a leading `variable_`), then the calling event's headers (`kazoo_commands.c:52-114`).
- An item starting with `#`, `!` or `?` is returned as a literal.
- `^^X` changes the separator to `X`. At most 25 items.
- Intended for use inside expansions, as in the shipped `${first-of(variable_debug_call|Call-Debug|#…)}`. From a plain CLI there is no channel or event to search; what FreeSWITCH core does with the missing event is not in these files.
- The found value is passed to `stream->write_function` as the format string, so a value containing `%` may print incorrectly.

### 14.8 `kz_contact`
```
kz_contact <endpoint>@<account>
```
- Runs a `directory` lookup for `location` with `id=<argument>`, `action=call` and `Fetch-Exclude-Cache=true` (`kazoo_commands.c:534-583`). This goes through the normal XML fetch path, so it is answered by Kazoo when the directory is bound.
- Prints the matched node's `value` attribute (a contact/dial string), or `error/subscriber_absent` if nothing is found.

### 14.9 `node.info` (JSON API)
A JSON API, not a plain CLI command (`kz_node.c:91`). It returns:
- `WhApps.freeswitch.Uptime`
- `Runtime-Info`: the output of the `status` JSON API plus `Core-UUID`
- `Modules.available` / `Modules.loaded`
- `Roles.Media`: the output of `sofia.status.info`

How to call a JSON API from `fs_cli` depends on FreeSWITCH core, which is not in these files.

### 14.10 Not covered here
mod_kazoo also registers **dialplan applications** (`kz_set`, `kz_multiset`, `kz_export`, `kz_bridge`, `kz_att_xfer`, `kz_moh` and others, `kazoo_dptools.c:991-1028`). They run inside a call, not from the CLI.

---

## 15. Multiple connected nodes: which one handles an inbound call

### 15.1 Summary
When several Kazoo/ecallmgr nodes are connected, **mod_kazoo picks the node for each XML fetch by simple round-robin, separately for each XML section.** The node that receives the call's **dialplan** fetch runs routing and then becomes the call's controller. There is no health check, no load or latency awareness, no retry on another node, and no setting to change this.

### 15.2 Data structures
For each XML section (configuration, directory, dialplan, channels, languages, chatplan) mod_kazoo keeps one **agent** (`bind_fetch_agent`, `kazoo_fetch_agent.c:398-439`, bound for all six sections at `:685-690`). Each agent has:
- `clients`: one entry per connected Erlang node that has bound that section;
- per client, `fetch_handlers`: the Erlang PIDs on that node that bound it;
- `current_client`: the round-robin cursor.

How entries get there:
- An ecallmgr process sends `bind <section>`. mod_kazoo calls `add_fetch_handler` (`kazoo_node.c:812-850`, `kazoo_fetch_agent.c:719-760`). If the node has no client entry yet, one is created and **added at the head** of the list (`add_xml_client`, `:568-583`). The PID is added at the head of that client's handler list, and mod_kazoo links to the PID.
- In the provided ecallmgr, the per-node route process binds `dialplan` and `chatplan` (`ecallmgr_fs_route.erl:78,85`); other processes bind `configuration` (`ecallmgr_fs_config.erl:77`), `directory` (`ecallmgr_fs_authn.erl:82`) and `channels` (`ecallmgr_fs_channel.erl:458`). So each connected ecallmgr is normally one client with one handler per section.

### 15.3 Selection, step by step
When FreeSWITCH needs XML for an inbound call (`fetch_handler`, `kazoo_fetch_agent.c:104-294`):

1. **Pick the client (node).** Under `current_client_mutex`: take `current_client`, or the head of the list if the cursor is empty, then move the cursor to `client->next` (`:133-145`). When the cursor walks off the end it becomes NULL, so the next request starts again from the head. The source notes `TODO: check kazoo_globals for round-robin boolean or loop all clients` (`:134`); no such setting exists.
2. **Check it.** If there is no client, or the chosen client has **no fetch handlers**, mod_kazoo logs `No %s XML erlang handler currently available` and returns no XML immediately (`:147-152`). It does **not** try the next client.
3. **Check the profile.** If no fetch-handler profile matches the section: `Client is available but there's no profile for %s` and no XML (`:155-160`).
4. **Pick the handler (process) on that node.** It walks that client's handler list, newest first, and queues the request to the first one whose push onto the node's outbound queue succeeds (`:241-263`). It only moves to another handler if the push fails (the queue holds 25000 messages, `MAX_QUEUE_LEN`, `mod_kazoo.h:16`). It never moves to another node.
5. **Wait** up to the hard-coded 3 s for the reply (section 11.1).

Each section has its own cursor, so for one call the `directory` fetch (authentication) and the `dialplan` fetch (routing) can go to **different** nodes.

### 15.4 What the selected node does (provided ecallmgr)
- ecallmgr's `ecallmgr_fs_route` passes the fetch to the dialplan router (`ecallmgr_fs_route.erl:122-155`), which publishes a route request over AMQP and waits up to `fetch_timeout` (section 11).
- On a usable route response it marks the channel `handling_locally` and **starts the call-control and call-event processes on that same ecallmgr** (`ecallmgr_fs_router_call.erl:174-200`). So the node chosen for the dialplan fetch is the node that controls the call from then on.
- Events are not selected this way: every connected node with an event stream receives every event it bound (section 3; `kazoo_event_stream.c` per-binding handlers).

### 15.5 Edge cases
| Situation | Result | Source |
|---|---|---|
| A node's handler process for a section exits, but the node stays connected | The "node" is the whole ecallmgr VM; the handler is one process in it, so its exit does not close the connection. The handler is removed (ERL_EXIT → `remove_fetch_handlers`) but the **client entry stays** with an empty handler list. Every fetch the round-robin lands on it fails immediately with no XML (with 2 nodes, about half of that section's fetches). In the provided ecallmgr the route process is a `transient` worker that rebinds in `init`, so after an ordinary crash the gap is brief (`ecallmgr_fs_route_sup.erl:17,51-55`, `ecallmgr_fs_route.erl:48-55`). If the restarts escalate past the per-node supervisor, the gap can become permanent while the node stays connected (section 15.7). | `kazoo_node.c:1500-1510`, `kazoo_fetch_agent.c:603-647, 147-152` |
| A node is slow or its link is degraded | It still gets its share of fetches; each one waits up to 3 s and is then discarded. No retry elsewhere. | `kazoo_fetch_agent.c:133-145, 278-294` |
| A node disconnects | Its client entry is removed from every section; if the cursor pointed at it, the cursor resets to the head of the list. | `remove_xml_client`, `kazoo_fetch_agent.c:505-566` (cursor reset `:544`) |
| A node connects or binds | Added at the head of the list; it is reached when the cursor next wraps around. | `kazoo_fetch_agent.c:568-583` |
| One node has several handler PIDs for a section | The most recently bound PID gets every request; older ones are used only if queueing fails. | `kazoo_fetch_agent.c:241-263, 744-750` |
| A reply arrives from a different node than the one asked | Accepted: replies are matched only by fetch UUID within the section, not by node. First reply wins. | `fetch_reply`, `kazoo_fetch_agent.c:782-806` |

### 15.6 Operational notes
- To take one ecallmgr out of rotation cleanly, disconnect it (`erlang node <node> disconnect`) rather than leaving it connected with a broken route process, which causes the empty-handler failures above.
- `erlang node <node> fetch_bindings` shows which sections each node has bound (section 14.1). A connected node missing `XML dialplan handler` there is in the empty-handler state.
- What decides **which ecallmgr connects** to a FreeSWITCH node at all is Kazoo configuration (the FreeSWITCH node list in the Kazoo database), which is not in these files.
- `sup ecallmgr_maintenance node_details` (`ecallmgr_maintenance.erl:374`, `ecallmgr_fs_nodes.erl:827-835`) prints a `Supervisor` line and the per-node workers only when the node's supervisor is running. A node shown as connected with no `Supervisor` line has lost its handlers (section 15.7).

### 15.7 ecallmgr supervisor escalation (provided ecallmgr)
What happens when the dialplan handler keeps dying, traced through the uploaded supervisors.

| Level | Supervisor | Intensity | How it is started | Source |
|---|---|---|---|---|
| 1 | `ecallmgr_fs_route_sup` | one_for_one, 5 restarts in 10 s | children `ecallmgr_fs_route`, `ecallmgr_fs_router_call`, `ecallmgr_fs_router_text`, all `transient` | `ecallmgr_fs_route_sup.erl:17-19, 51-55` |
| 2 | `ecallmgr_fs_node_sup` (one per FreeSWITCH node) | one_for_one, 5 restarts in **6 s** | `route_sup` is a child built from `node_modules` (`route` is mapped to `route_sup`); `_sup` modules use `?SUPER_NAME_ARGS`, workers are `transient` | `ecallmgr_fs_node_sup.erl:108-112, 137-144, 170` |
| 3 | `ecallmgr_fs_sup` | one_for_one, 5 in 10 s | each node supervisor is added with `?SUPER_NAME_ARGS_TYPE(Node, 'ecallmgr_fs_node_sup', Args, 'transient')` | `ecallmgr_fs_sup.erl:42, 71-75` |
| 4 | `ecallmgr_sup` | one_for_one, 5 in 10 s | `?SUPER('ecallmgr_fs_sup')` | `ecallmgr_sup.erl:17-20, 49-53` |

How `ecallmgr_fs_route` exits (`ecallmgr_fs_route.erl`):
- It traps exits and binds `dialplan` and `chatplan` from `init` (`:48-55`). A failed bind stops it with the error as the reason (`:78-89`), an abnormal exit, so it is restarted and rebinds.
- A linked `EXIT` with `noconnection` stops it with `{shutdown, noconnection}` (`:137-138`); any other linked `EXIT` stops it with that reason (`:139-140`).

The chain, using standard OTP supervisor rules (not in these files: a `transient` child is restarted only after an abnormal exit; a supervisor that exceeds its intensity terminates its children and exits with reason `shutdown`):
1. Crash or failed bind: `route_sup` restarts the route process, which rebinds. Gap is brief (section 15.5).
2. More than 5 restarts in 10 s: `route_sup` exits with `shutdown`. Whether `ecallmgr_fs_node_sup` restarts it depends on the restart type in `?SUPER_NAME_ARGS`, which is defined in kazoo_stdlib and **not in the uploaded files**. If it is not restarted, that ecallmgr has no dialplan or chatplan handler for this node while the node stays connected.
3. More than 5 child restarts in 6 s in `ecallmgr_fs_node_sup`: it exits with `shutdown`, and all of that node's handlers in this ecallmgr stop (config, event stream, authn, route, and so on). Because it is a `transient` child of `ecallmgr_fs_sup` and `shutdown` is a normal exit, **it is not restarted**. mod_kazoo sees each handler's link exit and removes the handlers (`kazoo_node.c:1500-1510`), but the distribution connection is still up, so every section keeps an empty client entry for this ecallmgr (issue 18).
4. `ecallmgr_fs_sup` and `ecallmgr_sup` count a restart only when a child exits abnormally, so a `shutdown` from step 3 does not climb further.

Recovery from step 3:
- Nothing in `ecallmgr_fs_nodes.erl` watches the node supervisor. Its only `DOWN` handling is for its own init process (`:473`).
- The node supervisor is removed and re-added only on a `nodedown`: `handle_nodedown` (`:603`) calls `close_node` (`:694-696`, which terminates and deletes the child), then reconnects and calls `ecallmgr_fs_sup:add_node` (`:650`).
- Removing the node in ecallmgr also clears it: `ecallmgr_fs_nodes:remove/1` (`:139-140`) → `rm_fs_node` (`:583`) → `close_node`. Re-adding it then starts a fresh node supervisor.
- So the stuck state lasts until the distribution connection drops or someone runs `erlang node <node> disconnect` in FreeSWITCH, or removes and re-adds the node in ecallmgr.


### 15.8 Other states where a connected node stops answering dialplan fetches
In all of these the node is connected and its dialplan handler is bound, so mod_kazoo keeps sending it fetches. Unlike the empty-handler state (15.5, 15.7), most of them fail only after the full 3 s wait, and FreeSWITCH gets no XML. Each one ties up a FreeSWITCH thread while it waits.

| # | State | What happens | Duration | Source |
|---|---|---|---|---|
| 1 | No SIP URL for the node | Before the first fetch, `ecallmgr_fs_route` asks `ecallmgr_fs_node` for the URL of profile `sipinterface_1`. If it is `undefined`, or the call throws, the fetch is dropped with only a log line ("no sip url available yet" / "failed to include switch_url/uri") and no reply. The lookup is a synchronous `gen_server:call`, so a stuck `ecallmgr_fs_node` stalls fetches for that node (its default timeout is standard OTP, not in the files). | Until a URL is available; permanent if the profile does not exist | `ecallmgr_fs_route.erl:101-121`, `ecallmgr.hrl:29`, `ecallmgr_fs_node.erl:307-312` |
| 2 | No router listening | The route process forwards fetches over gproc to `{route, Node, Section, Context}` and `"*"`. `ecallmgr_fs_router_call` registers only the contexts in `call_routing_bindings` (default: the default FreeSWITCH context). If the call's hunt context is not listed, or the router process is gone while the route process lives, the message reaches nobody. The router is a one_for_one sibling, and a `transient` worker that exits with `{shutdown, noconnection}` is not restarted (OTP rule). | Permanent for an unlisted context; until restart otherwise | `ecallmgr_fs_route.erl:153-154`, `ecallmgr_fs_router_call.erl:26, 78-85, 112-113`, `ecallmgr_fs_router_util.erl:228-234` |
| 3 | Kazoo does not answer the route request | AMQP down, no consumer, or reply later than `fetch_timeout` (2.6 s): ecallmgr logs "did not receive route response" and sends no `fetch_reply`. | While the backend is unhealthy; affects every node equally | `ecallmgr_fs_router_util.erl:44-51` |
| 4 | authz enabled and slow | See section 18. A timeout in `wait_for_authz` sends no reply. | Per call | `ecallmgr_fs_router_util.erl:95-109` |
| 5 | EIO retry window | While the fault count is below `io-fault-tolerance`, the node stays listed but its loop sleeps between retries; replies are not read. | Bounded: up to `io-fault-tolerance` × sleep | `kazoo_node.c:1663-1673` |
| 6 | Full queues | Received queue full (25,000): replies are dropped and the fetch times out. Send queue full: immediate "Unable to queue". | While backlogged | `kazoo_node.c:1637-1643`, `kazoo_fetch_agent.c:244, 276` |

---

## 16. Known issues found in the source

| # | Issue | Location | Impact |
|---|---|---|---|
| 1 | Fetch wait is hard-coded to 3 s; `fetch-timeout` is only a header. | `kazoo_fetch_agent.c:201, 281` | Kazoo replies after ~3 s are discarded. |
| 2 | `first-of` `#literal` uses `++field->list.value[n]`, permanently advancing the stored pointer. | `kazoo_message.c:279` | The literal works once per config load; later events look up a header named after the shortened literal and omit the field. Affects `#FAIL` (shipped lines 754, 889) and `#NONE` (line 926). Non-legacy only. |
| 3 | `event->logging` is read without a NULL check, unlike the lines around it. | `kazoo_message.c:434` (vs `:438`, `:456`) | In non-legacy mode, an event bound without an `<event>` entry (and not dropped by a profile filter) dereferences NULL and can crash FreeSWITCH. |
| 4 | `compare="regex"` is not implemented. | `kazoo_message.c` `FILTER_COMPARE_REGEX` | Always false. |
| 5 | Tweaks `export-vars` and `bridge-replaces-aleg` are never checked. | `kazoo_tweaks.c` | No effect. |
| 6 | Only `trace`, `filtered-event`, `filtered-field` log levels are used. | `kazoo_message.c` | Other `<log>` entries do nothing. |
| 7 | Event-stream sockets request a NAT mapping on port 0. | `kazoo_ei_utils.c:354`, `kazoo_event_stream.c:444` | `nat-map` never maps event streams. |
| 8 | `io-fault-tolerance < 1` resets to 10, not the default 3. | `kazoo_ei_config.c:350` | Surprising fallback. |
| 9 | Events at or above the frame limit are dropped with only an error log. | `kazoo_event_stream.c:337-341` | Silent data loss at framing 1 or 2. |
| 10 | Send failures and non-EIO errors drop the node immediately; queued messages are discarded. | `kazoo_node.c:120-150, 1594-1603` | Fragile under network trouble. |
| 11 | The cookie is printed in logs and the `erlang` status output. | `kazoo_ei_config.c`, `kazoo_api.c:140`, `kazoo_ei_utils.c:1085` | Credential exposure to anyone with log or API access. |
| 12 | `kz_http_put` syntax text says `localfile url`; the code takes `url localfile`. | `kazoo_commands.c:45, 327-336` | Following the help text uploads to the wrong target. |
| 13 | `kz_http_put` disables TLS certificate verification and deletes the local file on success. | `kazoo_commands.c:392, 414-417` | Security exposure; file is gone after upload. |
| 14 | `kz_uuid_setvar` and `kz_uuid_setvar_multi` have their descriptions swapped. | `kazoo_commands.c:588-595` | Misleading `show api` output. |
| 15 | `first-of` passes the found value as a format string. | `kazoo_commands.c:82, 92, 101, 109` | Values with `%` may print incorrectly. |
| 16 | `erlang` uptime calculates days `% 7`. | `kazoo_api.c:162, 292, 355` | Uptimes over a week display wrong. |
| 17 | `erlang node <unknown>` prints nothing; `option` is not listed in the built-in usage text or tab completion. | `kazoo_api.c:482-496, 533-553, 568-575` | Hard to discover and diagnose. |
| 18 | A node whose fetch handler exited keeps an empty client entry and stays in the round-robin; fetches landing on it fail immediately. | `kazoo_fetch_agent.c:147-152, 603-647` | A share of calls (e.g. half with 2 nodes) fail routing until the node rebinds or disconnects; usually brief, because ecallmgr restarts and rebinds the handler, but can become permanent if the restarts escalate past `ecallmgr_fs_node_sup` (section 15.7). |
| 19 | Fetch node selection is plain round-robin with no failover, health or latency awareness. | `kazoo_fetch_agent.c:133-152` | A slow node still receives its share; failed fetches are not retried elsewhere. |
| 20 | ecallmgr `authz_default` kills a call on authz lookup failure only when `authz_default_action` is `deny` **and** `authz_dry_run` is true; with the defaults (`deny`, dry run false) the call is allowed. A `TODO: fix use of authz_default` sits above it. | `ecallmgr_fs_authz.erl:324-334` | "deny" only denies in dry-run mode. Irrelevant when authz is disabled. |

---

## 17. What this guide could not verify

- erl_interface behaviour: what `ei_xreceive_msg_tmo` does with a 0 ms timeout, exactly when it reports EIO, and whether a socket can recover after EIO.
- That mod_kazoo closing its socket produces `nodedown` in ecallmgr (standard Erlang distribution behaviour; the runtime is not in the provided files).
- FreeSWITCH core behaviour after mod_kazoo returns no XML (e.g. trying other bindings or static files).
- `kz_json_history` (used by the `transfer-history`/`transfer-source` definitions) and the `expr`, `regex`, `cond` functions used inside `${…}`.
- Kazoo database settings in your deployment: `tcp_packet_type`, `fetch_timeout`, `fs_cmds`, `fs_additional_events`, `max_timeout_for_node_restart`, `node_down_grace_period`, and the `event_stream` application environment.
- The `kapi_*` and `kz_amqp_worker` modules ecallmgr calls.
- The restart types set by kazoo_stdlib's `?SUPER`, `?SUPER_NAME_ARGS` and `?WORKER_*` macros (kz_types.hrl, not uploaded), and OTP supervisor restart rules (section 15.7).
- Your Kamailio configuration: which reply codes its failure route or dispatcher treats as "try another FreeSWITCH" (section 20).
- That `respond <code>` on an unanswered inbound channel sends that final SIP reply (FreeSWITCH core; ecallmgr relies on it in `ecallmgr_fs_xml.erl:328-341`).
- How Kazoo route responders (e.g. callflow) handle two route requests with the same `Msg-ID`/fetch ID (section 20).
- The Kazoo app that answers `kapi_authz` requests (section 18).

---

## 18. ecallmgr authz

Authz is ecallmgr's per-call billing and limits check (`ecallmgr_fs_authz.erl`). It asks Kazoo over AMQP whether a call may use a resource, and bars or kills it if not. It is **off by default** (`authz_enabled` = false, `ecallmgr_fs_router_util.erl:28`). Toggle it with `sup ecallmgr_maintenance enable_authz` / `disable_authz` (`ecallmgr_maintenance.erl:689-697`).

**Where it runs**
- **Dialplan fetch.** With authz enabled, the router spawns an authz worker alongside the route request (`ecallmgr_fs_router_util.erl:33-37, 57-67`). After the route response, it waits up to 5 s for the result (`:95-109`): `false` → 403 "Incoming call barred" (`:111-125`); `true` → route reply with any authz CCVs merged; timeout → **no reply**. If the route response is an error, it waits for authz but ignores the result (`:84-92`).
- **CHANNEL_CREATE.** Only the ecallmgr whose name matches the call's `Ecallmgr-Node` CCV runs it (`ecallmgr_fs_channel.erl:665-677`).

**Decision chain** (`authorize/3`, `ecallmgr_fs_authz.erl:33-40`, then `:75-152`). The call is allowed without asking Kazoo if any of these is true:
- outbound emergency number;
- authorizing type `mobile`;
- `Channel-Authorized` already set (true allows, false denies);
- destination `conference`;
- channel recovering;
- authz disabled;
- not a global resource, unless `authz_local_resources` is true;
- outbound with no `Resource-ID`;
- inbound from a known non-resource authorizing ID.

Everything else sends an authz request over AMQP with `fetch_timeout` (2.6 s) as its timeout (`:156-168`).

**Outcomes**
- `Is-Authorized` or `Soft-Limit` true → account/reseller CCVs and trunk usage are set, a rating request is spawned, the call is allowed (`:170-262`).
- Not authorized → billing CCVs are set for the CDR and the channel is killed: `USER_BUSY` inbound, `OUTGOING_CALL_BARRED` outbound (`:176-201, 60-69`). `authz_dry_run` = true allows it instead.
- No answer → `authz_default` (`:324-334`); see known issue 20.
- Rating runs after the call is allowed (default timeout 10 s, `:286-322`). If rating fails on a `per_minute` call and `<direction>_rate_required` is true, the channel is killed.

**Timing.** The 5 s wait is a ceiling. The authz request starts alongside the route request and is itself limited to 2.6 s, so it has usually finished by the time the route reply arrives. The 3 s risk comes from the route reply landing late, plus the processing after it.

---

## 19. Reliability recommendations

The main risk to call setup is one design choice: each dialplan fetch goes to exactly one ecallmgr, chosen by round-robin, with no retry and a hard 3 s limit (`kazoo_fetch_agent.c:133-160, 281`). One unhealthy ecallmgr fails about 1/N of calls while every node still shows as connected. These need no code changes:

1. **Keep the route path under 3 s end to end.** Leave ecallmgr's `fetch_timeout` at 2600 ms or lower, never above 3000; later replies are discarded. This is the ecallmgr setting read through `kapps_config` (`ecallmgr_fs_node.erl:264-266`), not the mod_kazoo `fetch-timeout` param, which is only a header and changes nothing (section 11). Route responder speed and AMQP latency are the real budget.
2. **Remove the silent drops (15.8).** Make sure each FreeSWITCH node has the sofia profile `sipinterface_1`, and that `call_routing_bindings` covers every context your calls hunt in.
3. **Keep the EIO window short.** Fetches time out during it, for up to `io-fault-tolerance` × the sleep (shipped: 3 × 100 ms). Don't raise these; lower them to drop and reconnect faster.
4. **Health-check and take sick nodes out of rotation** with `erlang node <n> disconnect` (15.6). Signals:
   - FreeSWITCH log: `No dialplan XML erlang handler currently available`, `Unable to queue dialplan XML request`, `Failed to push erlang received message`.
   - ecallmgr log: `did not receive route response`, `no sip url available yet`, `failed to include switch_url/uri`.
   - State: `erlang node <n> fetch_bindings` missing the dialplan handler; `sup ecallmgr_maintenance node_details` with no `Supervisor` line.
5. **Prefer fewer, healthier ecallmgr nodes per FreeSWITCH node.** Without failover, each extra node is another failure domain taking its 1/N share.

---

## 20. Suggested redundancy plan (future build)

**Status: proposal only, not built.** Changes to mod_kazoo (`kazoo_fetch_agent.c` plus new settings) to fail over between ecallmgr nodes on the same FreeSWITCH box, and to hand the call back to Kamailio for another FreeSWITCH box when this box cannot route it.

### 20.1 Goals
- A timed-out dialplan fetch moves to the next ecallmgr and logs an error.
- When the failover succeeds, the worst case is about 3 s of extra call setup.
- When no ecallmgr can route, the call is rejected quickly with a response Kamailio recognises as "try another FreeSWITCH".

### 20.2 Design
1. **Retry the next node, not the next handler.** In the provided ecallmgr each node has one dialplan handler (`ecallmgr_fs_route.erl:78`; section 15.5, `kazoo_fetch_agent.c:719-760`), so a retry must go to the next client (the next ecallmgr).
2. **Fail over immediately with no wait** when the chosen client has no handlers or the queue push fails.
3. **On timeout, retry the next client with the same fetch UUID.** `fetch_reply` matches only by UUID and the first reply wins (`kazoo_fetch_agent.c:782-806`), so a late answer from the first node is still accepted. The losing ecallmgr gets "unknown or has expired" (`kazoo_node.c:1179-1185`), and because `reply_affirmative` returns `{ok, JObj}` only on acceptance (`ecallmgr_fs_router_util.erl:131-136`), it does not start call control (`ecallmgr_fs_router_call.erl:174-200`). No duplicate call control.
4. **Hard total cap.** If the second node also times out, the call would otherwise wait 3 s plus the second attempt. The cap bounds this.
5. **Circuit breaker per ecallmgr client.** After K consecutive timeouts, skip that client in the rotation for N seconds, so only the first few calls after a failure pay the 3 s.
6. **Special response to Kamailio.** For dialplan fetches, when every client is open in the breaker, the box has no clients, or the retries and cap run out, mod_kazoo returns its own dialplan XML that runs `respond <code> <reason>` in the call's hunt context (read from the fetch params). When the breaker is open, this happens immediately with no wait. ecallmgr already uses the same pattern for route errors (`ecallmgr_fs_xml.erl:328-341`).
7. **Log every failover, breaker trip and special response at ERROR.**

### 20.3 Proposed settings (kazoo.conf.xml `<settings>`)
| Setting | Suggested default | Meaning |
|---|---|---|
| per-attempt fetch timeout | 3000 ms | Wait for one ecallmgr. Replaces the hard-coded 3 s (makes `fetch-timeout` real). |
| fetch retries | 1 | Extra attempts on other clients. |
| total fetch cap | 6000 ms | Maximum time a fetch may take across attempts. |
| breaker threshold | 3 | Consecutive timeouts before a client is skipped. |
| breaker open time | 30 s | How long a tripped client is skipped. |
| failover response code / reason | from your Kamailio config | Sent with `respond` when this box cannot route. |

### 20.4 Implementation notes
- The send buffer is freed by the node thread after it is sent (`kazoo_node.c:1607-1608`), so each attempt needs its own copy.
- The agent read lock is dropped before the wait (`kazoo_fetch_agent.c:272`). The retry must re-lock and re-find a live client, because the first may have been removed.
- Remove empty client entries when their last handler goes (known issue 18), or treat them as "no handlers" for immediate failover.
- Retries help only for node-local failures (15.5, 15.7, 15.8 items 1, 2, 5, 6). If Kazoo itself is slow, every node is slow and a retry adds load; the breaker plus the total cap limit the damage.

### 20.5 Open items before building
- **Kamailio config:** which reply codes its failure route or dispatcher treats as "try another destination" and whether it marks the box down. Needed to choose the response code.
- **Kazoo responders:** how they handle a second route request with the same `Msg-ID`/fetch ID.
- **FreeSWITCH core:** confirm `respond` on an unanswered inbound channel sends that final reply.
- **Testing:** the FreeSWITCH headers are not in the project, so a patch could only be reviewed by hand here.

---

## 21. ecallmgr fetch handling

How the provided ecallmgr answers each XML fetch section that mod_kazoo sends it. Every handler below is a per-FreeSWITCH-node process under `ecallmgr_fs_node_sup`, started from the default `?NODE_MODULES` list (`ecallmgr.hrl:554-564`: config, node, event_stream_sup, authn, channel, conference, notify, recordings, resource, route_sup, …). Each binds its section with `freeswitch:bind/2` from `init`, receives fetches as the legacy 7-tuple `{fetch, Section, Tag, Key, Value, FetchId, Data}`, and does the work in a spawned process so the gen_server is not blocked. mod_kazoo's hard 3 s wait applies to all of them (section 11).

### 21.1 Summary
| Section | ecallmgr module | Bind | Answered how | AMQP wait | Source |
|---|---|---|---|---|---|
| `dialplan` | `ecallmgr_fs_route` → `ecallmgr_fs_router_call` → `ecallmgr_fs_router_util` | `ecallmgr_fs_route.erl:78` | Route request to Kazoo, reply with route XML; start call control if the reply wins | `fetch_timeout` (default 2600 ms) | `ecallmgr_fs_router_util.erl:44-51` |
| `chatplan` | `ecallmgr_fs_route` → `ecallmgr_fs_router_text` → `ecallmgr_fs_router_util` | `ecallmgr_fs_route.erl:85` | Same flow as dialplan, for messages | `fetch_timeout` | `ecallmgr_fs_router_text.erl:187` |
| `configuration` | `ecallmgr_fs_config` | `ecallmgr_fs_config.erl:76-77` | Per config file (21.4) | `fetch_timeout` for `conference.conf` only | `ecallmgr_fs_config.erl:456-459, 495-498` |
| `directory` | `ecallmgr_fs_authn` | `ecallmgr_fs_authn.erl:81-82` | SIP auth / credential lookup (21.5) | `kz_amqp_worker` default (no timeout passed; not in the files) | `ecallmgr_fs_authn.erl:323-326` |
| `channels` | `ecallmgr_fs_channel` | `ecallmgr_fs_channel.erl:458` | Channel lookup for transfers (21.6) | `kz_amqp_worker` default, only on a remote lookup | `ecallmgr_fs_channel.erl:637-643` |
| `languages` | none | none in the uploaded files | mod_kazoo finds no handler and returns no XML | — | `kazoo_fetch_agent.c:147-152` |

`ecallmgr_fs_node:fetch_timeout/1` is the ecallmgr `fetch_timeout` setting (`kapps_config`, category `ecallmgr`, default 2600 ms; `ecallmgr_fs_node.erl:264-271`). Across the uploaded files it is used only by the router (dialplan and chatplan), authz (`ecallmgr_fs_authz.erl:161`) and `conference.conf` fetches. It is unrelated to mod_kazoo's `fetch-timeout` param (section 11).

### 21.2 Dialplan

A dialplan fetch is FreeSWITCH asking "what do I do with this new call?". In ecallmgr, three processes per FreeSWITCH node handle it, all children of that node's `ecallmgr_fs_route_sup` (section 15.7):

| Process | Job |
|---|---|
| `ecallmgr_fs_route` | Owns the FreeSWITCH binding. Receives every dialplan fetch from mod_kazoo and passes it on. Never replies itself. |
| `ecallmgr_fs_router_call` | Picks up fetches for the contexts it registered, asks Kazoo where the call goes, and sends the reply. |
| `ecallmgr_fs_router_util` | Shared code (not a process): builds and publishes the route request, waits for the answer, builds the XML, sends `fetch_reply`. |

#### Flow
```
FreeSWITCH ──fetch──► mod_kazoo ──{fetch,…}──► ecallmgr_fs_route
                         ▲                         │ gproc {route,Node,dialplan,Context} and "*"
                         │                         ▼
                         │                 ecallmgr_fs_router_call ──spawn──► process_route_req
                         │                                                       │ route_req over AMQP
                         │                                                       ▼
                         │                                                Kazoo route responders
                         │                                                       │ route_resp
                         └──────────── fetch_reply (route XML) ◄─────────────────┘
                                                  then, if accepted: start call control on this ecallmgr
```

#### Step by step
**Step 0: startup (once per node).**
- `ecallmgr_fs_route` calls `freeswitch:bind(Node, dialplan)` from `init`. A failed bind stops the process so the supervisor restarts it (`ecallmgr_fs_route.erl:48-55, 78-89`).
- `ecallmgr_fs_router_call` registers a gproc key `{route, Node, dialplan, Context}` for each context in the `call_routing_bindings` setting (default: the default FreeSWITCH context). If any registration fails, it stops with `no_binding` (`ecallmgr_fs_router_call.erl:26, 78-85`; `ecallmgr_fs_router_util.erl:228-234`).

**Step 1: the fetch arrives at `ecallmgr_fs_route`.**
- mod_kazoo sends the legacy tuple `{fetch, dialplan, Tag, Key, Value, FetchId, [CallId | FSData]}`. `FetchId` is the UUID mod_kazoo waits on. `CallId` is the channel UUID. `FSData` is the channel's variables and headers.
- **First fetch only:** the process asks `ecallmgr_fs_node` for the node's SIP URL on profile `sipinterface_1` and caches it as `Switch-URL`/`Switch-URI`. If there is no URL, or the lookup throws, the fetch is **dropped with no reply** and the next fetch tries again (`ecallmgr_fs_route.erl:101-121`; section 15.8).
- With the URL known, it adds `Switch-URL`, `Switch-URI` and `Switch-Nodename` to the data and spawns `handle_fetch`, so the process is free for the next fetch (`:122-136`).

**Step 2: hand-off by context (`handle_fetch`, `:146-154`).**
- It reads the call's hunt context (default if missing) and sends `{route, dialplan, EventName, SubClass, Context, FetchId, CallId, Data}` to everyone registered under `{route, Node, dialplan, Context}` and `{route, Node, dialplan, "*"}`.
- If nobody is registered for that context, the message reaches no one, and **nothing replies** (section 15.8).

**Step 3: `ecallmgr_fs_router_call` takes the message (`ecallmgr_fs_router_call.erl:95-110`).**
- `CallId` undefined: reply at once with an empty response (`:95-103`).
- Event name `REQUEST_PARAMS`: work out the call interaction ID (and set it on the channel if missing, `:120-129`), then spawn `process_route_req` (`:104-110`).
- Any other event name: falls to the catch-all clause, only logged, **no reply** (`:116-118`). Which event name FreeSWITCH puts on dialplan fetches is FreeSWITCH core and not in the files; the code expects `REQUEST_PARAMS`.

**Step 4: decide whether to ask Kazoo (`process_route_req`, `:159-170`).**
- A recovered channel (`variable_recovered` true, i.e. FreeSWITCH restored it after a restart) is not routed again. ecallmgr replies straight away with `park` (`:163-169`).
- Otherwise it strips loopback-channel variables (`ecallmgr_fs_loopback:filter`, `:173`) and calls `search_for_route`.

**Step 5: the route request (`ecallmgr_fs_router_util.erl:25-51, 147-195`).**
- If `authz_enabled` is true, an authz worker starts alongside it (section 18). With authz off, this is skipped.
- `route_req` builds the request: `Msg-ID` = FetchId, `Call-ID`, `Context`, caller ID, `From`/`To`/`Request`, network address and port, custom channel, application and SIP headers, `Switch-*` fields, and CCVs including `Fetch-ID`, the interaction ID and any redirect info.
- `kz_amqp_worker:call` publishes it with `kapi_route:publish_req` and waits up to ecallmgr `fetch_timeout` (default 2600 ms) for the first response that `kapi_route:is_actionable_resp` accepts (`:44-47`). Which Kazoo apps answer, and how "actionable" is decided, is in `kapi_route` and the Kazoo apps, not in these files.

**Step 6a: no answer.** It logs `did not receive route response` and returns. **No `fetch_reply` is sent.** mod_kazoo waits out its 3 s and FreeSWITCH gets no XML (`:49-51`).

**Step 6b: an answer.** With authz off, it sets `Channel-Authorized=true` in the CCVs and calls `reply_affirmative` (`:70-76`). That function:
1. Builds the XML from the response's `Method` (`ecallmgr_fs_xml.erl:237-243`):

   | Method | XML sent to FreeSWITCH | Source |
   |---|---|---|
   | `bridge` | One extension per route in `Routes` that `bridge`s to it (with `bypass_media`, `hangup_after_bridge`, `failure_causes`), then a final extension that `respond`s with `${bridge_hangup_cause}` if every bridge fails | `ecallmgr_fs_xml.erl:249-303` |
   | `park` | Sets CCVs/CAVs, ringback, winning node and bridge ID, then `park` (the usual case: the Kazoo app then drives the call through call control) | `:305-322` |
   | `error` | `respond <Route-Error-Code> <Route-Error-Message>` | `:324-341` |
   | other | A custom XML function if one was passed in, otherwise treated as `error` | `:374-384` |

2. Sends it with `freeswitch:fetch_reply(Node, FetchId, dialplan, XML, 3000)` (`ecallmgr_fs_router_util.erl:131`). mod_kazoo accepts it only if the fetch is still waiting and nobody has replied yet; otherwise it returns an error (`kazoo_fetch_agent.c:782-806`, `kazoo_node.c:1179-1185`).

**Step 7: after the reply (`ecallmgr_fs_router_call.erl:172-205`).**
- Reply **rejected** (too late, or another node won): log only. Nothing else happens on this ecallmgr.
- Reply **accepted** and `Method` is not `error`: mark the channel `handling_locally`, start the call event process and the call control process for this call on **this** ecallmgr (`ecallmgr_call_sup:start_event_process/2`, `start_control_process/5`, with the responder's `Server-ID` as the control queue), and set `Application-Name`/`Application-Node` CCVs on the channel. From here on, this ecallmgr controls the call.
- Reply accepted with `Method` `error`: no call handling is started.

#### Timing
| Stage | Limit | Source |
|---|---|---|
| mod_kazoo waits for any reply | 3 s, hard-coded | `kazoo_fetch_agent.c:281` |
| ecallmgr waits for Kazoo | `fetch_timeout`, default 2600 ms | `ecallmgr_fs_router_util.erl:47`, `ecallmgr.hrl:17` |
| `fetch_reply` call to mod_kazoo | 3 s | `ecallmgr_fs_router_util.erl:131` |

The two waits overlap. The roughly 400 ms between ecallmgr's 2.6 s and mod_kazoo's 3 s is all the time left for the trip from FreeSWITCH to ecallmgr, building the request, building the XML and sending the reply. An answer from Kazoo that arrives at 2.5 s can still miss the 3 s.

#### Outcomes at a glance
| What happened | FreeSWITCH gets | Call controlled by |
|---|---|---|
| Route answered `park` in time | Park XML | This ecallmgr |
| Route answered `bridge` in time | Bridge XML | This ecallmgr |
| Route answered `error` in time | `respond <code>` | Nobody |
| No SIP URL yet / unregistered context / unexpected event name | Nothing; times out at 3 s | Nobody |
| Kazoo did not answer within `fetch_timeout` | Nothing; times out at 3 s | Nobody |
| Answer arrived after mod_kazoo's 3 s | Nothing (reply rejected) | Nobody |
| Recovered channel | Park XML, no Kazoo request | Not started by this path |
| No call ID | Empty response | Nobody |

### 21.3 Chatplan
Same path as dialplan: `ecallmgr_fs_route` binds `chatplan` (`:85`) and `ecallmgr_fs_router_text` registers the same `call_routing_bindings` contexts (`ecallmgr_fs_router_text.erl:26, 78-85`), calls `search_for_route` (`:187`) and starts message handling if its reply wins.

### 21.4 Configuration
`ecallmgr_fs_config` handles `configuration`/`name` fetches (`ecallmgr_fs_config.erl:91-108`) in `process_config_req` (`:161-194`). Any other key gets "not found" (`:109-112`). An exception gets "not found" (`:150-159`).

| Config file | Answer | Source |
|---|---|---|
| `acl.conf` | ACL XML from ecallmgr's ACLs; "not found" if none are configured | `:162-172` |
| `sofia.conf` | Profiles from `fs_profiles` merged with defaults, only if `sofia_conf` is true; otherwise "not found" | `:173-184` |
| `conference.conf` | Profiles and controls from Kazoo over AMQP with `fetch_timeout` | `:185-186, 433-520` |
| `kazoo.conf` | mod_kazoo's own config: only the `request-filter` action is answered (event filter list); everything else is "not found" | `:187-189, 522-545` |
| anything else | `kazoo_bindings` hook `freeswitch.config.<file>`; "not found" if nothing is bound | `:190-194` |

### 21.5 Directory
`ecallmgr_fs_authn` handles `directory`/`domain`/`name` fetches (`ecallmgr_fs_authn.erl:97-106`); other directory fetches get an empty response (`:107-130`). `handle_directory_lookup` (`:168-176`) branches on `action`:
- `sip_auth` with a `sip_auth_response`: look up the device password (`lookup_user`, method `password`).
- `sip_auth` without one but with Kamailio's authorizing ID and type: build the auth response from the Kamailio headers with a random password, **no AMQP** (`kamailio_association`, `:197-214`).
- `reverse-auth-lookup`: `lookup_user`, method `reverse-lookup`.
- `jsonrpc-authenticate`: token validation.
- anything else: "not found".

`lookup_user` checks the local auth cache first and only asks Kazoo on a miss (`maybe_query_registrar`, `:295-299`). The AMQP call passes no timeout (`:323-326`), so it uses `kz_amqp_worker`'s default, which is not in the files. A failed lookup returns "not found" (`:289-290`).

### 21.6 Channels
`ecallmgr_fs_channel` binds `channels` (`ecallmgr_fs_channel.erl:458`) and answers lookups used for transfers:
- Legacy `channel`/`uuid` fetch: reply with the channel's `switch_url` (`:482-483, 546-555`).
- Other channels fetches (`refer-for-channel-id`): build a SIP URL and dial prefix with `X-ecallmgr_*` headers (`:485-487, 558-605`).
- The channel is looked up locally first, then across the cluster with a channel status request over AMQP (no timeout passed, `:620-643`). Not found, or the XML fails to build, returns "not found" (`:608-616, 648-650`).

### 21.7 Reply behaviour to watch
- **Dialplan and chatplan are the only sections where a Kazoo timeout produces no reply at all.** Config, directory and channels reply "not found" or empty on failure, so FreeSWITCH gets an answer (but only if the AMQP wait ends before mod_kazoo's 3 s).
- Directory and channels AMQP waits use the `kz_amqp_worker` default. If that default is above 3 s, mod_kazoo gives up first.

---

## 22. Event streams and firewalls

An event stream is a separate plain TCP connection that carries FreeSWITCH events (channel create, answer, destroy, DTMF, and so on) from mod_kazoo to ecallmgr. Fetches and commands go over the Erlang connection on `listen-port`, but events bypass it so heavy event traffic doesn't block it. Each stream gets its own listening socket on a port the OS picks.

### 22.1 How one is set up
1. An ecallmgr process asks over the Erlang connection: "send me these events" (`handle_request_event`, `kazoo_node.c:1077-1113`).
2. If that process has no stream yet, mod_kazoo creates a listener: `create_socket` → `create_socket_with_port(pool, 0)`. It binds to `listen-ip` on **port 0**, so the OS assigns a free port, then calls listen (`kazoo_ei_utils.c:329-363`; `kazoo_event_stream.c:444`).
3. mod_kazoo replies `{ok, {IP, Port}}`. **The IP is the local address of the Erlang connection**, not `listen-ip` (`kazoo_node.c:1109, 1772`). The port is the one the OS picked.
4. ecallmgr opens a TCP connection to that IP and port with the framing from `tcp_packet_type` and keepalive on (`ecallmgr_fs_event_stream.erl:83-95, 243-245`).
5. mod_kazoo accepts **any** client that connects to the port. If a new client connects, it closes the old one (`kazoo_event_stream.c:282-305`). After that, every event the process asked for is framed and written to the socket.

### 22.2 How many ports
With the defaults, the provided ecallmgr opens **one stream per event group**, with each group in its own process (`ecallmgr_fs_event_stream_sup.erl:18-22, 68-69`):
- 7 FreeSWITCH groups (`ecallmgr.hrl:380-394`);
- 5 custom groups (`:396-413`);
- 1 more if `fs_additional_events` is set (`:377-378`).

That's **12 or 13 random ports per ecallmgr per FreeSWITCH box**. They're rebuilt with new ports on every reconnect.

### 22.3 What this means for firewalls
- There is **no setting for an event-stream port or port range**. The port is always 0 (`kazoo_ei_utils.c:363`). The range the OS picks from is the kernel's ephemeral range, which is OS configuration and not in these files.
- `nat-map` doesn't help either, because it asks for a mapping on port 0 (known issue 7).
- **Workable today:** on each FreeSWITCH box, allow inbound TCP from your ecallmgr IPs only, to any port (or to the OS ephemeral range). That's predictable by source IP, not by port.
- **Watch the IP choice.** ecallmgr is told to connect to the IP its Erlang connection arrived on, but the socket is bound to `listen-ip` (default `0.0.0.0`, `kazoo_ei_config.c:394-396`). If `listen-ip` is set to a specific address that's different from the one ecallmgr reaches, the event stream connection fails.
- **The access controls are network-level only.** mod_kazoo doesn't check who connects, and a new connection replaces the current one, so anything that can reach the port can take over a stream.

### 22.4 Possible code change (not built)
Add an `event-stream-port-range` setting and bind within it using the existing `create_socket_with_port`. It could also accept only the IP of the Erlang node that requested the stream.
