# Console API used by the Android client

This inventory covers routes registered by `server.go` and the Flutter client. JSON uses UTF-8. Errors are generally `{"error":string}`. The client only controls this console. Agent/model work stays on the selected device's official CLI.

## Authentication and routing

`GET /api/session` is public and returns `{authenticated,version,language}` plus `csrf` when authenticated. `GET /api/login/ticket?t=...` is public, consumes a one-time local ticket, sets an HttpOnly SameSite=Strict `rymesh_session` cookie, then redirects to `/`. There is no password login. The embedded console issues the ticket to Flutter, which sends the resulting session cookie on API requests. Mutations require `X-CSRF-Token` from session/bootstrap. Remote-device calls use `/n/{device-id}/api/...`; the hub authenticates to the node using its configured node token. `/api/devices` is hub-local.

`GET /api/health` is public and returns `{ok,version,build,started_at,time}`.

The Android app starts the embedded Go console through `mobile.Mobile.start(filesDir, vaultKey)`. Flutter exchanges the returned local one-time ticket for a session. A standalone console or node serves a short app notice at `GET /`. `rymesh client` starts the standalone console in the background and prints its loopback URL.

## Phase 1 routes

| Method and path | Auth | Request | Response |
|---|---|---|---|
| GET `/api/bootstrap` | session | none | `{version,started_at,uptime_seconds,agents[],sessions[],profiles,tasks[],permissions[],counts,source_counts,csrf,node_name,import,config}` |
| GET `/api/agents` | session | none | Agent inventory object |
| POST `/api/agents/rescan` | session + CSRF | none | Agent inventory object |
| GET `/api/agents/{name}/commands` | session | none | CLI-provided command inventory |
| GET `/api/agents/{name}/models` | session | none | Models reported by the local CLI |
| GET `/api/sessions` | session | optional `agent`, `q`, `all=1` | `{sessions:Session[]}` |
| POST `/api/sessions` | session + CSRF | `{agent,cwd,title,settings?}` | 201 `{session:Session}` |
| GET `/api/sessions/{id}` | session | none | `{session,tasks[],event_count,last_seq,permissions[],settings}` |
| GET `/api/sessions/{id}/events` | session | `tail=1`, `turns`, `limit`; `before`; or `after` and `limit` | `{events:Event[],last_seq?,tail?,has_more?,limit?}`. Big fields may be clipped. |
| GET `/api/sessions/{id}/events/{seq}` | session | none | `{event:Event}` with full payload |
| POST `/api/sessions/{id}/messages` | session + CSRF | `{text,profile,request_id}` | 202 `{task,queue_position,queue_ahead}`. Duplicate request may return 200 `{task,duplicate:true}`. Local commands can return a different result. |
| GET `/api/sessions/{id}/stream?after={seq}` | session | optional `after`; `Last-Event-ID` also accepted | SSE events below |
| GET `/api/devices` | session | none | `{devices:Device[]}`. Device tokens are omitted. |
| GET `/api/nodes?fast=1` | session | optional fast flag | `{nodes:Node[],hub_only,current}` |
| GET `/api/nodes/self` | session | none | Current node identity and status |
| POST `/api/nodes/{id}/use` | session + CSRF | `{}` | Result object, records current node |
| GET `/api/nodes/{id}/snapshot` | session | none | Cached bootstrap snapshot |
| PUT `/api/nodes/{id}/snapshot` | session + CSRF | snapshot fields | Result object |

Session/event properties follow `internal/store` JSON tags. Events have `seq`, `task_id`, `kind`, `payload`, `ts`. Preserve unknown payload keys and event kinds. Normalized kinds include user, assistant, thinking, tool, tool_result, status and error. Tasks contain status, queue and timing fields. Exact optional fields vary by agent and task.

## SSE

`GET /api/sessions/{id}/stream` emits `retry: 2000`, then these event types:

