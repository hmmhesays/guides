# ecallmgr: From Callflow to Bridge, SIP Registrations and AMQP Messaging

A short guide to how a callflow turns devices into a FreeSWITCH bridge, how ecallmgr stores SIP registrations and uses them to build bridge strings, and asks the rest of the Kazoo stack for registrations it doesn't hold. Source references point to the Kazoo 4.4 files in this project.

---

## 1. Where registrations live

- `ecallmgr_registrar` keeps live registrations **in memory**, in a local ETS table named `ecallmgr_registrar` that is created in `init/1`.
- The table is a set keyed on `{lower(Username), lower(Realm)}` (`registration_id/2`).
- Each `#registration{}` record holds the contact (current, original and bridge URI), network IP and port, to and from, Call-ID, user agent, expires, the FreeSWITCH node, and the account and authorizing IDs.
- **How it fills:** the registrar consumes `reg_success` events from AMQP and inserts them. A periodic `expire` timer removes stale entries.
- **Restarts:** the table is empty after a restart until new REGISTERs and a `registrar_sync` rebuild it.
- SIP auth credentials are cached separately in `?ECALLMGR_AUTH_CACHE` (a `kz_cache`). That cache is not the registration table.

---

## 2. From callflow to bridge command (cf_* → kz_endpoint)

The callflow VM turns devices, users and ring groups into **endpoint JSON**, wraps it in a `bridge` dialplan command, and publishes that to the call's ecallmgr. The callflow side doesn't build the bridge string.

```
cf_device / cf_user / cf_ring_group          (callflow VM)
 └ kz_endpoint:build(DeviceId, Data + source, Call)   → [endpoint JSON]
 └ kapps_call_command:b_bridge/9
    └ bridge/9 → bridge_command/9              → bridge proplist
    └ send_command/2 → kapi_dialplan:publish_command(ControlQ)
    └ b_bridge_wait → wait_for_bridge          (blocks until bridge result)
                         │ AMQP, the call's control queue
                         ▼
ecallmgr_call_control → ecallmgr_call_command:get_fs_app("bridge")
 └ ecallmgr_fs_bridge:call_command/3           (ecallmgr VM, see section 3)
```

### 2.1 How each module picks its endpoints

| Module | Endpoint resolution | Strategy passed to `b_bridge` |
|---|---|---|
| `cf_device` | `kz_endpoint:build(Id, Data, Call)` for one device | `dial_strategy` (default `simultaneous`) |
| `cf_user` | `kz_endpoints:by_owner_id/3` → `kz_attributes:owned_by(UserId, "device")`, then `build/3` for each device. Failed builds are skipped. | `strategy` (default `simultaneous`) |
| `cf_ring_group` | `resolve_endpoint_ids`: user members become their devices, group members become the group doc's `endpoints`. Drops `disable_until` members and the calling device (`authorizing_id`). Orders by `simultaneous` / `single` / `weighted_random`. Builds each device **in its own spawned process**, gathers results in member order, and sorts by `Endpoint-Delay` for simultaneous. | `simultaneous`, or `single` for everything else. `Ignore-Early-Media` is always `true`, plus `ringback` and `ignore_forward`. Repeats `repeats` times. |

Each module sets `source` (`cf_device`, `cf_user`, `cf_ring_group`) in the properties. kz_endpoint uses it to decide whether a "direct calls only" call forward applies.

### 2.2 Inside `kz_endpoint:build/3`

1. **`get/2`:** reads the device doc from the account DB and caches it in `kazoo_endpoint_cache`. `merge_attributes` adds settings from the owner user and the account, and it sets `Endpoint-ID`, `Endpoint-Type` and `Endpoint-Account-ID`. Deleted or disabled docs are rejected.
2. **`evaluate_rules_for_creation`:** stops on any of these:
   - no `resource_type`
   - owner calling self
   - endpoint calling self (unless `can_call_self`)
   - `enabled = false`
   - DND
   - `exclude_from_queues` while the call is in a queue
3. **`create_endpoints`:** can produce up to two endpoints:
   - **call forward:** `Invite-Format: loopback`, `Route: <forward number>`
   - **the device itself:** skipped if call forward has `substitute = true`
4. **`get_endpoint_type`:** chooses `sip`, `push`, `mobile` or `skype`. For `sip`, `create_sip_endpoint/4` builds:

| Endpoint JSON key | Source |
|---|---|
| `Invite-Format` | `sip.invite_format` (default `username`) |
| `To-User` / `To-Username` | `static_invite` or `sip.username` |
| `To-Realm` | the device's SIP realm, else the account realm |
| `To-DID` | `sip.number`, else the call's `request_user` |
| `To-IP`, `Route`, `Proxy-IP`, `Forward-IP` | `sip.ip`, `sip.route`, `sip.proxy`, `sip.forward` |
| `SIP-Transport`, `SIP-Interface` | the device, else `kazoo_endpoint` config |
| Caller and callee ID, privacy | `get_clid/3`, `kz_privacy` |
| `Codecs`, `Bypass-Media`, `Ignore-Early-Media`, timeouts, `Endpoint-Delay` | device media settings and callflow `Data` |
| `Custom-SIP-Headers`, `Custom-Channel-Vars` | `generate_sip_headers`, `generate_ccvs` |
| `Failover` | a call-forward endpoint when `call_forward.failover = true` |
| T.38 vars | `kapps_call_command:get_inbound_t38_settings/2` |

   Device `formatters` are applied last (`kz_formatters:apply/3`).
5. If the call has a Call-ID and an endpoint has metaflows, `maybe_start_metaflows` casts a `kapi_metaflow` binding.

### 2.3 The bridge command

`kapps_call_command:bridge_command/9` (line 1132) produces:

```
Application-Name: "bridge"
Endpoints, Timeout, Ignore-Early-Media, Dial-Endpoint-Method,
Ringback (kz_media_util:media_path), Fail-On-Single-Reject,
Custom-SIP-Headers, Ignore-Forward,
Export-Bridge-Variables (config: export_bridge_variables)
```

`send_command/2` adds `Call-ID` and default headers (`Server-ID` = the controller queue), then publishes to the call's ecallmgr control queue. If the call has a `custom_publish_fun`, that function is called instead and nothing is published.

### 2.4 What `Call` contributes

kz_endpoint reads these fields from `kapps_call`. Any of them changes the endpoint JSON:

| Field | Effect |
|---|---|
| `account_id`, `account_db` | device fetch, realm, config |
| `authorizing_id` | self-call check, ring group excludes the calling device, T.38 source |
| `resource_type` | required; `audio` vs `sms` rules |
| caller and callee ID, `request_user` | CLID, `To-DID`, T.38 destination |
| `inception` | internal or external CLID, call forward CLID, ring group ringtone |
| CCVs (`Queue-ID`, …) | queue exclusion |
| KVS (`owner_id`, `dynamic_cid`, `rewrite_cid_*`, …) | owner-calling-self check, CID rewriting |

`kapps_call:from_json/1` can set all of these from JSON (`Key-Value-Store` for the KVS).

---

## 3. From bridge command to FreeSWITCH bridge string (ecallmgr)

ecallmgr builds the **whole** bridge app. FreeSWITCH receives a finished `bridge {global vars}[leg vars]sofia/...,...` and runs it.

```
ecallmgr_call_command:get_fs_app("bridge")
 └ ecallmgr_fs_bridge:call_command/3
    ├ kapi_dialplan:bridge_v, Endpoints must be non-empty
    ├ ecallmgr_fs_channel:fetch(UUID, record)     ← needs a live A-leg channel
    ├ handle_ringback, maybe_early_media, maybe_b_leg_events   (act on FreeSWITCH)
    └ routines → xferext list of apps:
       handle_hold_media → handle_secure_rtp → maybe_handle_bypass_media →
       handle_ccvs → handle_cavs → pre_exec → handle_loopback →
       create_command → post_exec (masquerade event + park)

create_command/5
 ├ kz_json:lift_common_properties(Endpoints, ?UNLIFTABLE_KEYS)  → moves shared keys to the bridge level
 ├ "bridge " ++ build_channels_vars/4                            → {global vars}
 └ try_create_bridge_string/2
    └ ecallmgr_util:build_bridge_string/2         (797)   joined by "," or "|"
       └ build_bridge_channels → build_channel     (970–1062)
          └ endpoint_jobj_to_record                (913)   JSON → #bridge_endpoint{}
          └ build_sip_channel/1                    (1107)
```

`build_sip_channel/1` runs these steps on each SIP endpoint:

