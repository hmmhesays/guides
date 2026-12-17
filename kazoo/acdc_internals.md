project_id: a606f4e9-23c6-4093-a62c-79d842b79361
thread_id: 59ccbc27-85b9-4d0d-8014-330d4cad0423

# ACDC 4.4: Crossbar API and Internals Reference

**Version:** 4 (draft) · **Date:** 2026-12-06 · **Ref:** ACDC-019 (covers ACDC-001 to ACDC-018)
**Basis:** source review of the ACDC 4.4 `src/` folder plus supporting Crossbar / Kazoo files (listed at the end). Every statement comes from the code. Where the code doesn't settle a point, it is listed under [Open questions](#11-open-questions). Statements about CouchDB, RabbitMQ or ETS in general are labelled as such.

**Changes from v3** (full read of every file in `src/`, ACDC-017/018):
- **Corrections:**
  - Stats error replies: the four main stats validators **accept** the stats service's error reply, so a bad filter returns at once. Raw stats give an **empty 200**, summaries and current status give a **400**. Only a real timeout waits 2 s ([§3.3](#33-stats-requests), [10.22](#1022-stats-error-handling-is-inconsistent)).
  - `GET /agents/status` with an unknown `status` or no matching agents returns **400**, not an empty result ([§5.3](#53-status)).
  - `flush_call_stat` does **not** delete a call. It marks the call abandoned with reason `INTERNAL ERROR` ([§7.5](#75-retention-archiving-cleanup)).
  - The ETS heir only protects the tables from a single crash; two stats crashes within 5 s wipe them ([§7.2](#72-ets-tables-per-node), [10.42](#1042-two-stats-crashes-in-5-s-wipe-every-ets-table)).
- New sections: [§2.5 Callflow modules](#25-callflow-modules), [§4.14 Announcements](#414-announcements), [§5.8 Agent behaviour](#58-agent-behaviour).
- New issues [10.35](#1035-queue-manager-starts-with-phantom-agents)–[10.56](#1056-unfinished-or-unused-code), including `ring_all` logging agents out ([10.36](#1036-ring_all-logs-out-agents-who-lose-the-race)), phantom agents ([10.35](#1035-queue-manager-starts-with-phantom-agents)), auto-login on restart ([10.39](#1039-an-acdc-restart-logs-in-agents-with-no-known-status)) and lost archive writes ([10.41](#1041-failed-archive-writes-are-never-retried)).
- Q20, Q21, Q27 and Q28 answered; new open questions Q29–Q32 ([§11](#11-open-questions)).
- [§9](#9-configuration-keys) completed with keys found in the full read.

**Changes from v2:**
- **Correction:** `/acdc_call_stats` sorts **descending** by default, not ascending ([§6.1](#61-parameters-handled-by-crossbar_viewload_modb)).
- Open questions Q12–Q19, Q22 and Q26 answered from the Kazoo files; Q20 and Q27 answered as far as the uploaded code allows ([§11](#11-open-questions)).
- [10.1](#101-restart-authorization-is-not-enforced) confirmed: any authenticated user of the account or a parent account can restart agents.
- [10.14](#1014-csv-mangles-or-drops-list-values) confirmed: CSV joins `required_skills` without a separator and drops conversion for chunks with misses.
- [10.20](#1020-connection_timeout-0-means-1-hour) and [10.22](#1022-stats-error-handling-is-inconsistent) completed.
- New issues: [10.32](#1032-agent-priority-is-a-strict-overflow-tier) strict priority overflow, [10.33](#1033-max_queue_size-needs-the-rabbitmq-management-plugin) `max_queue_size` needs the RabbitMQ management plugin, [10.34](#1034-two-status-changes-in-the-same-second-overwrite-each-other) same-second status overwrite.

**Changes from v1:**
- New [§4.3 Queue strategies](#43-queue-strategies) and a full queue-document field review ([§4.2](#42-queue-document)).
- New [§7 How stats work](#7-how-stats-work) (ETS tables, lifecycle, archiving, multi-node behaviour, timeouts).
- Many new issues in [§10](#10-known-issues-and-caveats). Sections from 7 onward are renumbered.

---

## Contents

1. [Overview](#1-overview)
2. [Deployment notes](#2-deployment-notes)
3. [Common behaviour](#3-common-behaviour)
4. [Queues — `/queues`](#4-queues--queues)
5. [Agents — `/agents`](#5-agents--agents)
6. [Call stats — `/acdc_call_stats`](#6-call-stats--acdc_call_stats)
7. [How stats work](#7-how-stats-work)
8. [Data model and views](#8-data-model-and-views)
9. [Configuration keys](#9-configuration-keys)
10. [Known issues and caveats](#10-known-issues-and-caveats)
11. [Open questions](#11-open-questions)
12. [Source files reviewed](#12-source-files-reviewed)
13. [Addendum: context files](#addendum-context-files)

---

## 1. Overview

ACDC ships three Crossbar modules:

| Module | Resource | Purpose |
|---|---|---|
| `cb_queues` | `/queues` | Queue CRUD, roster, queue stats, eavesdrop |
| `cb_agents` | `/agents` | Agent listing, live status changes, queue login/logout, agent stats, restart |
| `cb_acdc_call_stats` | `/acdc_call_stats` | Read-only, chunked export of archived call stats from the MODBs |

**Registration.** `acdc_app:start/2` registers all three modules with `kz_module:application_integrations/1`. You don't need to add them to Crossbar's autoload list, and Crossbar's own `DEFAULT_MODULES` doesn't contain them.

**Base path.** All routes are account-scoped:

```
/v2/accounts/{ACCOUNT_ID}/queues/...
/v2/accounts/{ACCOUNT_ID}/agents/...
/v2/accounts/{ACCOUNT_ID}/acdc_call_stats
```

**Websocket modules.** `bh_acdc_agent`, `bh_acdc_member` and `bh_acdc_queue` are registered at the same time. They are Blackhole subscriptions and aren't covered here.

---

## 2. Deployment notes

### 2.1 How an account gets activated for ACDC
1. Every queue write calls `activate_account_for_acdc/1`. That covers `PUT`, `POST` and `PATCH` on `/queues`, `DELETE /queues/{QID}`, and `POST`/`DELETE` on `/roster`. If the account has no doc in the `acdc` database, the function creates one:
   ```json
   { "_id": "{ACCOUNT_ID}", "pvt_type": "acdc_activation", "pvt_account_id": "{ACCOUNT_ID}" }
   ```
2. At boot, `acdc_init:init_acdc/0` reads `acdc/accounts_listing`, which lists the `acdc_activation` docs. **Only those accounts** get their queues and agents started.
3. Accounts whose queues were created without Crossbar, or before this build, need:
   ```
   sup acdc_maintenance migrate
   ```
4. When an account is deleted, `cb_queues:delete_account/2` removes its activation doc.

### 2.2 Views
`acdc_maintenance:refresh_account/1` installs the views into each account DB and the current MODB with `kz_datamgr:revise_views_from_folder(Db, 'acdc')`. `cb_queues:init/0` creates the `acdc` database and loads `views/acdc.json`. See [§8](#8-data-model-and-views).

### 2.3 Maintenance commands confirmed in code
| Command | Notes |
|---|---|
| `sup acdc_maintenance migrate` | Activate existing accounts (§2.1) |
| `sup acdc_maintenance queue_restart <AccountId> <QueueId>` | Restarts one queue. **Required after changing `strategy`** ([§4.3](#43-queue-strategies)). |
| `sup acdc_maintenance queues_restart <AccountId>` | **Crashes** ([10.21](#1021-queues_restart1-crashes-with-badmatch)). Use `queue_restart` per queue. |
| `sup acdc_maintenance flush_call_stat <CallId>` | Marks one call **abandoned** (`INTERNAL ERROR`); it doesn't delete it ([§7.5](#75-retention-archiving-cleanup)) |
| `sup acdc_maintenance logout_agents <AccountId>` / `logout_agent <AccountId> <AgentId>` | Log agents out |
| `sup acdc_maintenance agent_login` / `agent_logout` / `agent_pause` / `agent_resume` `<AccountId> <AgentId>` | Live agent state. `agent_pause` takes optional seconds; default `acdc.default_agent_pause_timeout` (600). |
| `sup acdc_maintenance agent_queue_login` / `agent_queue_logout <AccountId> <AgentId> <QueueId>` | Live queue login/logout |
| `sup acdc_maintenance current_calls <AccountId> [<QueueId>]`, `current_statuses`, `current_queues`, `current_agents <AccountId>` | Print what this node holds |
| `sup acdc_maintenance queues_summary` / `queues_detail` / `agents_summary` / `agents_detail` (optional account / ID args) | Print running queues and agents on this node |
| `sup acdc_maintenance refresh` / `refresh_account <AccountId>` | Install views; create the current MODB if missing |
| `sup acdc_agent_maintenance status` / `acct_status <Acct>` / `agent_status <Acct> <Agent>` / `acct_restart <Acct>` / `agent_restart <Acct> <Agent>` | Agent process status and restarts |

`queue_restart` and `queues_restart` act on **this node only**. Run them on every ACDC node.

### 2.4 Checklist before go-live
- **Don't use `strategy: most_idle`.** It never connects a call ([10.15](#1015-most_idle-never-picks-a-winner)).
- **Queues with more than 50 agents:** see [10.2](#102-roster-operations-only-see-the-first-page-50-agents).
- **Who can call `POST /agents/{AID}/restart`:** any authenticated user of the account or a parent account ([10.1](#101-restart-authorization-is-not-enforced)). Block it at your proxy if that matters.
- **`max_queue_size`:** only enforced if the RabbitMQ management plugin is reachable ([10.33](#1033-max_queue_size-needs-the-rabbitmq-management-plugin)).
- **Agent priority:** `acdc_agent_priority` is a strict overflow tier, not a weighting ([10.32](#1032-agent-priority-is-a-strict-overflow-tier)).
- **Recording URL:** set `call_recording_url`, **not** `recording_url` ([10.17](#1017-recording_url-is-never-read)).
- **Stats sizing:** every ACDC node holds a full copy of 24 h of per-call stats for every account, and every query scans all of it ([§7](#7-how-stats-work)). Size and load-test with that in mind.
- **Keep `acdc.cleanup_window_s` at 86400 or above**, unless you accept that unranged `/agents/stats` will break ([10.9](#109-agent-stats-default-window-is-a-fixed-24-h)).
- **Don't use `ring_all` with `max_connect_failures` above 0** unless you accept agents being logged out for losing races ([10.36](#1036-ring_all-logs-out-agents-who-lose-the-race)).
- **Agent devices must be registered.** Only devices with a live registration are rung ([10.40](#1040-only-registered-devices-are-rung)).
- **After an ACDC restart,** agents with no recent status are logged in automatically ([10.39](#1039-an-acdc-restart-logs-in-agents-with-no-known-status)). Log them out afterwards if that matters.
- **Multi-zone:** every `[zone]` listed in `config.ini` other than the node's own is federated; with all zones listed everywhere, every node receives every stats event, query and agent command ([§7.7](#77-multi-node-behaviour)).
- **Monitor the archive.** Failed MODB writes are not retried ([10.41](#1041-failed-archive-writes-are-never-retried)).

### 2.5 Callflow modules
These run in `callflow`, not Crossbar, but they change agent and queue state.

| Module (`module` in the callflow) | `data` keys | Behaviour | Issues |
|---|---|---|---|
| `acdc_member` | queue `id`, `priority`, `enter_as_callback` | Puts the caller in the queue | [10.20](#1020-connection_timeout-0-means-1-hour), [10.33](#1033-max_queue_size-needs-the-rabbitmq-management-plugin) |
| `acdc_agent` | `action`: `login` \| `logout` \| `paused` (or `pause`) \| `resume` \| `toggle` \| `toggle_paused`; `timeout` (pause seconds, default 600); `presence_id`; `presence_prefix_agent`; `presence_state` | The agent is found from the calling device's single `hotdesk.users` entry, else the device `owner_id`, else the call's owner. `login` waits 2 s for a reply and plays "invalid" on timeout, even if the login later works. If the callflow has a capture group, it is read as **pause minutes**. | [10.46](#1046-cf_acdc_agent-crashes) |
| `acdc_queue` | `action`: `login` \| `logout`; queue `id` | **Persistent**: edits the user doc's `queues`, then sends `login_queue` / `logout_queue` | [10.47](#1047-cf_acdc_queue-status-matching-is-dead) |
| `acdc_agent_availability` | queue `id`; children `available` / `unavailable` | Asks the queue managers for an agent count. 0 → `unavailable`; anything else, **or an error/timeout**, → `available` | [10.53](#1053-agent-availability-counts-logged-in-agents-not-free-ones) |
| `acdc_required_skills` | `add`, `remove` (lists) | Stores the call's required skills (sorted, unique). Only SBRR queues use them. | — |
| `acdc_wait_time` | queue `id`, `window` (s, optional); children keyed by thresholds in seconds | Takes the highest threshold ≤ the average wait, else the default child. Error → default child. Average = handled − entered over handled/processed calls in ETS; on non-SBRR queues **only calls with no required skills** count. | — |

**Dialling an agent or queue ID directly.** `acdc_listener` answers route requests whose user part equals a queue or user doc ID in the account:
- **Queue ID:** starts a "thief" agent, which is a stub ([10.56](#1056-unfinished-or-unused-code)).
- **User ID** (BLF toggle): can only ever log the agent **out** ([10.48](#1048-dialling-an-agent-id-can-only-log-the-agent-out)). On the login path it would move the device's `owner_id` to the agent.

---

## 3. Common behaviour

### 3.1 Paging
These listings use `crossbar_doc:load_view` and are paged:

- `GET /queues`
- `GET /agents`
- `GET /queues/{QID}/roster`
- the `agents` array embedded in `GET /queues/{QID}`

| Setting | Value |
|---|---|
| Paging on? | API v1: never. v2: yes, unless `paginate=false` is sent |
| Page size | `page_size` request value, otherwise `crossbar.pagination_page_size` (default **50**) |
| Envelope | `start_key`, `page_size`, `next_start_key` |
| `paginate=false` | Loads every page by following `next_start_key` |

### 3.2 Content types and CSV
- If a module leaves content types unset, Crossbar's default applies: **JSON and CSV**. Every ACDC route gets that default except `GET /agents/stats` without `format=verbose`, which offers JSON only.
- `?accept=csv` sends the response to `to_csv` **even when the module didn't offer CSV**.
- `/acdc_call_stats` has its own CSV writer. List-valued columns are mishandled ([10.14](#1014-csv-mangles-or-drops-list-values)).

### 3.3 Stats requests
The stats routes on `/queues` and `/agents` send an AMQP request to the ACDC stats service with `kz_amqp_worker:call/3` and wait **2 seconds**. That limit is hard-coded (`default_timeout()`) and has no config key. Details are in [§7.6](#76-stats-queries-and-the-2-second-timeout). Two things to know:

- **Bad filter values** (unknown `status`, `end_range` in the future, a non-integer range) produce an error reply from the stats service. The caller's validator **accepts** it, so it comes back at once, but what you get depends on the route:

  | Route | Result on an error reply |
  |---|---|
  | `/queues/stats`, `/queues/{QID}/stats` | **200 with an empty `stats` list.** The error is hidden. |
  | `/agents/stats`, `/agents/{AID}/stats` | **200 with an empty list.** The error is hidden. |
  | `/queues/stats_summary`, `/agents/stats_summary` | **400** `"stat request had errors"`, with the stats service's `Error-Reason` |
  | `/agents/status` (not `recent`) | **400** `"stat request had errors"` |

  Only a **real timeout** (no node answers in 2 s) behaves as before: see [3.4](#34-errors) and [10.22](#1022-stats-error-handling-is-inconsistent).
- **The first node to answer wins.** A node that has just restarted answers with empty data, or an error the validator accepts, until it has rebuilt its 24 h window ([10.43](#1043-a-node-with-empty-tables-can-answer-first)).
- **Long ranges are cut short without warning.** On `/queues/stats` and `/agents/stats*`, a range reaching back past the cleanup window (24 h) is moved up to the start of the window. For history, use `/queues/stats_summary` or `/acdc_call_stats`.

### 3.4 Errors

| Situation | Response |
|---|---|
| Schema validation failure (including **enum** values, which are never auto-fixed) | 400, with per-field errors |
| Doc not found, or wrong `pvt_type` | `bad_identifier` |
| Bad stats filter, raw stats (`/queues/stats*`, `/agents/stats*`) | **200, empty result** ([10.22](#1022-stats-error-handling-is-inconsistent)) |
| Bad stats filter, `stats_summary` or current `/agents/status` | 400 `"stat request had errors"` with `Error-Reason` |
| Stats timeout (`cb_queues` raw stats) | `datastore_unreachable` |
| Stats timeout (`cb_agents`, or `stats_summary` on either module) | Generic error with no reason: the error handler itself crashes ([10.22](#1022-stats-error-handling-is-inconsistent)) |
| Eavesdrop AMQP timeout | `timeout` system error, cause `"eavesdrop failed to start"` |
| Eavesdrop other AMQP error | 500 |
| Unknown sub-path or method | 404 / 405 |

---

## 4. Queues — `/queues`

### 4.1 Endpoint summary

| Method | Path | Description |
|---|---|---|
| GET | `/queues` | List queues |
| PUT | `/queues` | Create a queue |
| GET | `/queues/{QID}` | Get a queue, with its `agents` |
| POST | `/queues/{QID}` | Replace a queue |
| PATCH | `/queues/{QID}` | Partially update a queue |
| DELETE | `/queues/{QID}` | Delete a queue |
| GET | `/queues/{QID}/roster` | List the agent IDs on a queue |
| POST | `/queues/{QID}/roster` | Set the roster |
| DELETE | `/queues/{QID}/roster` | Remove **all** agents from the queue |
| GET | `/queues/stats` | Raw per-call stats, all queues (last 24 h at most) |
| GET | `/queues/{QID}/stats` | Raw per-call stats, one queue (last 24 h at most) |
| GET | `/queues/stats_summary` | Totals per queue |
| GET | `/queues/{QID}/stats_summary` | Totals for one queue |
| PUT | `/queues/eavesdrop` | Ring a device and eavesdrop on one call |
| PUT | `/queues/{QID}/eavesdrop` | Ring a device and eavesdrop on a queue |

### 4.2 Queue document

Validated against schema `queues`. Only `name` is required, and fields the schema doesn't list are accepted. The table shows what the **code** reads, which differs from the schema in several places.

| Field | In schema? | Type / rules | Schema default | Read by | Actual behaviour |
|---|---|---|---|---|---|
| `name` | yes, **required** | string, 1–128 | — | queue FSM | Display name |
| `strategy` | yes | `round_robin` \| `most_idle` | `round_robin` | queue manager (**only at start**) | See [§4.3](#43-queue-strategies). The code also supports `skills_based_round_robin` and `ring_all`, but the schema rejects them. |
| `agent_ring_timeout` | yes | integer ≥ 1 (s) | 15 | queue FSM | Sent to the agent as `Ring-Timeout`. The queue's own timer runs **value × 1.6** (15 → 24 s). Missing or ≤ 0 → 5 ([10.19](#1019-agent-ring-timer-is-16-the-configured-value)). Docs saved through Crossbar get the schema default 15 written in ([Q21](#11-open-questions)), so the fallback of 5 only applies to docs written another way. |
| `ring_simultaneously` | yes | integer ≥ 1 | 1 | queue FSM (stored only) | **Never used** ([10.16](#1016-ring_simultaneously-is-ignored)) |
| `agent_wrapup_time` | yes | integer ≥ 0 (s) | 0 | queue FSM | Sent to the agent as `Wrapup-Timeout` |
| `connection_timeout` | yes | integer ≥ 0 (s) | 3600 | `cf_acdc_member`, queue FSM | Max time in queue. 0 or missing → 3600 s **on both sides**; there is no "wait forever" setting ([10.20](#1020-connection_timeout-0-means-1-hour)) |
| `max_queue_size` | yes | integer, 0 = unlimited | 0 | `cf_acdc_member` | Compared with the shared AMQP queue's message count, fetched from the **RabbitMQ management HTTP API**. When full, the callflow continues. If the API can't be reached, the limit is **not enforced** ([10.33](#1033-max_queue_size-needs-the-rabbitmq-management-plugin)). The shared queue also has a hard RabbitMQ `x-max-length` of **1000**. |
| `max_priority` | yes | integer 0–255 | — | `acdc_util`, `kapi_acdc_queue` | RabbitMQ `x-max-priority` of the shared queue. Falls back to `acdc.default_queue_max_priority` when unset. The schema says it can't be changed, but nothing enforces that ([10.6](#106-max_priority-immutability-is-not-enforced)). |
| `enter_when_empty` | yes | boolean | true | queue manager, FSM | Allow callers in with no agents logged in. Applied on refresh. |
| `caller_exit_key` | yes | `0`–`9`, `*`, `#` | `#` | `cf_acdc_member`, FSM | Key that leaves the queue. Also sent to the agent. |
| `moh` | yes | string | — | queue manager | Hold music. Applied on refresh. |
| `announce` | yes | string | — | queue FSM (stored only) | **Unused** (confirmed: not read anywhere, and `member_connect_win` has no field for it) |
| `announcements.*` | yes | object | — | queue manager | Periodic position and wait-time announcements. Applied on refresh. If `media` is present, all four prompts are required (`you_are_at_position`, `in_the_queue`, `the_estimated_wait_time_is`, `increase_in_call_volume`). `interval` ≥ 15, default 30. **Nothing plays unless `position_announcements_enabled` or `wait_time_announcements_enabled` is `true`** ([§4.14](#414-announcements)). |
| `record_caller` | yes | boolean | false | queue FSM | Sent to the agent as `Record-Caller` |
| `recording_url` | yes | URI | — | **nobody** | **Ignored** ([10.17](#1017-recording_url-is-never-read)) |
| `call_recording_url` | **no** | URI | — | queue FSM | **The field that is actually read** for the recording URL |
| `cdr_url` | yes | URI | — | queue FSM | Sent as `CDR-Url`. `notifications.cdr` overrides it. |
| `notifications` | **no** | object | — | queue FSM → agent FSM | Per-event webhook URLs: `pickup`, `hangup`, `cdr`, `recording`. **A missing key falls back to `all`.** `method`: `get` (default) or `post`. The payload has account, agent, queue and call IDs, caller ID, `call_state`, `now` and `agent_username`. HTTP connect/receive timeout 1 s; failures are only logged. The CDR itself is sent by `acdc_util:send_cdr` as a JSON POST, 1 s timeout, up to 3 attempts. |
| `breakout.dtmf` | **no** | string | — | `cf_acdc_member` | Turns on the callback (breakout) key |
| `breakout.classifiers` | **no** | object | — | `cf_acdc_member` | Turns callbacks off for caller number classifications set to `false` |
| `breakout.media.*` | **no** | object | — | `cf_acdc_member` | Prompt overrides: `prompt`, `callback_registered`, `enter_callback_number`, `call_back_at`, `number_correct` |

**Settings in the callflow queue node, not the queue doc** (`cf_acdc_member`):
- `priority`. If absent, the `Call-Priority` custom channel variable is used.
- `enter_as_callback`.

### 4.3 Queue strategies

`acdc_queue_manager:get_strategy/1`:

| `strategy` value | Internal | Allowed by schema? | How the winner is chosen | Status |
|---|---|---|---|---|
| `round_robin` | `rr` | yes | Available agents sit in a priority queue. The agent at the head (highest `acdc_agent_priority`) is taken and put back at the end of its priority level. That agent wins only if it answered the connect request; otherwise nobody wins this round and the queue asks again. | Works as written. Priority is strict ([10.32](#1032-agent-priority-is-a-strict-overflow-tier)). After a queue start, rounds can be wasted on phantom agents ([10.35](#1035-queue-manager-starts-with-phantom-agents)). |
| `most_idle` | `mi` | yes | Intended: the responding agent with the highest `Idle-Time` wins | **Broken: never picks a winner** ([10.15](#1015-most_idle-never-picks-a-winner)) |
| `skills_based_round_robin` | `sbrr` | **no** | The call's required skills (set by `cf_acdc_required_skills`) are matched against the agent's `acdc_skills`. A skill-combination map assigns calls to agents so that rarely-skilled agents stay free for calls only they can take; then round robin. Extra queue workers are started per waiting call. | Code present |
| `ring_all` | `all` | **no** | Every responding agent in the **highest-`acdc_agent_priority` group** of available agents wins at once. The first to answer gets the call; the others are told it was taken. | Code present. Rings only the top group ([10.32](#1032-agent-priority-is-a-strict-overflow-tier)). **Losers are charged a miss and a connect failure** ([10.36](#1036-ring_all-logs-out-agents-who-lose-the-race)). **One caller at a time per node** ([10.37](#1037-ring_all-offers-one-caller-at-a-time-per-node)). |
| anything else / missing | `rr` | — | Treated as round robin without warning | — |

Notes:
- **Skills on a non-SBRR queue:** if a call needs skills but the queue isn't SBRR, the skills are dropped and the manager logs a warning.
- **`ring_all` and SBRR can't be set through Crossbar.** The schema enum rejects them with 400, and non-strict validation only repairs integer and boolean type errors. To use them, either add them to the `queues` schema your deployment has installed, or write the doc directly.
- **How priority ordering works:** `pqueue4` returns the **lowest** number first, and agents are stored as `-1 × acdc_agent_priority` (`acdc_agent_util:agent_priority/1`). So the highest `acdc_agent_priority` comes first. Agents that are busy, ringing or unavailable are removed from the priority queue, so it only holds available agents.
- **Workers per queue (per node):** at start, the number of agents assigned to the queue (or 1 if none; `acdc.queue_worker_count`, default 5, if the view fails). The count grows when more agents are logged in than there are workers, and SBRR grows it to waiting calls + 1. Each worker takes one caller from the shared AMQP queue at a time, so **workers = callers being offered at once on that node**. `ring_all` always has exactly one.
- **Which node takes a new caller:** each queue manager also consumes a named AMQP queue `acdc.queue.manager.<QID>` for `member_call`, so RabbitMQ round-robins new callers across the nodes on that broker. Position announcements run only on the node that took the call.
- **Changing the strategy needs a queue restart.** The manager reads `strategy` only in `init/4`; `refresh` updates only `enter_when_empty`, `moh` and `announcements`. Run `sup acdc_maintenance queue_restart <AccountId> <QueueId>`.

### 4.4 List — `GET /queues`
Returns `[{ "id", "name" }, ...]` from `queues/crossbar_listing`. Soft-deleted queues are excluded. Paged.

### 4.5 Create — `PUT /queues`
- Validates against `queues` and saves with `pvt_type: "queue"`.
- Activates the account.
- Returns the doc with a `Location` header.

```json
PUT /v2/accounts/{ACCOUNT_ID}/queues
{ "data": { "name": "Support", "strategy": "round_robin", "agent_ring_timeout": 20 } }
```

### 4.6 Get — `GET /queues/{QID}`
Returns the queue doc plus `agents` (agent IDs from `queues/agents_listing`). The `agents` array is paged, so it's incomplete beyond 50 agents unless you send `paginate=false`.

### 4.7 Replace — `POST /queues/{QID}`
1. Validates against `queues`.
2. Merges over the existing doc's **private** fields only, so public fields you leave out are dropped.
3. Removes the deprecated `agents` key. **Roster changes made through this route are ignored.**
4. Activates the account.

A running queue picks up `enter_when_empty`, `moh` and `announcements` on refresh. A `strategy` change needs `queue_restart` (§4.3).

### 4.8 Patch — `PATCH /queues/{QID}`
Merges the submitted public fields over the existing doc, validates, then saves the same way as POST.

### 4.9 Delete — `DELETE /queues/{QID}`
- `crossbar_doc:delete/1`. The `should_soft_delete` request value decides soft or hard delete; `crossbar_doc` documents soft delete as the default.
- Activates the account.
- **The queue ID isn't removed from agents' `queues` arrays** ([10.5](#105-deleting-a-queue-leaves-its-id-on-agents)).

### 4.10 Roster
Membership is stored on **each agent's user doc** (`queues` array). The roster routes edit user docs.

| Method | Body | Behaviour | Response |
|---|---|---|---|
| GET `/roster` | — | Agent IDs from `queues/agents_listing` (`reduce=false`), paged | `["{AID}", ...]` |
| POST `/roster` | Array of user IDs | Sets the roster to exactly this list: adds the queue to listed agents who don't have it, removes it from current agents who aren't listed. `[]` removes everyone. Non-user IDs → `bad_identifier`. | Queue doc with `agents` |
| DELETE `/roster` | **Ignored** | Removes the queue from **every** agent currently on the roster (first page only) | Queue doc with `agents` |

### 4.11 Raw stats — `GET /queues/stats`, `GET /queues/{QID}/stats`

| Param | Applies to | Description |
|---|---|---|
| `status` | both | `waiting`, `handled`, `abandoned` or `processed` (the stats service also accepts a list) |
| `agent_id` | both | Calls handled by this agent |
| `queue_id` | `/queues/stats` only | One queue |
| `start_range` / `end_range` | both | Optional range. `end_range` defaults to now. |
| Crossbar `filter_*` | both | Applied to each stat object |

- **No `start_range`:** every call record in ETS for the account (up to 24 h). No time filter and no row cap ([10.7](#107-stats-result-limit-is-ignored)).
- **Start older than the cleanup window, end newer:** start is moved up to the start of the window, without warning.
- **Whole range older than the window:** error; the archive branch isn't implemented ([10.8](#108-ranged-stats-older-than-the-cleanup-window-fail)).
- **`start_range > end_range`:** validation error.
- **`end_range` in the future, unknown `status`, or a non-integer range:** the stats service returns an error, which comes back as **200 with empty `stats`** ([10.22](#1022-stats-error-handling-is-inconsistent)).
- **Response:** `{ "current_timestamp", "stats": [ <call stat>, ... ] }`. One object per call, **not aggregated**. CSV is available.

### 4.12 Summary — `GET /queues/stats_summary`, `GET /queues/{QID}/stats_summary`

| Param | Description |
|---|---|
| `status` | Same values as 4.11 |
| `queue_id` | All-queues route only |
| `start_range` / `end_range` | Optional. The range must be under **32,184,000 s**, a hard-coded limit ([10.10](#1010-stats_summary-range-limit-is-hard-coded)) |

| Source | When | How |
|---|---|---|
| ETS | No `start_range`, or start inside the cleanup window | Scans the per-call summary rows on every request |
| MODB | Start older than the cleanup window | One `call_stats/call_summary` reduce query per queue per month DB, run one after another |

Response:
```json
{ "current_timestamp": <ts>,
  "Summarized": { "{QID}": { "total_calls": N, "abandoned_calls": N,
                             "average_wait_time": S, "average_talk_time": S,
                             "max_entered_position": N, "max_wait_time": S } } }
```
Caveats: [10.23](#1023-multi-month-modb-summaries-add-up-maximums), [10.24](#1024-all-queues-modb-summary-only-covers-running-queues), [10.25](#1025-summary-rows-use-insertarchive-time-not-call-time), [10.26](#1026-ets-average-wait-time-ignores-abandoned-calls-wait).

### 4.13 Eavesdrop — `PUT /queues/eavesdrop`, `PUT /queues/{QID}/eavesdrop`

| Field | Required | Rules / default |
|---|---|---|
| `id` | yes | ID of a **device** doc. That device is rung. |
| `call_id` | `/queues/eavesdrop` only | Must be an active channel |
| `mode` | no | `listen` (default, hears both sides) \| `whisper` (talks to one side) \| `full` (talks to both sides) |
| `timeout` | no | Ring time in seconds, default 20 |
| `caller_id_name`, `caller_id_number` | no | Outbound caller ID shown on the device |

- `/queues/{QID}/eavesdrop` checks that `{QID}` is a queue and sends it as `Eavesdrop-Group-ID`. According to `kapi_resource`, the Call-ID is then ignored and `"all"` is used.
- **Response:** the normalized `eavesdrop_resp`: `Status` `started`\|`error`, plus optional `Eavesdropper-Call-ID` and `Error-Msg`, plus `eavesdrop_request_id`. `Status: error` is still returned as a success response ([10.11](#1011-eavesdrop-error-is-returned-as-success)).

### 4.14 Announcements
Set in the queue doc's `announcements` object (`acdc_announcements`):

| Key | Default | Meaning |
|---|---|---|
| `position_announcements_enabled` | false | Announce the caller's position |
| `wait_time_announcements_enabled` | false | Announce the estimated wait |
| `interval` | 30 s | Time between rounds |
| `media.you_are_at_position`, `media.in_the_queue`, `media.increase_in_call_volume`, `media.the_estimated_wait_time_is` | `queue-*` prompts | Prompt overrides |

- **Nothing plays unless one of the two flags is `true`.** Not for callbacks.
- **Only on the node whose queue manager took the call.** Position comes from that manager.
- **Before the first round,** a 50 ms silence stream is inserted to stop hold music. What that does to MOH depends on ecallmgr (not reviewed).
- **Wait time** = average (handled − entered) over handled/processed calls of the queue in ETS, **excluding calls with required skills**, over the whole ETS window. The request uses the 2 s stats timeout. Spoken in buckets: under 1 min, ≤5, ≤10, ≤15, ≤30, ≤45, ≤60 min, 1 h or more.
- **"Increase in call volume"** plays if the average rose since the last round.
- The interval starts when the prompts are queued, not when they finish.

---

## 5. Agents — `/agents`

An agent is a user doc that has a `queues` field. An empty array still counts.

### 5.1 Endpoint summary

| Method | Path | Description |
|---|---|---|
| GET | `/agents` | List agents |
| GET | `/agents/{AID}` | Agent's user doc |
| GET | `/agents/status` | Current status of all agents |
| GET | `/agents/{AID}/status` (also `/agents/status/{AID}`) | Current status of one agent |
| POST | `/agents/{AID}/status` | Change the live state |
| GET | `/agents/stats` | Raw per-call stats, all agents (last 24 h at most) |
| GET | `/agents/{AID}/stats` (also `/agents/stats/{AID}`) | Raw per-call stats, one agent |
| GET | `/agents/stats_summary` | Totals per agent and queue |
| GET | `/agents/{AID}/stats_summary` (also `/agents/stats_summary/{AID}`) | Totals, one agent |
| GET | `/agents/{AID}/queue_status` | The agent's `queues` array |
| POST | `/agents/{AID}/queue_status` | Persistent queue login/logout |
| POST | `/agents/{AID}/restart` | Force-restart a stuck agent process (intended for superduper admins only, but **not enforced**; see [10.1](#101-restart-authorization-is-not-enforced)) |

`POST /agents/status/{AID}` passes routing but has no handler and always errors ([10.12](#1012-post-agentsstatusaid-is-a-dead-route)).

### 5.2 List — `GET /agents`
```json
[ { "id": "{AID}", "first_name": "...", "last_name": "...",
    "queues": ["{QID}"], "agent_priority": 0, "skills": [] } ]
```
Stored on the user doc as `acdc_agent_priority` and `acdc_skills`. Paged.

### 5.3 Status
**`GET /agents/status`, `GET /agents/{AID}/status`**

| Param | Description |
|---|---|
| `status` | Filter by status. Exact match against the stored value, no validation. **Without `recent`:** an unknown value, or no matching agents, returns **400** `"stat request had errors"` (`Error-Reason` "No agents found"). **With `recent=true`:** the ETS part of the lookup waits the full 2 s on an empty result, then the DB result is returned. |
| `recent` | `true` reads the most recent stored statuses over min(1 day, cleanup window) |
| `limit` | Only with `recent=true` |

Status values stored by `acdc_agent_stats` (the values the filter can match): `ready`, `logged_in`, `logged_out`, `pending_logged_out`, `connecting`, `connected`, `wrapup`, `paused`, `outbound`, `inbound`.

**`POST /agents/{AID}/status`.** Fire-and-forget. The response is always `"status update sent"`.

| `status` | Extra fields | Effect |
|---|---|---|
| `login` / `logout` | `presence_id`, `presence_state`, `alias`, `timeout` (all optional) | Log in / out |
| `pause` | `timeout` (an integer must be ≥ 0; a non-integer passes unchecked), `alias` | Pause |
| `resume` | — | Resume |
| `end_wrapup` | — | End wrap-up now |
| `queue_login` / `queue_logout` | `queue_id` | **Live-only.** The user doc isn't changed. |

```json
POST /v2/accounts/{ACCOUNT_ID}/agents/{AID}/status
{ "data": { "status": "pause", "timeout": 300, "alias": "Lunch" } }
```

### 5.4 Queue membership — `/agents/{AID}/queue_status`
- **GET** returns the `queues` array from the user doc.
- **POST**:
  - Body schema `queue_update`: `action` (`login`\|`logout`) and `queue_id` (1–128 chars), both required.
  - Changes the user doc **and** sends `login_queue`/`logout_queue` over AMQP.
  - Returns the updated `queues`.
  - Doesn't check that the queue exists ([10.13](#1013-queue_status-accepts-any-queue_id)).

```json
POST /v2/accounts/{ACCOUNT_ID}/agents/{AID}/queue_status
{ "data": { "action": "login", "queue_id": "{QID}" } }
```

### 5.5 Stats — `/agents/stats`, `/agents/{AID}/stats`
| Param | Description |
|---|---|
| `start_range` / `end_range` | Optional. A range longer than the cleanup window has its start moved up without warning |
| `agent_id` | All-agents route only |
| `status` | Ranged requests only |
| `format` | `compressed` (default, JSON only) \| `verbose` (JSON or CSV) |

- **No `start_range`:** the window is a **fixed 24 h** ([10.9](#109-agent-stats-default-window-is-a-fixed-24-h)).
- **Whole range older than the cleanup window:** error.
- **Bad filter** (e.g. `end_range` in the future): **200 with an empty list** ([10.22](#1022-stats-error-handling-is-inconsistent)).
- **Response:** a flat array of per-call objects.

### 5.6 Summary — `/agents/stats_summary`, `/agents/{AID}/stats_summary`
Same parameters as 5.5. The stats service returns **every per-agent call row**, and `cb_agents` adds them up into:
```json
{ "{AID}": { "total_calls": 12, "answered_calls": 10, "missed_calls": 2, "talk_time": 3600,
             "queues": { "{QID}": { "total_calls": 12, "answered_calls": 10, "missed_calls": 2, "talk_time": 3600 } } } }
```
- `handled` and `processed` count as answered.
- `missed_calls` counts **missed ring attempts**: one call missed by three agents adds one miss to each.

### 5.7 Restart — `POST /agents/{AID}/restart`
Loads the user doc, sends `publish_restart` without waiting, and returns `{}`. The superduper-admin check is **not enforced** when `cb_simple_authz` is loaded; without it, the request crashes ([10.1](#101-restart-authorization-is-not-enforced)).

Every node running the agent restarts it. The restart reuses the agent's **original start arguments** (the user doc as it was when the agent process first started), so queue membership changes since then are not picked up by the restart itself.

### 5.8 Agent behaviour
From `acdc_agent_fsm`, `acdc_agent_listener`, `acdc_agent_handler` and `acdc_agent_manager`.

**Where agents run.** Agent status commands (login, logout, pause, …) are bound on an unnamed, federated AMQP queue, so **every ACDC node** (every federated zone) starts and keeps its own process for each logged-in agent. The processes sync with each other at start (`sync_req`, 5 s). When a call is won, the process on the winning queue's node controls the call (`same_node`); the others only follow state (`different_node`).

**States:** `wait` → `sync` → `ready`, then `ringing`, `ringing_callback`, `awaiting_callback`, `answered`, `wrapup`, `paused`, `outbound`, `inbound`.

**Connect failures and automatic logout:**
- Limit: account doc `max_connect_failures`, else `acdc.max_connect_failures` (default 3). **0 means no limit.**
- On the limit-th **consecutive** failure the agent is **logged out**, not paused.
- Counted as failures: originate failure or timeout, the agent's channel going down while ringing, **losing a `ring_all` race** ([10.36](#1036-ring_all-logs-out-agents-who-lose-the-race)), **pausing while ringing**, and a callback hang-up.
- The count resets only on a successful connect.

**Endpoints.** The agent's devices are rung simultaneously, with `Ring-Timeout` from the queue, ignoring early media. **Only devices with a live registration** are used ([10.40](#1040-only-registered-devices-are-rung)). An agent with no endpoints when it wins is paused for `acdc.no_endpoints_pause_time` (15 s) and the call is retried.

**Pause.** `timeout` 0 = no timer (indefinite). A non-integer `Time-Limit` is logged and the agent is **not** paused. Pausing while ringing hangs up the ring, records a miss (`agent pausing`) and counts as a connect failure.

**Requests during a call.** Logout is acted on only in `ready`, `wrapup` or `paused`; otherwise it's queued. Pause, resume and end-wrapup during a call are also queued and applied afterwards.

**Wrap-up.** `agent_wrapup_time` ≤ 0 still becomes a **1 s** wrap-up timer.

**Recording.** A call is recorded if the user's `record_calls`, the queue's `record_caller`, or any endpoint's `record_calls` is set. Format: callflow `call_recording.extension` (default mp3). URL: `notifications.recording`, else `call_recording_url`.

**Personal calls.** Calls to or from an agent's devices that don't come from a queue put the agent in `outbound` / `inbound` and mark it busy on all its queues.

**Queue membership.** Removing the agent's **last** queue (live `logout_queue`) logs the agent out completely. A user doc change re-reads the queue list; a priority or skills change re-sends availability to every queue.

---

## 6. Call stats — `/acdc_call_stats`

| Method | Path | Description |
|---|---|---|
| GET | `/acdc_call_stats` | Archived `call_stat` docs from the account's MODBs, in JSON or CSV, always chunked |

**This is the route for historical per-call data.** It doesn't use AMQP and has no 2-second limit: Crossbar reads the MODBs directly and streams the response.

**Data lag:** calls are archived to the MODB only once `entered_timestamp` is at least `acdc.archive_window_s` (default 3600 s) old and the call is finished. A call shows up here **about an hour after it entered the queue**, or later.

### 6.1 Parameters (handled by `crossbar_view:load_modb`)
| Param | Description |
|---|---|
| `created_from` / `created_to` | Range on **`entered_timestamp`**. Defaults: now, and `created_to` minus max range. Max range is `crossbar.maximum_range` (default **2,682,000 s = 31 d + 1 h**). Going over, or `to < from`, gives a `date_range` error. |
| `start_key` / `end_key` | Replace the view keys built from the range |
| `page_size`, `paginate` | Standard paging |
| `chunk_size` | 1 up to `crossbar.load_view_chunk_size` (default 50). If not sent, `crossbar.acdc_call_stats.maximum_bulk` (default 50) is used. |
| `ascending=true` | Sort order. **Default is descending** (newest first): `kz_json:is_false(<<"ascending">>, QS, 'true')` returns `true` when `ascending` is absent. Send `ascending=true` for oldest first. |
| `filter_*` | Crossbar query-string filters |
| `accept=csv` | CSV output |

Over-memory (`crossbar.request_memory_limit`) → 416.

### 6.2 Columns
`id`, `entered_timestamp`, `abandoned_timestamp`, `handled_timestamp`, `processed_timestamp`, `caller_id_number`, `caller_id_name`, `entered_position`, `exited_position`, `status`, `agent_id`, `wait_time`, `talk_time`, `misses`, `required_skills`, `call_id`, `queue_id`

Missing values become an empty string. In CSV, the header is written in the first chunk only. `required_skills` is joined with no separator, and any chunk containing a call with misses isn't converted ([10.14](#1014-csv-mangles-or-drops-list-values)). JSON output is unaffected.

---

## 7. How stats work

### 7.1 Architecture
- **One stats process per node:** each ACDC node runs one `acdc_stats` gen_listener.
- **Events in:** ACDC components publish stat **events** (`waiting`, `handled`, `missed`, `abandoned`, `processed`, `exited-position`, agent status changes) to the kapps exchange.
- **Queries in:** Crossbar publishes stat **queries** to the same exchange.
- **Answers out:** the stats process keeps in-memory **ETS tables** and answers queries from them, or from the MODB for older summaries.
- **No running totals:** every total is worked out at query time by scanning per-call rows.

### 7.2 ETS tables (per node)

| Table | Key | One row per… | Written when |
|---|---|---|---|
| `acdc_stats_call` | `"<CallId>::<QueueId>"` (set) | **Call per queue**: the full lifecycle | Created on the first `waiting` (or `abandoned`), then **updated in place** by every later event |
| `acdc_stats_call_summary` | same (set) | **Finished call** (slimmed: status, wait, talk, position, timestamp) | Inserted when the status becomes `processed` or `abandoned` |
| `acdc_stats_agent_call` | same (**bag**) | **Agent per call**: one row for the handling agent, plus **one per missed ring** | On `processed`, and on each `missed` |
| `acdc_stats_status` | `"<AgentId>::<Timestamp>"`, timestamp in **seconds** (set) | **Agent status change** | Every agent status event. Two changes for one agent in the same second overwrite each other ([10.34](#1034-two-status-changes-in-the-same-second-overwrite-each-other)). |
| `acdc_stats_agent_cur_status` | `agent_id` | **Agent** (latest status only) | Replaced on each newer status event |

The tables belong to the `acdc_stats` process, with `acdc_stats_etsmgr` as the ETS `heir`, so they survive **a single** crash of the stats process. `acdc_stats_sup` allows only 1 restart per 5 s; a second crash inside that window takes down the supervisor, the heirs with it, and **every table is lost** ([10.42](#1042-two-stats-crashes-in-5-s-wipe-every-ets-table)).

**Fields in `acdc_stats_call`:**
- IDs: `call_id`, `account_id`, `queue_id`, `agent_id`
- Timestamps: `entered`, `abandoned`, `handled`, `processed`
- Outcome: `hung_up_by`, `abandoned_reason`, `is_callback`, `status`
- Position: `entered_position`, `exited_position`
- `misses`: a list of `{agent_id, reason, timestamp}`
- Caller: `caller_id_name`, `caller_id_number`, `caller_priority`
- `required_skills`, `is_archived`

### 7.3 How a call's record changes
```
waiting   ──► acdc_stats_call row created
handled   ──► row updated (agent_id, handled_timestamp, status)
missed    ──► misses list grows; agent_call row (status=missed)
processed / abandoned
          ──► row updated
          ──► call_summary row inserted
          ──► agent_call row inserted (processed only)
          ──► EDR call_stat + call_summary events
              (the queue's summary is recomputed by a full scan, inside the stats process)
archive (every 60 s): finished, entered ≥ archive_window ago, not archived
          ──► saved to the MODB as a call_stat doc; summary rows ≥ archive_window old → call_summary_stat docs
          ──► agent status rows ≥ archive_window old → status_stat docs (marked in place; not re-inserted)
cleanup (every 6 min): finished, entered ≥ cleanup_window ago
          ──► deleted from all three call tables
```

### 7.4 Concurrency (gen_listener)
`gen_listener:distribute_event/4` **runs every AMQP message in its own new process**:
- **Queries** run in parallel and read ETS directly. A slow query doesn't block other queries or event recording.
- **Events** are handled in their own processes, which read ETS and then **cast** the write to the single `acdc_stats` process. All writes are queued through that one process.
- **The EDR summary recompute** runs inside `acdc_stats` (in `handle_cast({'update_call', …})`). Under load it holds up every write behind it, so stats go stale.
- Because each event gets its own process, **events for the same call can be applied out of order** ([10.30](#1030-stat-events-can-be-applied-out-of-order)).

### 7.5 Retention, archiving, cleanup
| Item | Setting | Default |
|---|---|---|
| Rows kept in ETS | `acdc.cleanup_window_s` | 86400 s (24 h) |
| Cleanup interval | `acdc.cleanup_period_ms` | 360000 ms (6 min; the code comment says 5) |
| Archive age threshold | `acdc.archive_window_s` | 3600 s |
| Archive interval | `acdc.archive_period_ms` | 60000 ms |

- **Calls stuck in `waiting` or `handled` are never removed**; cleanup only logs them ([10.27](#1027-unfinished-calls-are-never-cleaned-up)).
- **Clearing a stuck call by hand:** `sup acdc_maintenance flush_call_stat <CallId>`. This does **not** delete the row. It publishes `call_abandoned` with reason `INTERNAL ERROR`, so the call becomes finished and is archived and cleaned up normally. It overwrites the status even of a `processed` call, and it crashes (`case_clause`) if the call is in more than one queue.
- **Archive results are ignored** for calls, summaries and statuses: rows are marked archived even if the MODB write failed ([10.41](#1041-failed-archive-writes-are-never-retried)).
- **On shutdown,** `terminate/2` starts a forced archive with `kz_util:spawn` and nothing waits for it.

### 7.6 Stats queries and the 2-second timeout
| Endpoint | Data source | Work per request | Who aggregates |
|---|---|---|---|
| `/queues/stats*`, `/agents/stats` | ETS call table | Full-table `ets:select`; every matching row turned into JSON and sent over AMQP | **Nobody** (raw rows) |
| `/queues/stats_summary` (recent) | ETS summary table | Full-table select + fold | Stats service |
| `/queues/stats_summary` (older) | MODB `call_stats/call_summary` reduce | queues × months view queries, **one after another** | CouchDB reduce |
| `/agents/stats_summary` | ETS agent-call table | Full-table select; **every row** sent back | **Crossbar** (`cb_agents`) |
| `/acdc_call_stats` | MODB `call_stats/crossbar_listing` | Paged, chunked view read | Client |

- **Error replies don't wait.** The validators for `current_calls`, `call_summary`, `agent_calls` and `agent_cur_status` accept the error reply too. The `status` and `average_wait_time` validators don't, so an error there (for example "No agents found" on a `recent=true` status lookup) waits the full 2 s.
- **The 2 s limit** is `kz_amqp_worker:default_timeout()` (constant 2000 ms). It isn't configurable and covers everything: building the reply, sending it over AMQP, and decoding it. Late replies are dropped.
- **Full-table scans:** every select matches on non-key fields (`account_id`, `queue_id`, …), so ETS scans **the whole table, all accounts** (standard ETS behaviour). Query cost grows with the node's total 24 h volume.
- **MODB path (general CouchDB behaviour):** reduce results are stored in the view index, but a stale index is brought up to date when it's read. On a busy MODB the first query can take longer than 2 s.

### 7.7 Multi-node behaviour
- `acdc_stats` binds with no account, queue or agent filters, so the `*` wildcards apply:
  ```
  acdc_stats.call.*.*    acdc_stats.status.*.*
  acdc_stats.query_call.*.*    acdc_stats.query_status.*.*
  ```
- Each node gets a **unique queue name**, and the binding is **federated**, so federated brokers in other zones are included.
- **Which brokers are federated** (`kz_amqp_bootstrap`): a `[zone]` section in `config.ini` whose name equals the node's own zone is `local`; every other listed zone is federated. `listener_federator` relays each federated message into the same handling path as a local one.
- **The stats queue has the Kazoo default limits:** `x-max-length` 100 and `x-message-ttl` 60 s ([10.44](#1044-the-stats-queue-can-drop-events-under-load)).

What follows:
1. **Every node holds a full copy** of all stats tables for every account and zone.
2. **Every node answers every query.** The caller takes the first valid reply.
3. **Every node runs the per-call EDR scan and emits EDR events**, so the events are duplicated once per node.
4. **Every node archives the same calls** with the same doc `_id`s. ACDC ignores the result of `save_docs` (`kzs_doc:save_docs` passes the driver's per-doc result straight back). In general CouchDB behaviour, a bulk save of an existing `_id` without its `_rev` is rejected as a conflict for that doc, so **the first archived version stays** and later ones are dropped.
5. **Nodes can disagree** about a call's final status because of the ordering race ([10.30](#1030-stat-events-can-be-applied-out-of-order)).
6. **A node with empty tables can answer first** after a restart ([10.43](#1043-a-node-with-empty-tables-can-answer-first)).
7. **Agent status events are emitted by every node** running the agent, so status EDR events are duplicated too.

### 7.8 Measuring table size on a node
From the Erlang shell (`remote_console`) on an ACDC node:
```erlang
[{T, ets:info(T, size), ets:info(T, memory) * erlang:system_info(wordsize)}
 || T <- [acdc_stats_call, acdc_stats_call_summary, acdc_stats_agent_call]].
```

---

## 8. Data model and views

| Design doc / view | Installed into | Key → value |
|---|---|---|
| `acdc/accounts_listing` | `acdc` DB | `pvt_account_id` → null (`acdc_activation` docs) |
| `queues/crossbar_listing` | account DB, `acdc` DB | queue `_id` → `{id, name}` |
| `queues/agents_listing` | account DB, `acdc` DB | each entry of a user's `queues` → `{id, agent_priority, skills}`; reduce `_count` |
| `agents/crossbar_listing` | account DB, `acdc` DB | user `_id` → `{first_name, last_name, queues, agent_priority, skills}` |
| `call_stats/crossbar_listing` | MODB | `entered_timestamp` → the 17 columns of §6.2 |
| `call_stats/call_log` | MODB | `[queue_id, entered_timestamp]` → null |
| `call_stats/call_summary` | MODB | `[queue_id, timestamp]` → `{entered_position, status, wait_time, talk_time, calls, abandoned}`; reduce sums and maxes |
| `agent_stats/most_recent_by_agent` | MODB | `[agent_id, timestamp]` → null |
| `agent_stats/most_recent_by_timestamp` | MODB | `[timestamp, agent_id]` → null |
| `agent_stats/status_log` | MODB | `[agent_id, timestamp]` → status |

**MODB doc types written by ACDC:**
- `call_stat`: `_id` = `<CallId>::<QueueId>`
- `call_summary_stat`: `_id` = `css-<CallId>::<QueueId>`
- `status_stat`: agent status changes, `_id` = `<AgentId>::<Timestamp>`

**User (agent) doc fields read by ACDC:** `queues`, `acdc_agent_priority`, `acdc_skills`, `first_name`, `last_name`, `record_calls`.

---

## 9. Configuration keys

Keys referenced by the ACDC code (full read) and the supporting Crossbar files.

| Key | Default | Used for |
|---|---|---|
| `acdc.cleanup_window_s` | 86400 | How long stats stay in ETS; limit for ranged stats |
| `acdc.cleanup_period_ms` | 360000 | Cleanup interval |
| `acdc.archive_window_s` | 3600 | Minimum call age before archiving to the MODB |
| `acdc.archive_period_ms` | 60000 | Archive interval |
| `acdc.max_result_set` | 25 | Applied **only to agent status queries** (25 per agent, newest first). Not applied to call queries ([10.7](#107-stats-result-limit-is-ignored)). |
| `acdc.stats_query_limits_enabled` | true | Turns the limit above on |
| `acdc.default_queue_max_priority` | none | Fallback for the queue's `max_priority` |
| `acdc.queue_collect_resp_timeout` | 2000 ms | How long the queue waits for agents to answer a connect request |
| `acdc.max_connect_failures` | 3 | Consecutive connect failures before the agent is **logged out**. The account doc's `max_connect_failures` overrides it; 0 = no limit ([§5.8](#58-agent-behaviour)). |
| `acdc.no_endpoints_pause_time` | 15 (s) | Pause applied to an agent with no endpoints |
| `acdc.default_agent_pause_timeout` | 600 (s) | Pause length for `cf_acdc_agent` and `acdc_maintenance agent_pause` when none is given |
| `acdc.queue_worker_count` | 5 | Workers per queue when the agents view can't be read ([§4.3](#43-queue-strategies)) |
| `acdc.agent_info_fields` | `presence_id`, `first_name`, `last_name`, `username`, `email` | Fields printed by maintenance commands |
| `acdc.call_info_fields` | `call_id`, `queue_id`, `entered_timestamp`, `entered_position`, `caller_id_name`, `caller_id_number`, `required_skills` | Same |
| `callflow` `call_recording.extension` | mp3 | Recording format for agent calls |
| `crossbar.pagination_page_size` | 50 | Default page size |
| `crossbar.maximum_range` | 2682000 | Max range for `/acdc_call_stats` |
| `crossbar.load_view_chunk_size` | 50 | Upper limit for `chunk_size` |
| `crossbar.acdc_call_stats.maximum_bulk` | 50 | Default chunk size for `/acdc_call_stats` |
| `crossbar.request_memory_limit` | none | Memory guard for view loads (416) |
| `crossbar.schema_strict_validation` | false | Non-strict validation repairs only integer and boolean type errors |

**`config.ini` (not system config):**

| Section / key | Default | Used for |
|---|---|---|
| `[zone]` `mgt_url` | built from the primary broker URI as `http://user:pass@host:15672`; if that fails, `http://guest:guest@127.0.0.1:15672` | RabbitMQ management API used for `max_queue_size` ([10.33](#1033-max_queue_size-needs-the-rabbitmq-management-plugin)) |
| `[zone]` sections | — | The section matching the node's zone is local; every other listed zone is federated ([§7.7](#77-multi-node-behaviour)) |

**Account doc:** `max_connect_failures` overrides `acdc.max_connect_failures`.

There's **no config key for the 2 s stats AMQP timeout.**

---

## 10. Known issues and caveats

Severity: **High** = breaks a feature or is a security/scaling risk, **Med** = wrong data or surprising behaviour, **Low** = cosmetic or documentation.

| # | Issue | Severity |
|---|---|---|
| 10.1 | Restart authorization not enforced | High |
| 10.2 | Roster operations see only the first 50 agents | High |
| 10.3 | DELETE roster removes everyone | Med |
| 10.4 | Header comments wrong | Low |
| 10.5 | Deleting a queue leaves its ID on agents | Med |
| 10.6 | `max_priority` immutability not enforced | Low |
| 10.7 | Stats result limit ignored | Med |
| 10.8 | Ranged stats older than the cleanup window fail | Med |
| 10.9 | Agent stats default window is a fixed 24 h | Med |
| 10.10 | `stats_summary` range limit hard-coded | Low |
| 10.11 | Eavesdrop error returned as success | Med |
| 10.12 | `POST /agents/status/{AID}` dead route | Low |
| 10.13 | `queue_status` accepts any `queue_id` | Low |
| 10.14 | CSV mangles or drops list values | Med |
| 10.15 | `most_idle` never picks a winner | **High** |
| 10.16 | `ring_simultaneously` ignored | Med |
| 10.17 | `recording_url` never read | Med |
| 10.18 | Schema blocks `ring_all` and SBRR | Med |
| 10.19 | Agent ring timer is 1.6× the configured value | Low |
| 10.20 | `connection_timeout: 0` means 1 hour | Low |
| 10.21 | `queues_restart/1` crashes | Med |
| 10.22 | Stats error handling is inconsistent | Med |
| 10.23 | Multi-month MODB summaries add up maximums | Med |
| 10.24 | All-queues MODB summary covers only running queues | Med |
| 10.25 | Summary rows use insert/archive time, not call time | Med |
| 10.26 | ETS average wait time ignores abandoned calls' wait | Med |
| 10.27 | Unfinished calls never cleaned up | High |
| 10.28 | Full-table scans across all accounts; per-call EDR scan | **High** |
| 10.29 | Every node holds and processes all stats | **High** |
| 10.30 | Stat events can be applied out of order | High |
| 10.31 | `add_miss` after the call row is gone crashes the stats process | Med |
| 10.32 | Agent priority is a strict overflow tier | Med |
| 10.33 | `max_queue_size` needs the RabbitMQ management plugin | Med |
| 10.34 | Two status changes in the same second overwrite each other | Low |
| 10.35 | Queue manager starts with phantom agents | High |
| 10.36 | `ring_all` logs out agents who lose the race | **High** |
| 10.37 | `ring_all` offers one caller at a time per node | High |
| 10.38 | Agents are logged out, not paused, after connect failures | Med |
| 10.39 | An ACDC restart logs in agents with no known status | High |
| 10.40 | Only registered devices are rung | Med |
| 10.41 | Failed archive writes are never retried | **High** |
| 10.42 | Two stats crashes in 5 s wipe every ETS table | High |
| 10.43 | A node with empty tables can answer first | Med |
| 10.44 | The stats queue can drop events under load | High |
| 10.45 | Agent listener crashes on a sync request while the agent is `inbound` | Med |
| 10.46 | `cf_acdc_agent` crashes | Med |
| 10.47 | `cf_acdc_queue` status matching is dead | Low |
| 10.48 | Dialling an agent ID can only log the agent out | Med |
| 10.49 | `most_recent_db_status` retries without limit | Med |
| 10.50 | Tight supervisor restart limits | Med |
| 10.51 | Agent and queue lookups call every process on the node | Med |
| 10.52 | `query_status` routing-key typo | Low |
| 10.53 | Agent availability counts logged-in agents, not free ones | Med |
| 10.54 | `current_call` reports the caller ID name as the number | Low |
| 10.55 | Small timing differences from comments and settings | Low |
| 10.56 | Unfinished or unused code | Low |

### 10.1 Restart authorization is not enforced
- `cb_agents:authorize/3` refuses a non-superduper caller by returning `{'halt', Context1}`, where `Context1 = cb_context:add_system_error('forbidden', Context)`.
- `crossbar_bindings:filter_out_failed/1` has no `'halt'` clause. The tuple falls through to `not kz_term:is_empty(Term)`, which is `true`, so `{'halt', Context1}` counts as a success.
- **With `cb_simple_authz` loaded:** `api_util:is_permitted_verb_on_module/4` refuses only on `[{'stop', Context1}|_]`. Anything else, `[{'halt', Context1}]` included, returns `{'true', Req, Context0}`. The request is permitted and the `forbidden` error is thrown away. `cb_simple_authz` already allows any caller whose token belongs to the requested account or an ancestor account, with no priv-level check. So **any authenticated user of the account, or of a parent account, can restart any agent**.
- **Without `cb_simple_authz`:** `api_util:is_permitted_nouns/4` has no `case` branch for `[{'halt', Context1}]`. The request crashes with a `case_clause` error.
- **Mitigation:** block `POST .../agents/*/restart` at your proxy, or change the return to `{'stop', Context1}`.

### 10.2 Roster operations only see the first page (50 agents)
- `GET /queues/{QID}` (`agents`) and `GET /roster` return at most 50 agents.
- `POST /roster` compares only against those 50, so agents past the first page are never removed even if you leave them out.
- `DELETE /roster` clears only 50.
- **Workaround:** `?paginate=false`, confirmed for GET, DELETE and POST. (On POST, `kz_json:find/3` tries the array body first, the lookup fails and is caught, and it falls through to the query string.)

### 10.3 DELETE roster removes everyone
The body is ignored. To remove specific agents, `POST` the roster without them.

### 10.4 Header comments are wrong
- "last hour" in `cb_queues`/`cb_agents` is wrong. Queue stats have no window (whatever is in ETS); agent stats use 24 h.
- `queue_status` also supports GET.

### 10.5 Deleting a queue leaves its ID on agents
Clear the roster first (`POST /roster` with `[]`, keeping 10.2 in mind).

### 10.6 `max_priority` immutability is not enforced
Nothing stops a change. It sets the RabbitMQ `x-max-priority` argument of the shared queue. `kapi_acdc_queue:queue_size/2` and the workers redeclare that queue with the doc's current value. (General RabbitMQ behaviour: a queue can't be redeclared with different arguments, so after a change those declares fail until the AMQP queue is deleted.)

### 10.7 Stats result limit is ignored
`query_calls/2` and `query_call_summary/2` take a limit and never use it. (Agent status queries do apply it: 25 per agent by default.)

### 10.8 Ranged stats older than the cleanup window fail
The archived branch in `cb_queues` and `cb_agents` only logs, so the request errors. Use `stats_summary` or `/acdc_call_stats` for history.

### 10.9 Agent stats default window is a fixed 24 h
Unranged agent stats start at now − 86400 whatever `acdc.cleanup_window_s` is. With a smaller window, the stats service rejects the start as "too far in the past": `/agents/stats` then returns **200 with an empty list** and `/agents/stats_summary` returns **400** ([10.22](#1022-stats-error-handling-is-inconsistent)).

### 10.10 `stats_summary` range limit is hard-coded
It's `2682000 × 12` s and doesn't follow `crossbar.maximum_range`.

### 10.11 Eavesdrop error is returned as success
`cb_queues` doesn't check `Status`.

### 10.12 `POST /agents/status/{AID}` is a dead route
There's no `validate` clause for it. Use `/agents/{AID}/status`.

### 10.13 `queue_status` accepts any `queue_id`
The schema checks only length.

### 10.14 CSV mangles or drops list values
`cb_acdc_call_stats` builds each CSV row with `kz_binary:join/2`, which calls `kz_term:to_binary/1` on every value:
- **Integers** (timestamps, positions, times) convert correctly.
- **`required_skills`** (a list of binaries) goes through `iolist_to_binary` with **no separator**: `["en","sales"]` becomes `ensales`.
- **`misses`** (a list of JSON objects) crashes with `badarg` when non-empty. The `to_csv` fold catches the crash, so the **whole chunk** (up to 50 rows) is passed to the generic CSV writer unconverted.

JSON output is unaffected. For reporting that needs skills or misses, use JSON.

### 10.15 `most_idle` never picks a winner
```erlang
pick_winner(Srv, Call, Resps) -> pick_winner_(Resps, strategy(Srv), next_winner(Srv, Call)).
handle_call({'next_winner', _}, _, #state{strategy='mi'}=State) -> {'reply', 'undefined', State};
pick_winner_(_, S, 'undefined') -> ... 'undefined';            %% first clause: matches every strategy
pick_winner_(CRs, 'mi', _) -> ...                               %% unreachable
```
A `most_idle` queue keeps asking agents again until `connection_timeout`, and the caller is then recorded as abandoned (`member_timeout`). **Don't use `most_idle`** until this is fixed; confirm in a lab.

### 10.16 `ring_simultaneously` is ignored
It's stored in queue FSM state and never used (full read of `acdc_queue_fsm.erl`). Only `ring_all` rings more than one agent.

### 10.17 `recording_url` is never read
The schema defines `recording_url`, but the FSM reads `call_recording_url`. Set `call_recording_url` (accepted as an extra field) or `notifications.recording`.

### 10.18 Schema blocks `ring_all` and SBRR
The code supports them; the schema enum doesn't. See §4.3.

### 10.19 Agent ring timer is 1.6× the configured value
`start_agent_ring_timer/1` uses `AgentTimeout * 1600` ms. The agent itself is sent the configured value.

### 10.20 `connection_timeout: 0` means 1 hour
The schema allows 0, but both sides turn it into 3600 s:
- **Queue FSM:** the guard `N > 0` turns 0 into 3600.
- **`cf_acdc_member`:** `kz_json:get_ne_integer_value(<<"connection_timeout">>, QueueJObj, 3600)` treats 0 as empty (`kz_term:is_empty(0)` is `true`) and returns 3600. So the `max_wait(N) when N < 1 -> infinity` clause can't be reached from a stored 0.

There's no way to configure an unlimited wait through the queue doc.

### 10.21 `queues_restart/1` crashes with badmatch
`maybe_stop_then_start_queue/2` matches a 2-tuple, but `acdc_queue_manager:config/1` returns `{AccountId, QueueId, Strategy}`. Use `queue_restart/2`.

### 10.22 Stats error handling is inconsistent
*(Corrected in v4: v3 said every bad filter waits 2 s.)*

`kapi_acdc_stats` validators for `current_calls`, `call_summary`, `agent_calls` and `agent_cur_status` return `true` for the matching `*_err` reply as well, so `kz_amqp_worker:call/3` returns `{ok, ErrJObj}` at once:
- **Raw stats** (`cb_queues:fetch_from_amqp`, `cb_agents:fetch_stats_from_amqp`): the error object goes straight to `format_stats`, which finds no `Handled`/`Abandoned`/`Waiting`/`Processed` keys. Result: **200 with an empty list. The error is silently lost.**
- **`stats_summary`** (both modules) and **current `/agents/status`**: the formatter checks `Event-Name` and returns **400** `"stat request had errors"` with `Error-Reason`.
- **Edge case:** on the ETS `stats_summary` path, if the summary part succeeds and the active-calls part fails, the error is published as a `current_calls_err`. The summary validator doesn't accept that event name, so the caller waits out the 2 s.

**Real timeouts** (no node replies within 2 s) still go down the error branch:
- **`cb_queues` raw stats:** `datastore_unreachable`.
- **`cb_agents`, and the `stats_summary` handlers in both modules:** the handler calls `kz_json:get_value(<<"Error-Reason">>, timeout)`. Given an atom, `kz_json` raises `badarg`. The crash happens inside `validate`, the `kazoo_bindings` fold catches and skips it, and the request ends as a **generic error with no reason**.

### 10.23 Multi-month MODB summaries add up maximums
`acdc_stats_util:merge_results/2` adds every integer field together, including `entered_position` and `max_wait_time`, which should take the larger value.

### 10.24 All-queues MODB summary only covers running queues
Without `queue_id`, the queue list comes from `acdc_queues_sup:queues_running()`, so deleted or stopped queues are left out.

### 10.25 Summary rows use insert/archive time, not call time
- `call_stat_to_summary_stat/1` sets `timestamp = now`.
- When archiving marks a call row with `is_archived`, it goes through `update_call`, which **re-inserts** the summary row with a new timestamp and `is_archived = false`.
- So `stats_summary` time ranges filter on the insert or archive time, and the MODB `call_summary_stat` doc may carry either timestamp (whichever version reached the MODB first, §7.7).

### 10.26 ETS average wait time ignores abandoned calls' wait
In the ETS summary fold, wait time is added only for `processed` calls, but `total_calls` counts abandoned ones too. That makes `average_wait_time` too low. The MODB view adds wait time for abandoned calls, so the two paths disagree.

### 10.27 Unfinished calls are never cleaned up
Rows still in `waiting` or `handled` past the cleanup window are only logged. A lost `processed`/`abandoned` event, a node crash mid-call, or 10.30 leaves the row in ETS until the node restarts. It's never archived and appears in every unranged `/queues/stats` reply. Clear it by hand with `flush_call_stat`, which marks it abandoned (§7.5).

### 10.28 Full-table scans across all accounts; per-call EDR scan
- Every stats query scans the whole table, all accounts.
- Every finished call also triggers a full summary scan **inside the stats process** to build its EDR event, so a day's total work grows with the square of the day's call volume, and writes queue up behind it.

### 10.29 Every node holds and processes all stats
See §7.7. Memory, per-call EDR scans, archive writes and query work are all multiplied by the number of ACDC nodes, including federated zones. Agent status EDR events are duplicated the same way, because every node runs every agent.

### 10.30 Stat events can be applied out of order
Each event runs in its own process (§7.4). Possible results:
- **`waiting` beats `abandoned`:** both find no row and both try to create it, and `insert_new` keeps only the first. The abandon is lost and the call stays `waiting` forever.
- **`handled` applied after `processed`:** the status ends as `handled`, so the call is never archived or cleaned up and gets no summary or agent rows.

How often this happens depends on load; measure it in a lab.

### 10.31 `add_miss` after the call row is gone crashes the stats process
`handle_cast({'add_miss', …})` pattern-matches a `#call_stat{}` on the result of `find_call_stat/1`. If the row is gone, it's a `badmatch`, gen_listener stops the process, and it restarts. The tables survive through the ETS heir; casts still waiting in the mailbox are lost. **Two such crashes within 5 s wipe every table** ([10.42](#1042-two-stats-crashes-in-5-s-wipe-every-ets-table)).

### 10.32 Agent priority is a strict overflow tier
- Agents that are busy, ringing or unavailable are **removed** from the queue manager's priority queue (`agent_busy`, `agent_ringing`, `agent_unavailable` → `remove`), so it only holds available agents.
- `round_robin` always takes from the highest-`acdc_agent_priority` group and puts the agent back at the same priority; `ring_all` rings only that group.
- **Lower-priority agents get calls only when every higher-priority agent is busy, ringing or unavailable.** Within one priority level, agents rotate.
- This is by design as far as the code shows, but it isn't documented. If you want an even spread, give all agents the same `acdc_agent_priority`.

### 10.33 `max_queue_size` needs the RabbitMQ management plugin
- `cf_acdc_member:current_queue_size/2` reads the message count of `acdc.queue.<AccountId>.<QueueId>` from the **RabbitMQ management HTTP API** (`/api/queues/%2F/...`).
- The URL is `[zone] mgt_url` from `config.ini`. If that's unset, it's built from the primary broker URI as `http://user:pass@host:15672`, falling back to `http://guest:guest@127.0.0.1:15672`.
- If the request fails, the size is `undefined`, `is_queue_full` returns `false`, and **`max_queue_size` is silently not enforced**. Only a warning is logged.
- **Checklist:** enable `rabbitmq_management` on the broker, make port 15672 reachable from callflow nodes, and set `mgt_url` if the broker URI's credentials or host aren't right for the management API.
- The request is made synchronously on every call entering a queue.

### 10.34 Two status changes in the same second overwrite each other
The status key is `<AgentId>::<Timestamp>` with the timestamp in seconds. For a second change in the same second, `insert_new` fails and `ets:insert` **replaces** the first row, so one change is lost from the status history (and from the archived `status_stat` docs). The current-status table still follows the newer status.

### 10.35 Queue manager starts with phantom agents
- At start, `acdc_queue_manager` loads **every agent assigned to the queue** (`queues/agents_listing`) into the strategy as available, logged in or not.
- It then runs `sync_with_agent` for each one, **one after another inside the manager process**. Each lookup is `acdc_agent_util:most_recent_status`: an ETS query (which waits the full 2 s on an empty result, §7.6) and then the DB.
- **Only a status of `logged_out` removes the agent.** Agents with no status ("unknown") stay as available phantoms.
- **Effects:**
  - The queue looks staffed with nobody logged in, so `enter_when_empty: false` isn't honoured.
  - `round_robin` can pick a phantom; nobody answers, and the round is wasted.
  - Free-agent counts and [`acdc_agent_availability`](#25-callflow-modules) are inflated.
  - The manager can be busy for about 2 s × agents after start. Workers call it with the default 5 s `gen_listener:call` timeout. How this plays out needs a lab test ([Q32](#11-open-questions)).

### 10.36 `ring_all` logs out agents who lose the race
- When an agent accepts, `acdc_queue_fsm` sends `member_connect_satisfied` with `Accept-Agent-ID` to **every** winner (the same happens for callback accepts).
- Each other agent sees an `Accept-Agent-ID` that isn't its own, hangs up, records a miss (`LOSE_RACE`) **and adds one to its connect failures**.
- The count only resets on a successful connect. With the default `max_connect_failures` of 3, an agent who loses three races in a row is **logged out** ([§5.8](#58-agent-behaviour)).
- Every lost race also adds to the agent's `missed_calls` in `/agents/stats_summary`.
- **Workaround:** set the account doc's `max_connect_failures` to 0 (no limit) for accounts using `ring_all`. That also turns off the protection for real failures.

### 10.37 `ring_all` offers one caller at a time per node
`start_workers` starts exactly **one** worker for a `ring_all` queue and never adds more. Each worker handles one caller at a time from the shared AMQP queue, so a `ring_all` queue offers one caller per node at a time, however many agents are free.

### 10.38 Agents are logged out, not paused, after connect failures
On the `max_connect_failures`-th consecutive failure the FSM calls `agent_logout`. Pausing while ringing counts as a failure too. See [§5.8](#58-agent-behaviour).

### 10.39 An ACDC restart logs in agents with no known status
At boot, `acdc_init` starts an agent process for every agent on every queue unless its most recent status is `logged_out`. The status is looked up in ETS, the current MODB and the previous MODB. An agent with nothing there ("unknown"), for example one whose last logout was more than about two months ago, or who has never logged in, **is started and goes ready**. Every ACDC node does this.

### 10.40 Only registered devices are rung
`acdc_util:get_endpoints/2` takes the agent's devices (`kz_endpoints:by_owner_id`) and keeps only those whose ID appears as `Authorizing-ID` in a live registration query to ecallmgr.
- Devices that don't register through Kazoo (cell phones, call-forward-only devices) are **never rung**.
- If the registration query fails, the list is empty and the agent is treated as having **no endpoints**: paused for 15 s, call retried. (If the agent had endpoints before, the FSM falls back to the last known list.)

### 10.41 Failed archive writes are never retried
The archivers for calls, call summaries and agent statuses ignore the result of `save_docs` and mark the ETS rows archived anyway. If the MODB write fails (CouchDB down, timeout), those rows are cleaned up later and **never reach the MODB**. `/queues/stats_summary` over MODB ranges and `/acdc_call_stats` will be missing them. Nothing is logged per doc.

### 10.42 Two stats crashes in 5 s wipe every ETS table
`acdc_stats_sup` is `one_for_one` with an intensity of **1 restart per 5 s**. Its children are the five `acdc_stats_etsmgr` processes (the table heirs) and `acdc_stats`. A second `acdc_stats` crash within 5 s (for example two `add_miss` crashes, [10.31](#1031-add_miss-after-the-call-row-is-gone-crashes-the-stats-process)) takes the supervisor down, the heirs go with it, and **every in-memory stats table is deleted**. `acdc_sup` (5 restarts / 10 s) restarts it with empty tables.

### 10.43 A node with empty tables can answer first
Callers take the first valid reply (§7.7). A node that has just restarted has empty or partial tables and answers quickly with empty data, or an error reply the validator accepts. Depending on which node answers first:
- `/queues/stats` can come back empty.
- Current `/agents/status` can return 400.
- Summaries can be low.

This lasts until that node has rebuilt its window (up to 24 h).

### 10.44 The stats queue can drop events under load
`acdc_stats` uses an unnamed queue with the Kazoo default arguments from `kz_amqp_util:new_queue`: `x-max-length` **100** and `x-message-ttl` **60 s**. (General RabbitMQ behaviour: with the default overflow setting, the oldest messages are dropped once the length is reached.) A burst of more than 100 stat events or queries waiting for one node, or a node that stops consuming for over a minute, loses events. Lost `processed` / `abandoned` events leave calls stuck ([10.27](#1027-unfinished-calls-are-never-cleaned-up)). How federated relays behave when the target queue is full depends on your RabbitMQ policies ([Q30](#11-open-questions)).

### 10.45 Agent listener crashes on a sync request while the agent is `inbound`
`kapi_acdc_agent` allows these `sync_resp` statuses: `sync`, `ready`, `ringing`, `ringing_callback`, `awaiting_callback`, `answered`, `wrapup`, `paused`, `outbound`. Not `inbound`. If another process for the same agent starts (another node, a restart) while this one is on a personal inbound call, the reply fails validation, `{ok, Payload} =` doesn't match, and `acdc_agent_listener` crashes. `acdc_agent_sup` is `one_for_all`, so the FSM restarts too, mid-call.

### 10.46 `cf_acdc_agent` crashes
- **No authorizing device** (`unknown_endpoint`): `handle/2` has no clause for the error, so the callflow crashes.
- **`toggle`** from `connecting`, `connected`, `inbound` or `pending_logged_out`: no matching clause, crash.
- **`paused` with a capture group:** the capture group is turned into pause minutes with `binary_to_integer`. A non-numeric group (such as the 32-character agent ID in a BLF pattern) crashes.

`cf_acdc_queue` has the same `unknown_endpoint` crash.

### 10.47 `cf_acdc_queue` status matching is dead
It compares the agent's status with `"logout"`, but the stored value is `"logged_out"`. The "logged out → log in" and "already logged out" branches never match. In practice `login_queue` is still sent (the handler starts the agent), and `logout_queue` for an agent who isn't running does nothing.

### 10.48 Dialling an agent ID can only log the agent out
`acdc_handlers` toggles on the most recent status: `"logout"` → log in, `"pause"` → resume, anything else → log out. Stored statuses are `"logged_out"` and `"paused"`, never `"logout"` or `"pause"`, so the toggle **always logs the agent out**. Use the `acdc_agent` callflow (`toggle`) instead.

### 10.49 `most_recent_db_status` retries without limit
On `{error, not_found}` from the MODB view, `acdc_agent_util:most_recent_db_status` runs `acdc_maintenance:refresh_account/1` and retries after 150 ms, with **no retry limit**. If the view or DB never appears, the calling process loops forever. Separately, `acdc_init` retries view errors other than `not_found` every 1–1.5 s without limit.

### 10.50 Tight supervisor restart limits
| Supervisor | Strategy | Limit | Effect of going over |
|---|---|---|---|
| `acdc_agents_sup` | one_for_one | 1 / 1 s | Two agent crashes in 1 s stop **every agent** on the node |
| `acdc_agent_sup` (per agent) | one_for_all | 2 / 2 s | Listener and FSM restart together |
| `acdc_queues_sup` | simple_one_for_one | 1 / 1 s | Two queue crashes in 1 s stop **every queue** on the node |
| `acdc_queue_sup` (per queue) | one_for_all | 2 / 2 s | A manager crash restarts every worker; in-flight callers lose their FSM |
| `acdc_queue_workers_sup` | simple_one_for_one | 1 / 1 s | — |
| `acdc_stats_sup` | one_for_one | 1 / 5 s | [10.42](#1042-two-stats-crashes-in-5-s-wipe-every-ets-table) |
| `acdc_announcements_sup` | simple_one_for_one | 1 / 5 s | — |
| `acdc_recordings_sup` | simple_one_for_one | 1 / 3 s | — |
| `acdc_sup` | one_for_one | 5 / 10 s | The ACDC application stops |

### 10.51 Agent and queue lookups call every process on the node
`acdc_agents_sup:find_agent_supervisor` and the queue equivalent walk every supervisor and make a synchronous `gen_listener:call` to each listener or manager. Every login, pause, resume and status lookup therefore costs one call per running agent (or queue) on the node.

### 10.52 `query_status` routing-key typo
`kapi_acdc_stats:query_status_stat_routing_key/1` reads `AgentId-ID` instead of `Agent-ID` for JSON input, so it always routes to `.all`. Current publishers pass proplists, which take the correct path, so nothing is affected today.

### 10.53 Agent availability counts logged-in agents, not free ones
`agents_available_req` (used by the `acdc_agent_availability` callflow) returns the manager's logged-in count: available, ringing **and busy** agents, plus any phantoms ([10.35](#1035-queue-manager-starts-with-phantom-agents)). For SBRR it counts agents with exactly the call's skill combination. An AMQP error or timeout also branches to `available`.

### 10.54 `current_call` reports the caller ID name as the number
In `acdc_agent_fsm:current_call/4`, `caller_id_number` is filled from `kapps_call:caller_id_name`.

### 10.55 Small timing differences from comments and settings
- `member_connect_retry` is sent after **2000 ms**; the comment says 0.5 s.
- `agent_wrapup_time` 0 becomes a **1 s** wrap-up timer.
- Cleanup runs every 6 min (360000 ms); the header comment says 5.
- New callers are published to the shared queue **1000 ms** after the manager answers them.

### 10.56 Unfinished or unused code
- **Stats request handlers:** `acdc_agent_handler:handle_stats_req` and `acdc_queue_handler:handle_stats_req` are registered as responders but not defined. A matching message would crash with `undef`; nothing in `src/` sends one.
- **Queue "thief"** (an agent pulling a call by dialling the queue ID): `acdc_queue_thief:connect/2` is a stub.
- **`acdc_queue_manager_diag`** and its supervisor aren't started by `acdc_sup`, and the manager never sends diagnostics.
- **`acdc_recordings_map_srv`** isn't started and has no callers.
- **`acdc_eavesdrop:start/3`** has a hard-coded endpoint ID and no callers. Crossbar eavesdrop doesn't use it.
- **`average_wait_time_err`** is defined but never published.
- **`acdc_queue_worker_sup:stop/1`** asks the wrong supervisor (`acdc_queues_sup`) and always gets `not_found`.
- **Queue `update_queue_config` cast** in the manager is never sent.

---

## 11. Open questions

| # | Question | File needed |
|---|---|---|
| Q21b | How jesse itself inserts the defaults (the Kazoo side is confirmed, see below) | jesse source, or Kazoo's schema-default helper |
| Q29 | How `crossbar_util:response('error', Msg, 400, undefined, Context)` behaves when `Error-Reason` is missing | `crossbar_util.erl` |
| Q30 | What happens to federated stats events when the target node's stats queue is full ([10.44](#1044-the-stats-queue-can-drop-events-under-load)) | Your RabbitMQ federation and overflow policies |
| Q31 | Whether the `pickup` notification can be sent twice per call (it can be triggered from `originate_resp`, `originate_started` and `channel_bridged`) | Lab test |
| Q32 | How long a queue manager is unresponsive after start with many agents ([10.35](#1035-queue-manager-starts-with-phantom-agents)) | Lab test |

**Resolved in v4:**

| # | Answer | Where |
|---|---|---|
| Q18 (revised) | Without `recent`, an unknown status or no matching agents returns 400 | §5.3 |
| Q20 | `announce` is unused; `member_connect_win` has no field for it | §4.2 |
| Q21 | Schema defaults are saved: `kz_json_schema` runs with `use_defaults` and `apply_defaults_to_empty_objects`, and `cb_context:copy_req_data_to_doc` saves the result | §4.2 |
| Q27 | `kzs_doc:save_docs` passes the driver's result straight back; ACDC ignores it | §7.7 |
| Q28 | Kapps is a topic exchange; federation follows `config.ini` `[zone]` sections (own zone local, others federated) | §7.7, §9 |

**Resolved in v3:**

| # | Answer | Where |
|---|---|---|
| Q12 | `cb_simple_authz` authorizes the account and every ancestor, with no priv-level check | 10.1 |
| Q13 | `paginate=false` works on `POST /roster`; the `cb_agents` error path crashes with `badarg` | 10.2, 10.22 |
| Q14 | Integers fine; `required_skills` joined without separator; `misses` crashes the chunk's conversion | 10.14 |
| Q15 | `kz_term:is_empty({'halt', _})` is `false` | 10.1 |
| Q17 | Default sort is descending | §6.1 |
| Q18 | Exact match, no validation; stored values listed (behaviour on no match revised in v4) | §5.3 |
| Q19 | `ring_all` rings the highest-`acdc_agent_priority` group | §4.3, 10.32 |
| Q22 | 0 becomes 3600 in `cf_acdc_member` too | 10.20 |
| Q26 | Key `<AgentId>::<Timestamp>` (seconds); archived as `status_stat`, marked in place | §7.2, §8, 10.34 |

**Resolved in v2:** Q16 (`Summarized` shape, §4.12), Q23 (gen_listener concurrency, §7.4), Q24 (when summary and agent rows are created, §7.2–7.3), Q25 (multi-node behaviour, §7.7).

---

## 12. Source files reviewed

**ACDC (`src/`):** **every file fully read** for v4 (agent, queue, callflow, stats, Blackhole, `kapi_*`, Crossbar, eavesdrop, recordings, announcements, maintenance and all supervisors). The v3 lists below are kept for reference.

**v3 reading (superseded):**
- Fully read:
  - Crossbar modules: `cb_queues.erl`, `cb_agents.erl`, `cb_acdc_call_stats.erl`
  - App start: `acdc_app.erl`, `acdc.app.src`
  - Queue and stats internals: `acdc_queue_fsm.erl`, `acdc_stats.erl`
  - Headers: `acdc.hrl`, `acdc_stats.hrl`, `acdc_queue_manager.hrl`
- Targeted reads:
  - Queues: `acdc_queue_manager.erl`, `acdc_init.erl`, `acdc_maintenance.erl`
  - Stats: `acdc_stats_util.erl`, `acdc_stats_etsmgr.erl`, `acdc_agent_stats.erl`
  - Agents util: `acdc_agent_util.erl`
  - Agents: `acdc_agent_fsm.erl`, `acdc_agent_listener.erl`
  - Callflow: `cf_acdc_member.erl` (full read in v3)
  - Shared: `acdc_util.erl`
  - AMQP contracts: `kapi_acdc_stats.erl`, `kapi_acdc_queue.erl`, `kapi_acdc_agent.erl`

**Additional context:**
- Config and schemas: `acdc_config.hrl`, `queues.json` (schema), `queue_update.json` (schema)
- Views: `acdc.json`, `queues.json`, `agents.json`, `call_stats.json`, `agent_stats.json`
- AMQP: `kapi_resource.erl`, `kz_amqp_worker.erl`, `gen_listener.erl`
- Crossbar internals: `crossbar.hrl`, `crossbar_bindings.erl`, `kazoo_bindings.erl`, `crossbar_doc.erl`, `crossbar_view.erl`, `api_resource.erl`, `api_util.erl`, `cb_context.erl`, `cb_simple_authz.erl`
- Kazoo libraries: `kz_json.erl`, `kz_term.erl`, `kz_binary.erl`, `kz_datamgr.erl`, `pqueue4.erl`
- AMQP and federation (v4): `kz_amqp.hrl`, `kz_amqp_util.erl`, `kz_amqp_util.hrl`, `kz_amqp_connections.erl`, `kz_amqp_bootstrap.erl`, `kz_amqp_federated_listeners_sup.erl`, `listener_federator.erl`, `kazoo_amqp_maintenance.erl`
- Schema and storage (v4): `kz_json_schema.erl`, `kzs_doc.erl`
- Schemas and views: `acdc.json`, `call_stats.json`, `agents.json`, `agent_stats.json`

---

## Addendum: context files

Every file in the project context (93 files), at its project path. The guide itself (`claude/ACDC_4.4_Crossbar_API.md`) is not listed.

```json
[
  "src/acdc.app.src",
  "src/acdc.hrl",
  "src/acdc_agent_fsm.erl",
  "src/acdc_agent_handler.erl",
  "src/acdc_agent_listener.erl",
  "src/acdc_agent_maintenance.erl",
  "src/acdc_agent_manager.erl",
  "src/acdc_agent_stats.erl",
  "src/acdc_agent_sup.erl",
  "src/acdc_agent_util.erl",
  "src/acdc_agents_sup.erl",
  "src/acdc_announcements.erl",
  "src/acdc_announcements_sup.erl",
  "src/acdc_app.erl",
  "src/acdc_eavesdrop.erl",
  "src/acdc_handlers.erl",
  "src/acdc_init.erl",
  "src/acdc_listener.erl",
  "src/acdc_maintenance.erl",
  "src/acdc_queue_fsm.erl",
  "src/acdc_queue_handler.erl",
  "src/acdc_queue_listener.erl",
  "src/acdc_queue_manager.erl",
  "src/acdc_queue_manager.hrl",
  "src/acdc_queue_manager_diag.erl",
  "src/acdc_queue_manager_diag_sup.erl",
  "src/acdc_queue_shared.erl",
  "src/acdc_queue_sup.erl",
  "src/acdc_queue_thief.erl",
  "src/acdc_queue_worker_sup.erl",
  "src/acdc_queue_workers_sup.erl",
  "src/acdc_queues_sup.erl",
  "src/acdc_recordings_map_srv.erl",
  "src/acdc_recordings_sup.erl",
  "src/acdc_stats.erl",
  "src/acdc_stats.hrl",
  "src/acdc_stats_etsmgr.erl",
  "src/acdc_stats_sup.erl",
  "src/acdc_stats_util.erl",
  "src/acdc_sup.erl",
  "src/acdc_util.erl",
  "src/bh_acdc_agent.erl",
  "src/bh_acdc_member.erl",
  "src/bh_acdc_queue.erl",
  "src/cb_acdc_call_stats.erl",
  "src/cb_agents.erl",
  "src/cb_queues.erl",
  "src/cf_acdc_agent.erl",
  "src/cf_acdc_agent_availability.erl",
  "src/cf_acdc_member.erl",
  "src/cf_acdc_queue.erl",
  "src/cf_acdc_required_skills.erl",
  "src/cf_acdc_wait_time.erl",
  "src/kapi_acdc_agent.erl",
  "src/kapi_acdc_queue.erl",
  "src/kapi_acdc_stats.erl",
  "additional_context/acdc.json",
  "additional_context/acdc_config.hrl",
  "additional_context/agent_stats.json",
  "additional_context/agents.json",
  "additional_context/api_resource.erl",
  "additional_context/api_util.erl",
  "additional_context/call_stats.json",
  "additional_context/cb_context.erl",
  "additional_context/cb_simple_authz.erl",
  "additional_context/crossbar.hrl",
  "additional_context/crossbar_bindings.erl",
  "additional_context/crossbar_doc.erl",
  "additional_context/crossbar_view.erl",
  "additional_context/gen_listener.erl",
  "additional_context/kapi_resource.erl",
  "additional_context/kazoo_bindings.erl",
  "additional_context/kz_amqp_worker.erl",
  "additional_context/kz_binary.erl",
  "additional_context/kz_datamgr.erl",
  "additional_context/kz_json.erl",
  "additional_context/kz_term.erl",
  "additional_context/pqueue4.erl",
  "additional_context/queue_update.json",
  "additional_context/queues.json",
  "AGENTS.md",
  "CLAUDE.md",
  "CONTEXT.md",
  "kazoo_amqp_maintenance.erl",
  "kz_amqp.hrl",
  "kz_amqp_bootstrap.erl",
  "kz_amqp_connections.erl",
  "kz_amqp_federated_listeners_sup.erl",
  "kz_amqp_util.erl",
  "kz_amqp_util.hrl",
  "kz_json_schema.erl",
  "kzs_doc.erl",
  "listener_federator.erl"
]
```