- `hello` data `{session_id,last_seq}` reports persisted high-water sequence.
- `message` data `{seq,task_id,kind,payload,ts}` is a log entry and has SSE `id: {seq}`.
- `tasks` data `{tasks:Task[],permissions:Permission[],session_status}` refreshes active state.
- `error` data `{error}` tells the client the stream ended and should reconnect.
- `: ping` is a comment heartbeat.

Resume from the maximum of query `after` and `Last-Event-ID`. With neither, the service starts at the latest event. The web page connects with `after=lastSeq`, deduplicates events by sequence, and catches up by paging `/events?after={lastSeq}&limit=500` while `has_more`. It reconnects after transport closure and checks `/api/session` to detect expired authentication.

## Phase 3 routes

| Method and path | Request | Response |
|---|---|---|
| GET `/api/permissions?session_id={id}` | Optional session filter. | {permissions: Permission[]}. Permission fields include id, task_id, session_id, kind, tool_name, input, description, options, questions, plan, detail, status, and optional agent fields. Options are {id,label,detail?}. Questions are {id,question,options:[{label,description?}],multi,other,secret}. |
| POST `/api/permissions/{id}` | Approval: {decision:allow}, {decision:allow_session}, or {decision:deny,message:reason}. Agent-offered decision IDs are accepted. Question: {decision:answer,answers:{question-id:[option-label]}} or {decision:skip}. Plan: offered decision ID with optional message. | {ok:true,status,label,detail}. Errors are {error:string} with 400 invalid decision/answers, 404 missing permission, or 409 resolved/not waiting. |
| GET `/api/agents/{name}/commands` | No body. Name is codex, claude, or hermes. | {commands:[{name,description}]}. Slash commands are sent unchanged as message text. |
| GET `/api/agents/{name}/models` | No body. | {models:[{id,label,default?,...}]}. Values come from the local CLI. |
| PATCH `/api/sessions/{id}` | {settings:{model:model-id,effort:effort-id}}. Settings are partial and saved per conversation. Top-level title and hidden are also supported. | Settings update: {ok:true,settings:{model:model-id,effort:effort-id}}. Other shapes may return the updated session. |
| POST `/api/tasks/{id}/cancel` | {} | {ok:true} after the task receives a stop request. Errors use {error:string}. |

GET /api/sessions/{id} includes persisted permissions[] and per-session settings. Imported sessions carry source and read_only in the Session object. SSE tasks frames include current tasks and permissions, while transcript permission and permission_result events add and resolve cards during a live turn.

## Later-phase routes

### Settings, devices and migration

These routes require an authenticated session. Mutations require CSRF. Device, SSH host, key and vault requests always go to the hub. General settings and agent maintenance apply to the selected node. Send the interface language setting to the hub.