1. `get_sip_contact`: route, IP, or **registrar lookup** (see below)
2. `maybe_clean_contact`: removes `sip:` / `sips:`
3. `ensure_username_present`
4. `maybe_replace_fs_path`
5. `maybe_replace_transport`
6. `maybe_format_user`: `username`, `e164`, `npan` or `1npan`
7. `maybe_set_interface`: adds the prefix `sofia/<interface>/`
8. `maybe_append_channel_vars`: the `[...]` leg vars

If the registrar returns `not_found`, the `badmatch` is caught and the endpoint's `Failover` is tried. If no channel can be built, `try_create_bridge_string` throws `"registrar returned no endpoints"`.

`get_sip_contact/1` picks the target:


| Endpoint has | Result |
|---|---|
| `invite_format` = `route` / `loopback` | uses `route` as is |
| `ip_address` | uses the IP, with no registrar lookup |
| neither | `ecallmgr_registrar:lookup_contact(Realm, Username)` |

The registration's props are added as leg channel vars through `ecallmgr_fs_xml:build_leg_vars/1`.

---

## 4. Registration lookup: local first, then AMQP

`lookup_contact/2` runs **inside the ecallmgr process that is building the bridge**:

1. `get_registration/2` does an `ets:lookup` on the local table. A hit returns `Bridge-URI` if it is set, otherwise `Contact`.
2. On a miss, it calls `fetch_contact` → `fetch_registration` → `query_for_registration`, which broadcasts a `reg_query` to every ecallmgr through `kz_amqp_worker:call_collect/4`.
3. It takes the newest reply by `Event-Timestamp`.
4. It stores the fetched registration locally only if `ecallmgr.insert_fetched_registration_locally` is `true`. The default is `false`.

---

## 5. Exchanges used

| Exchange | Type | Used for |
|---|---|---|
| `registrar` | topic | `reg_success`, `reg_query`, `reg_flush` |
| `targeted` | direct | replies to a single queue (one consumer, many publishers) |

Both are ordinary exchanges that Kazoo declares itself (`kz_amqp_util:new_exchange/2`). Neither is a RabbitMQ built-in.

**Query routing key** (`kapi_registration:get_query_routing/2`):

```
registration.query.<encoded realm>.<encoded username>
e.g. registration.query.sip%2Eexample%2Ecom.1001
```

- ecallmgr registrars bind with `registration.query.*.*`.
- `kz_amqp_util:encode/1` turns each `.` into `%2E`, each space into `+`, and other unsafe bytes into `%XX`, so a realm stays **one** topic word. An unencoded realm like `sip.example.com` adds extra words and won't match `*.*`.

---

## 6. The AMQP worker

- `kz_amqp_worker` is a gen_listener process **in the ecallmgr VM**. It lives in a poolboy pool, `kz_amqp_pool`, that `kz_amqp_sup` starts.
- Pool size: 150 workers plus 100 overflow by default, set by `pool_size` / `pool_overflow` in the `[amqp]` section of config.ini.
- Each worker has its own queue, bound to `targeted` with **the queue's own name as the binding key** (`kapi_self:bind_q/2`).
- For one request, a worker publishes the query, collects the replies and returns them to the caller.

### Request/reply contract

| Field | Set by | Purpose |
|---|---|---|
| `Server-ID` | worker (`send_request/4`) = its queue name | where responders send replies |
| `Msg-ID` | `maybe_set_msg_id/1` (random hex) | lets the worker match replies to this request |

- Both are fields in the **JSON body**. AMQP `correlation_id` is only a fallback, and this path doesn't set it.
- Responders copy `Msg-ID` and publish to `targeted` with routing key = `Server-ID`.
- The worker drops any message whose `Msg-ID` isn't its `current_msg_id`.

### When collection ends

- **N replies received:** returns `{ok, Responses}`. N is `kz_nodes:whapp_count(ecallmgr, true)`.
- **2000 ms timer fires first:** returns `{timeout, Responses}`.
- **N = 0:** returns `{ok, []}` straight away, without publishing anything.

> ⚠ `fetch_registration` only accepts `{ok, _}`. A `{timeout, Responses}` becomes `{error, not_found}` **even if a reply carrying the registration already arrived**. So one slow or missing ecallmgr can cause a failed lookup after a 2 s delay.

### Returning the worker to the pool

The caller checks the worker back in, in an `after` block around `gen_listener:call`, so it happens on success, timeout and crash alike. The caller's own call timeout is `2000 + ?FUDGE (2600)` = 4600 ms.

---