| Method and path | Request | Response |
|---|---|---|
| GET `/api/settings` | None | {version,started_at,agents,config,counts,source_counts,status:{pid,boot_id,service,unit}} |
| PATCH `/api/settings` | Partial {default_cwd?:string,max_concurrent?:integer,language?:string}. Concurrency is 1–32. Language is empty for system, en or zh. | {ok:true,config:{default_cwd,max_concurrent,language}}. Invalid directory, concurrency or language returns 400. |
| GET `/api/ssh/hosts` | None | {hosts:[{alias,host,user,port,key_path}]} from concrete SSH config aliases. |
| GET `/api/devices` | None | {devices:Device[]} |
| POST `/api/devices` | Device input below. Transport defaults to ssh. | 201 {device:Device} |
| PATCH `/api/devices/{id}` | Partial device input | {device:Device}. Changing the SSH target clears the pin. |
| DELETE `/api/devices/{id}` | None | {ok:true} |
| POST `/api/devices/{id}/test` | {} | {stage:hostkey,hostkey:{key,fingerprint,known}} on first contact, {stage:auth,error,password_auth,public?} when authentication is needed, {stage:ready,platform?,installed?,device?,node?} on success, or {stage:error,error} on connection failure. |
| POST `/api/devices/{id}/trust` | {key:string} from the host key probe | {device:Device}. The hub probes again and returns 409 if the key changed. |
| POST `/api/devices/{id}/install-key` | {password:string} | {ok:true}. Requires a pinned host key and a selected public key. Uses the password for one connection. |
| POST `/api/devices/{id}/deploy` | None | SSE progress {text}, failed {error}, or done {device:Device}. On Darwin the hub can pair with an existing console. |
| GET `/api/keys` | None | {keys:Key[],detected:[{name,path,public,fingerprint,encrypted,imported,used_by}],agent:boolean} |
| POST `/api/keys/generate` | {name:string} | 201 {key:Key} |
| POST `/api/keys/import` | {path:string,passphrase?:string,name?:string} | 201 {key:Key} |
| PATCH `/api/keys/{id}` | {name:string} | {ok:true} |
| DELETE `/api/keys/{id}` | None | {ok:true}, or 409 when a device uses the key. |
| POST `/api/vault/export` | {devices:string[],qr?:boolean,code?:string} | File export returns {bundle,code,filename,warnings}. Save the bundle string directly as the file. QR export requires the receiver’s 16-character pairing code and returns {warnings,qr_svg? ,qr_error?}. |
| POST `/api/vault/import` | {bundle:string,code:string} or {qr:string,code:string}, where qr is the decoded scanner text | {added,updated,keys}. Matching device IDs are updated. |

Device input accepts name, transport, ssh_host, ssh_port, ssh_user, key_path, key_id, use_agent, password, password_auth, remote_port, url and token. Device responses include the configuration fields except password and token, plus id, has_token, trusted and optional fingerprint. Key responses include public key metadata and usage. Private keys and passwords remain in the hub vault outside of sealed transfers.

Agent maintenance runs on the selected node. GET /api/agents/updates returns {updates:[{name,label,installed?,latest?,available,method,command,error?,checked_at}]}. POST /api/agents/{name}/update accepts an empty JSON object and returns {ok,method,command,version,agent,output}; 409 means an update is already running. POST /api/agents/{name}/restart accepts an empty JSON object and returns {ok,restarted,agent,tasks?}. A response of 202 means running or waiting tasks were scheduled for restart. Both POST routes return 404 for unknown agents.

The settings config view includes home, default_cwd, allowed_roots, max_concurrent, data_dir, log_dir, port, bind_addrs, easytier_iface, easytier_ip, db_path, permission_ttl_minutes, session_ttl_hours, import_on_start, import_history_limit, import_exclude_roots and task_log_max_bytes. Counts and source_counts are keyed by task status and history source, respectively. Key objects contain id, name, type, fingerprint, public, source, created (Unix seconds) and used_by (device names).

These routes support the other console features. Exact handler-specific request/response fields remain in the Go source.

| Method and path | Purpose |
|---|---|
| GET `/api/tasks`, GET `/api/tasks/{id}`, POST `/api/tasks/{id}/cancel`, `/retry`, GET `/api/tasks/{id}/log` | Task status, actions, logs |
| GET `/api/permissions`, POST `/api/permissions/{id}` | Approval list and decision |
| GET `/api/settings`, PATCH `/api/settings` | Console settings |
| POST `/api/cwd/check` | Working-directory validation |
| GET `/api/ssh/hosts`; POST `/api/devices`; PATCH/DELETE `/api/devices/{id}`; POST `/test`, `/trust`, `/deploy`, `/install-key` | Device management/deployment |
| GET `/api/keys`; POST `/api/keys/generate`, `/import`; PATCH/DELETE `/api/keys/{id}` | SSH keys |
| POST `/api/vault/export`, `/api/vault/import` | Device vault transfer |
| GET `/api/files?path={absolute-path}` | File listing `{path,parent,home,entries:[{name,dir,size,mtime,link?}],truncated}`. Empty path uses configured `default_cwd`. `parent` is empty at the root. Entries are directories-first, case-insensitive, include dotfiles, and are capped at 5000. Relative paths/non-directories return 400, denied access 403, missing paths 404, filesystem errors 500. |
| GET `/api/files/download?path={absolute-path}` | Raw bytes for a regular file, with `Content-Disposition`, inferred `Content-Type` (or `application/octet-stream`) and range support. Directories and other non-regular files return 400 `只能下载普通文件`. |
| POST `/api/files/upload?dir={absolute-directory}&name={filename}` | Raw `application/octet-stream` body. Returns `{name,path,size}`. On collision the server chooses a free suffixed name. Invalid names return 400, missing directory 404, non-directory 400, insufficient disk space 507, interrupted upload 400. |
| POST `/api/files/rename` | JSON `{path,name}`. Returns `{path}`. Renames in the same parent. Existing destination returns 409, invalid name 400, missing source 404. |
| POST `/api/files/delete` | JSON `{path}`. Returns `{ok:true}`. Removes files, symlinks, or directory trees. Protected paths return 403. |
| POST `/api/terminals` | JSON `{cwd,cols,rows}` where cwd is an allowed directory and dimensions are positive terminal cells. Returns `{id,cwd}` after starting an interactive login shell. Hub-only consoles return 400. |
| GET `/api/terminals/{id}/stream?after={byte-offset}` | `text/event-stream` frames `out` with `{at,d}` where `d` is base64 terminal bytes and `at` is their absolute offset, followed by `exit` `{code}`. Reconnect at `at + decoded-byte-length`. The retained output window is 256 KiB. |
| POST `/api/terminals/{id}/input` | JSON `{data}` containing UTF-8 encoded input bytes, including terminal escape sequences. Returns `{ok:true}`. Ended PTYs return 410, missing IDs 404. |
| POST `/api/terminals/{id}/resize` | JSON `{cols,rows}`. Returns `{ok:true}` after resizing the PTY. |
| DELETE `/api/terminals/{id}` | Ends the shell and returns `{ok:true}`. Idle terminals are reaped after 30 minutes and at most eight can be active. |
| GET `/api/agents/updates`; POST `/api/agents/{name}/update`, `/restart` | Agent maintenance |
| `/n/{node}/api/{rest...}` | Authenticated node relay |

### Settings and device flow details

- The settings response uses an array for agents. Each entry includes strings name, label, auth_detail and permission_detail, booleans available, authenticated, supports_resume, supports_stream and supports_permissions, and optional strings version, binary, model and error. started_at is an RFC 3339 timestamp. status contains numeric pid and string boot_id, service and unit. Task count and source count values are integers.
- To select an SSH identity, send key_id for a vault entry, key_path for a console-side file, or use_agent: true when the inventory reports agent: true. Clear the other key fields when replacing an identity. With password_auth: true, a nonempty password is required on create or when switching from key authentication. An omitted password on a password-authenticated edit preserves the stored password.
- A hostkey probe returns hostkey: {key, fingerprint, known, mismatch?}. key is the complete host key string sent back to trust. Pinning can fail with 404 for a missing device, 502 for probe failure or 409 when the observed key differs from the supplied one. A ready SSH response reports platform as OS/architecture, installed as the node’s version string (empty if absent), device, and optional node with online status. The public field of an auth response is the public key text for manual or one-time password installation. install-key rejects unpinned devices and does not store the one-time password.
- Deployment streams event names progress, failed and done with JSON data. Progress text can occur repeatedly. failed and done are terminal outcomes. A precondition failure such as an unpinned SSH device can arrive as an SSE failed event with HTTP 200. An unknown device returns a JSON 404 before streaming.
- SSH key import accepts a server-side path directly under the console account’s ~/.ssh, plus the passphrase and optional display name. Protected keys require the correct passphrase. Key list entries and mutation responses never include private key material. After successful import the vault can replace devices’ original file references with the imported key ID.
- vault export warnings are an array of messages (or null). Warnings can identify protected file keys that need importing first, ssh-agent devices that need a different key on the receiver, and unreadable stored passwords. A successful QR export returns SVG containing a QR code whose decoded text begins with RYMESH1:. Import accepts that decoded text in qr, or the raw JSON file bytes decoded as UTF-8 in bundle. code is the pairing or file decryption code. Import success returns integer added, updated and keys counts. Invalid input or a decryption failure returns a JSON error.