## 7. Full call path

```
C  (bridge-building process)
│ get_sip_contact → lookup_contact → ETS miss → fetch_registration
│ query_for_registration → kz_amqp_worker:call_collect
│ next_worker → poolboy:checkout ─────────────────────────▶ Pool
│ gen_listener:call(W, {call_collect,...}, 4600) ─────────▶ W
│                                                           │ send_request: Server-ID = Q
│                                                           │ publish_query_req → registrar_publish
│                                                           │ amqp_channel:call ─▶ Broker (registrar, topic)
│                                                           │                        │ registration.query.*.*
│                                          ecallmgr R ◀─────┼────────────────────────┘
│                                          spawn H: handle_reg_query
│                                          ets:select → publish_query_resp(Server-ID)
│                                          ─▶ Broker (targeted, direct, key = Q)
│                                                           │◀─ basic.deliver to queue Q
│                                                           │ handle_event → handle_payload
│                                                           │ Msg-ID match, count >= N or 2 s
│ ◀──────────────────────────── gen_server:reply ───────────┘
│ after: checkin_worker ──────────────────────────────────▶ Pool
│ newest reply → Contact → bridge string
```

**How the processes talk**

| From → To | Mechanism |
|---|---|
| Caller → Pool | poolboy checkout / checkin |
| Caller → Worker | `gen_listener:call`, blocking |
| Worker / Handler → Broker | `amqp_channel:call` publish over the process's channel |
| Broker → Worker / Registrar | `basic.deliver` arriving as an Erlang message |
| Registrar → Handler | `kz_util:spawn`, one process per event |
| Worker → Caller | `gen_server:reply` |

---

## 8. Across zones (federation)

```
Zone A broker                                     Zone B ecallmgr
  registrar ──reg_query──▶ F's queue ───────────▶ listener_federator F
                                                     Server-ID := consumer://F/Q
                                                     ─▶ registrar handles it
  targeted ◀──── key Q ── F's channel ◀──────────── publish to consumer://F/Q
     │                                               kz_amqp_channel:publish splits
     ▼                                               → F's channel, key Q
  queue Q (asker)
```

- The registrar's `'federate'` binding makes `gen_listener` start one `listener_federator` per remote broker (`kz_amqp_connections:federated_brokers/0`).
- Each federator opens an **AMQP channel** (not a queue) to its remote broker, then declares and consumes its own queue there.
- The federator rewrites `Server-ID` to `consumer://<federator pid>/<Q>`. When the reply is published, `kz_amqp_channel:publish/2` unwraps it, sends on the federator's channel to the asker's broker, and uses the plain `Q` as the routing key.

---

## 9. Sending a `reg_query` by hand

Publish to exchange **`registrar`** with:

- **Routing key:** `registration.query.sip%2Eexample%2Ecom.1001`
- **Property** (not a header): `content_type = application/json`. gen_listener only decodes `application/json` and `application/erlang`.
- **Payload:**

```json
{
  "Username": "1001",
  "Realm": "sip.example.com",
  "Fields": [],
  "Event-Category": "directory",
  "Event-Name": "reg_query",
  "Server-ID": "test-response-target",
  "Msg-ID": "12345",
  "App-Name": "ecallmgr",
  "App-Version": "4.4",
  "Node": "manual-test"
}
```

- Bind a queue to **`targeted`** with binding key = the `Server-ID` value, and consume from it.
- Every handled query gets a reply, either `reg_query_resp` or `reg_query_error`. If you get nothing back, check the content-type property, then missing or empty default headers (validation crashes silently), then the routing key encoding.
- Don't set `Node` to a real ecallmgr's node name. That ecallmgr treats the query as its own and only answers with an error.

---

## Not yet verified from source

- `?DEFAULT_HEADERS`, `?KEY_*` and `?KEY_SAFE` (in `kz_api.hrl` / `kz_amqp.hrl`): the exact required header names, and which characters `encode/1` leaves unchanged.
- `kz_nodes:whapp_count/2`: what N counts.
- poolboy internals, such as checkin semantics and owner monitoring.
- The `kz_amqp_assignments:get_channel` fallback when a federator has no channel.
- Who sets the `owner_id` KVS on a live call (probably `cf_exe` or the route handler, but neither is in the project).
- The internals of `kz_attributes:owned_by/3`, `get_clid/3` and `generate_ccvs/2`. They're in the project but haven't been traced line by line.