## Group collaboration routes

Design: `docs/group-design.md`. A group belongs to one node; members are Agents on that node. Every member turn is an ordinary task run by the node's official CLI (the console only stores messages and hands text to the CLI). All routes need a session and, for mutations, CSRF; through a hub they are reached as `/n/{device-id}/api/groups/...` like every other node route. `GET /api/bootstrap` also returns `groups: Group[]`.

Objects:

- `Group` `{id,title,cwd,phase,host,settings,members:Member[],approved_plan_seq,last_seq,needs_you,merged,round,pending_branches,progress,unread,created_at,updated_at}`. `phase` is `idle | discuss | awaiting_approval | execute | review | paused`; `idle` is the resting state between rounds (new groups start idle; a user message while idle starts the next round) and old data saying `done` reads as `idle`. `round` is the current round number (0 before the first). `pending_branches` is the list of unmerged execution branches across rounds (additive; `merged` is kept but the app uses this). `progress` is `{done,total}`: executor tasks of the current round that handed in their report / all of them. `settings` is `{max_hops,max_replies,max_continue,max_parallel,max_depth,max_rework,block_retry,profile}`; defaults 3, 10, 5, 3, 2, 2, 2; `profile` (may be empty) is the permission profile used for execution turns, discussion turns are always read-only. `needs_you` is set by `@user`, a pending plan, a limit stop, a failure or a finished group, and cleared by the user's next action. `merged` is true once the cleanup after the host's merge removed every task worktree (the app then hides the Merge button); it is reset when the group finishes again. `unread` counts other people's visible events since the user last opened or streamed the group.
- `Member` `{name,agent,session_id,role:"host"|"member",settings:{model,effort},state:"idle"|"queued"|"running"|"approval"|"failed"}`. `session_id` is the member's hidden group conversation (`source=group`); open it with the normal session routes.
- `GroupEvent` `{seq,group_id,kind,root,sender,target,hop,depth,task_id,body,meta,ts,round}` (`round` is 0 for events from before rounds existed). `kind` is `msg | deliver | phase | plan | approve | assign | report | review | system`. `meta` is an object: msg quiet `{quiet:true}` (a hidden reply), msg from the user `{request_id}`; deliver/assign `{purpose,...}`; plan `{title}`; approve `{approved,plan_seq,mode?:"adopt"|"execute"|"dismissed",edited?,note?}` (`dismissed` with `approved:false` is written when the user sends a message while a plan awaits approval: the plan is set aside and the group goes idle before the message opens the next round); phase `{from,to}`; assign `{name,worktree_path,branch,exec_session_id}`; report `{diff_stat,name}`; review `{verdict:"pass"|"rework",to,note}`; system `{code,needs_you}` (`limit` also has `can_continue`, `done` (a round finished) has `branches`, `round_started` has `round` and `title` and opens a round, `pending_branches` has `count` and says earlier branches are still unmerged).

| Method and path | Request | Response |
|---|---|---|
| GET `/api/groups` | none | `{groups:Group[]}` |
| POST `/api/groups` | `{title,cwd,members:[{name?,agent,model?,effort?,role?}],settings?}`. Names default to the agent name (`codex`, `codex2`, ...); the first member is the host unless one has `role:"host"`. | 201 `{group}`; 400 on bad names, unavailable Agent or disallowed `cwd` |
| GET `/api/groups/{id}` | none | `{group}` |
| PATCH `/api/groups/{id}` | `{title?,settings?,add_members?,remove_members?,host?,member_settings?}`. `settings` is partial and range-checked (max_hops 1-20, max_replies 1-100, max_continue 0-50, max_parallel 1-8, max_depth 1-3, max_rework 0-10, block_retry 0-10, `profile` must exist for a member's agent); out of range is 400. `host` is a member name. `member_settings` is `{name:{model,effort}}`, written to the member and to its group and execution sessions, so every later task of that member runs with it (a running task keeps its own). | `{group}`; 409 when removing the host or a member that is still working, or changing `host` in phase execute/review (also while paused from them); 404 for an unknown member. Posts system events `settings_changed` / `host_changed`. |
| DELETE `/api/groups/{id}` | none | `{ok:true}`. Cancels its tasks, force-removes its worktrees and branches, trashes member sessions. |
| GET `/api/groups/{id}/events` | `limit` (default 200, max 500) and one of `after={seq}`, `before={seq}`, or neither (newest page) | `{events:GroupEvent[],has_more}` oldest first. Opening a group without `after`/`before` marks it read. |
| GET `/api/groups/{id}/stream?after={seq}` | `after` or `Last-Event-ID`; neither starts at the latest event | SSE: `hello {group_id,last_seq}`; `message` GroupEvent with SSE `id: {seq}`; `group {group}` whenever the group or a member's state changes (sent once right after `hello`); `error {error}`; `: ping` comment heartbeat |
| POST `/api/groups/{id}/messages` | `{text,request_id}` | 202 `{event}`; a repeated `request_id` returns 200 with the same event. A message goes to whoever it `@`names (`@all` = everyone), else to the host. A paused group only records it. |
| POST `/api/groups/{id}/plan` | `{}` | `{ok:true}`. Kept for compatibility, the app no longer calls it. Asks the host for a `rymesh-plan` now (phase discuss or awaiting_approval). |
| POST `/api/groups/{id}/approve` | `{plan_seq,mode?,edited_text?}` approves (409 unless `plan_seq` is the newest plan). `mode` is `"execute"` (default: dispatch and run the plan) or `"adopt"` (the round ends with the plan as its result: phase `idle`, nothing dispatched, no worktrees); anything else is 400. A plan set aside this way (see `dismissed`) can still be adopted later with `{plan_seq,mode:"adopt"}` while the group is `idle` or `discuss` (phase and round unchanged; once only); `execute` on it is 409. `{reject:true,note}` sends the plan back | `{group}`. Only this route can approve; text written by an Agent never does. |
| POST `/api/groups/{id}/continue` | `{}` | `{group}`. Lets a round that hit its hop/reply limit run on (409 past `max_continue`). |
| POST `/api/groups/{id}/stop` | `{}` | `{group}`. Cancels every running and queued task of the group and pauses it. |
| POST `/api/groups/{id}/resume` | `{}` | `{group}`. Leaves `paused` and re-runs cut-off or failed turns. Also retries failed turns of an unpaused group. |
| POST `/api/groups/{id}/merge` | `{}` | `{group}`. Hands every pending branch (all rounds) to the host as one ordinary task; 409 when nothing is pending or while executing, reviewing or paused. Merged worktrees and branches are removed afterwards. |
| GET `/api/groups/{id}/export` | none | `application/x-ndjson`, one GroupEvent per line |

Errors are `{error}` with 400 invalid input, 404 unknown group, 409 wrong phase or limit, 413 oversized text.

Execution worktrees: with two or more execution tasks running at once each gets its own git worktree at `<group cwd>/.rymesh/worktrees/<group id>/r<round>-<name>` on branch `rymesh/<group id>/r<round>-<name>` (created from the group directory's HEAD; `.rymesh/` is appended to `.git/info/exclude`). `worktree: same` is only honored for a single executor. Outside a git repository executors run one at a time and a `system` event (`code: "no_git"`) says so. Merging is never automatic.
