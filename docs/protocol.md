# Eno device protocol v1

Status: Phase 1 implements strict Pydantic/Dart models, shared fixtures, TLS
pairing, and `/ws/device` echo. Voice/tools below specify later phases. See
[Phase 1 implementation and test report](phase-1.md). The legacy
`/ws/chat/{chat_id}` contract remains separate. Normative terms MUST/SHOULD apply
to the new endpoint only. Version: integer `v: 1`.

## Trust bootstrap and pairing

1. Mac generates a persistent self-signed TLS certificate/private key in its
   application support directory (private key mode 0600, excluded from git).
   Use TLS 1.2+; SHA-256 fingerprint is the lowercase 64-character hex digest of
   the complete DER leaf certificate, not its public key. Pin comparison must
   happen in the TLS transport before sending any HTTP or WebSocket credentials.
2. Only the local Mac control UI may create a pairing invitation. QR payload:
   `{"v":1,"scheme":"eno-pair","host":"eno.local","port":8443,"token":"<random-256-bit-base64url>","cert_sha256":"<64-hex>","expires_at":"<UTC-RFC3339>"}`.
   Five-minute expiry, single atomic consumption, no Bonjour-advertised secret.
   The Mac must display the fingerprint for manual comparison. Do not put the
   invitation or token in logs, analytics, URL query strings, or clipboard by default.
3. Phone scans QR, validates fields/expiry, pins the certificate, then calls
   `POST https://host:port/api/device/pair` with JSON `pairing_token`,
   `device_name`, `platform` (`ios`/`android`), and `protocol_version:1`.
   Reply: `device_id`, `access_token`, `token_type:"bearer"`, `protocol_version:1`.
   Phase 1 reuses `PairedDevice` rows, hashes and revocation; verifies the stored
   hash as well as JWT signature, expiry, owner and device id. Do not accept an
   ordinary owner JWT as a device credential. Define an explicit re-pair flow
   when the existing JWT expires; no silent infinite refresh in v1.
4. Store credentials in Keychain/Android Keystore-backed secure storage. Persist
   pin and device id with the credential. A changed pin fails closed and requires
   local Mac fingerprint verification/re-pairing; never auto-trust a replacement.
   A system-wide bad-certificate callback is forbidden. Reject redirects.
5. Manual host entry and `_eno._tcp` Bonjour provide addresses only. TXT fields:
   `v=1`, `tls=1`, `server_id=<public-random-id>`; an untrusted advertisement cannot
   replace a pin. Manual first pairing requires entering the Mac's full
   fingerprint and one-time invitation token. A six-digit legacy code is not a
   replacement for pin verification.
6. One authenticated WebSocket per device at `wss://host:port/ws/device`.
   Tailscale addresses are allowed with the same pin check; no router port
   forwarding. LAN is the baseline: optional Tailscale connectivity has its own
   external coordination dependency, never a dependency for local inference.
   Address changes must not disable hostname/SAN validation globally: native
   pinning transport validates the expected leaf, validity and approved identity
   for the stored server, and uses SANs where available. Phase 1 must test
   LAN hostname/IP and Tailscale IP pinning on supported transports.

## Session handshake and envelope

Phone sends `hello` within 5 seconds of upgrade; Mac replies `hello`, then phone
sends `auth`; Mac replies `auth` with `status:"ok"`, then a state snapshot. No
application event or binary data is accepted before auth, even from loopback.
Unauthenticated sockets have a 10-second total deadline and strict small limits.
Credentials appear only inside encrypted auth frames, never in query strings.
A second authenticated socket replaces the first (close old socket with 4009).
Revocation closes the active socket immediately with 4003, cancels generation,
and blocks reconnects. Check revocation on admission and each new turn/tool result.

All JSON controls have:

```json
{"v":1,"type":"state","id":"s-12","session_id":"session-1","turn_id":"turn-1","payload":{"state":"thinking"}}
```

`id` is unique per sender/session (1–128 ASCII characters); `session_id` is
server-issued after auth; `turn_id` is required for turn-scoped events and absent
for handshake/session controls. IDs are opaque, case-sensitive, nonempty printable ASCII strings without spaces.
`payload` is an object. Unknown versions/types, extra fields and invalid enum
values produce `error(code:"invalid_message")`; never coerce strings to numbers.
Limits: 64 KiB UTF-8 control message except image tool_result (2 MiB), 128 KiB
binary frame; maximum one pending photo, one uplink and one downlink audio stream.
Reject oversized transport frames before JSON decoding. IDs in fixtures are
illustrative, not real secrets. `hello`/initial `auth` omit `session_id`.

| Type | Direction | Payload (required unless marked ?) |
| --- | --- | --- |
| hello | both | `protocol_versions:[1]`, `platform` (client: ios/android; server: macos), `capabilities:[string]`; server additionally `server_id` |
| auth | phone→Mac | `device_id`, `access_token` |
| auth | Mac→phone | `status:"ok"`, `device_id`, `session_id` (also establishes envelope session id) |
| state | Mac→phone | `state:idle/listening/thinking/speaking/looking`, `life_state?:{mood,energy,activity}`, `reason?:string`; energy 0–1, mood/activity strings |
| audio_start | both | `stream_id:uint32`, `encoding:"pcm_s16le"`, `sample_rate_hz`, `channels:1`, `frame_ms:20/40`; phone rate 16000, Mac rate 24000 |
| audio_chunk | phone→Mac | Binary envelope below; no JSON samples |
| audio_end | both | `stream_id`, `final_seq` (last sequence, -1 if empty), `reason:complete/cancelled/error` |
| transcript | Mac→phone | `text`, `final:bool`; partial replaces the earlier partial; final commits it |
| assistant_text_delta | Mac→phone | `text`, `seq:uint32`, `final:bool`; final may carry empty text |
| assistant_audio_chunk | Mac→phone | Binary envelope below; no JSON/base64 samples |
| interrupt | phone→Mac | `reason:barge_in/user_cancel`; turn id identifies the cancelled turn |
| interrupt | Mac→phone | `ack:true`, `reason:barge_in/user_cancel`; after producer cancellation |
| tool_request | Mac→phone | `tool_call_id`, `name`, `arguments`, `expires_at` (UTC RFC3339) |
| tool_result | phone→Mac | `tool_call_id`, `name`, `status:ok/cancelled/denied/error`, `result` (object; empty on cancellation), `error_code?:string` |
| toast | Mac→phone | `message`, `level:info/warning` |
| error | both | `code`, `message`, `retryable:bool`, `related_id?:string` |
| ping / pong | both | `nonce` (matching opaque string); session-scoped |

Sender/direction determines the typed auth/interrupt variants. Integers are bounded
unsigned 32-bit unless otherwise specified. Audio stream id 0 is reserved. Stream
ids cannot be reused within a session. Supported capabilities are initially
`audio_pcm`, `camera_jpeg`, `local_reminders`, `echo`; advertise only implemented features. Phase 1 advertises `echo` only.

## Binary audio framing

Each WebSocket binary **message** is one header followed by PCM samples. WebSocket
fragmentation must be reassembled before decoding. Header = 16 bytes, network byte
order: `magic[2]="EN"`, `version:u8=1`, `kind:u8` (1 audio_chunk, 2
assistant_audio_chunk), `stream_id:u32`, `seq:u32`, `pcm_byte_length:u32`.
PCM samples alone are signed little-endian 16-bit mono. Validate declared length,
active stream, direction, sequence and even byte count; reject before decoding.
Sequence starts at 0. A 20 ms uplink frame has 640 sample bytes, downlink 960;
40 ms has 1280/1920. Only the final frame may be shorter. Header makes stream
identity explicit so queued audio from a cancelled turn cannot leak into a new one.
`audio_start` binds stream id to turn id before any chunks. No JSON per chunk.
`audio_end` follows the final chunk on the ordered socket. It means producer EOF;
phone returns to idle only when its playback buffer is drained.

Use bounded producer/playback queues (initial budget 200 ms); begin playback on
the first valid reply chunk. Apply backpressure; never drop arbitrary PCM samples
and continue as though contiguous. On overflow cancel the stream and issue
`error(code:"audio_backpressure")`. Process controls promptly with bounded audio
writes; do not enqueue large image sends ahead of interruption controls.

## Turns, barge-in and reconnect

Phone chooses a new turn id at the first audio_start after local VAD/PTT. Mac
transitions idle→listening→thinking→speaking→idle; tool requests may move
thinking→looking→thinking. Partial transcripts are optional. Mac echoes the
turn id for every related event. One active generation per device; model scheduler
serializes expensive inference across devices. Server life state does not grant
permission to activate a phone microphone/camera.

On barge-in the phone immediately stops/flushes local output, marks old stream ids
cancelled and sends interrupt. Mac cancels STT/LLM/TTS tasks and sends ack, then
accepts a new turn. Ignore already-in-flight chunks/results from the cancelled
turn; retain a bounded cancellation tombstone set for the session. Target audible
cutoff ≤200 ms, measured on hardware; not a Phase 0 performance claim.

Ping every 20 seconds, disconnect after 60 seconds without a response. Reconnect
uses exponential backoff 1–30 seconds with jitter; re-authenticate and request a
fresh state. New server session id on every connection; no automatic audio/photo
replay or turn resume. Cancel pending tools and discard session image context on
disconnect. Auth failure/pin mismatch/revocation stop retry until user action.

## Tools, consent and image lifetime

Tools v1 (router executes remember/forget/get_time on Mac; only phone operations
cross the socket):

| Name | Arguments | Result |
| --- | --- | --- |
| take_photo | `purpose:string` (1–500 chars) | `image:{mime:"image/jpeg",width,height,data_base64}` |
| remember | `fact:string`, `scope:core_style/personal/academic` | `memory_id:string` (Mac-local) |
| forget | `memory_id:string` | `deleted:bool` (Mac-local; ownership/scope checked) |
| set_reminder | `title:string`, `at:string` (RFC3339 with UTC offset), `timezone:string` (IANA) | `notification_id:string`, `scheduled_at:string` |
| get_time | `timezone:string` (IANA) | `now:string` (RFC3339), `timezone:string` (Mac-local) |

The internal router uses the same call id/name/arguments/result schema; phone
never receives memory contents merely to carry out a Mac-local action. Ambiguous
reminder dates or forget targets require clarification. Use local phone
notifications, not push or exact-alarm permission by default; expose scheduling
precision limits. A retry with the same call id returns the original result,
never creates duplicate reminders. Reject unknown/expired calls and invalid tool
arguments. Pending tools expire after 120 seconds unless cancelled sooner.

Mac routes visual phrases cheaply and uses the local LLM for ambiguous cases.
Play a pre-rendered persona filler as a regular reply audio stream before waiting
for camera, then send take_photo. Phone shows preview, purpose, visible camera
indicator, shutter and Cancel. Capture only on shutter tap. Background request
waits for user tap to foreground the app (or validated platform camera path).
A denied/cancelled result must resume the conversation without inventing an image.

Strip EXIF, orient correctly, downscale to ≤1024 px on the longest edge. Maximum
JPEG 1 MiB decoded; validate base64 and actual image format/dimensions on Mac,
reject decompression bombs. Single tool_result contains base64 image (bounded
exception to JSON limit). Images stay in volatile session context for follow-up;
do not write files, DB entries, attachment storage, previews in logs, or memory
extractions by default. Release on disconnect/session end, cancellation, or
explicit user discard; do not promise secure erasure of process memory.

## Contract verification in Phase 1

Implemented: 107 JSON controls (valid/invalid) and 10 binary vectors, shared by
Python and Dart, plus Python schema freshness. Regenerate with
`scripts/generate_device_contract.py`. The integration suite also tests actual TLS
listeners, pin-aware Python/Dart clients and active revocation. Stateful voice
sequence/backpressure and tool execution remain Phase 2/3.

Original acceptance plan: add `docs/fixtures/device-v1/{valid,invalid}/*.json` plus binary header test vectors
with a manifest naming expected type, direction and rejection reason. Pydantic
(discriminated unions, strict validation) and Dart sealed models run against the
identical repository fixture paths, including round-trip normalization. No
independent copies. Cases: every message/variant/tool, missing/extra keys,
unknown version, auth deadline, wrong direction, token-less local client,
revoked/expired device, replayed pairing invitation, mismatched pin, invalid
rates/length/sequence, stale stream, corrupt JPEG, cancellation and reconnect.
Phase 1 echo mode carries test data only, does not load MLX or microphones.

## Reviewable walkthrough (documentation demo only)

`QR → pinned HTTPS pair → WSS hello/auth → idle → audio_start + binary mic
frames → audio_end → final transcript → thinking → assistant deltas +
audio_start/binary reply/audio_end → drained playback → idle`.

Camera variation: `thinking → filler audio → tool_request(take_photo) → looking
→ preview/shutter → tool_result(JPEG) → thinking → vision reply → speaking`.
Barge-in variation: `speaking → local output flush + interrupt → ack → listening
(new turn, new stream ids)`. These are acceptance scenarios, not implemented demos.

## Phase 1 echo boundary

The running skeleton advertises only `echo`. After authenticated hello/auth and
state, it answers session-bound ping with pong and returns valid binary framing
probes unchanged. Those probes keep the client header kind and are not assistant
audio. Controls for future phases receive `unsupported_in_phase`; no microphone,
model or photo is activated. Phase 1 runtime frame cap is 64 KiB. The larger
image/control bounds above become active with Phase 3's image path. Native and
CLI transports use a dedicated connection pinned to the exact DER leaf and its
validity, so explicit LAN hostname/IP aliases retain the paired identity. There
is no global certificate bypass. Device JWT expiry requires manual re-pairing.

## Phase 1 remediation: listener admission policy

Loopback admin HTTP accepts exactly one Host header, `127.0.0.1:<admin-port>`
or `localhost:<admin-port>` (case-insensitive hostname), no Origin header, and
requires the per-launch random `X-Eno-Admin` credential. These filters are added
protection against browser localhost access and DNS rebinding, never credentials.
Uvicorn does not trust forwarded peer headers. Admin still binds only 127.0.0.1.

Native device WebSockets omit Origin and must complete hello plus strict device
credential authentication. Any supplied Origin, including `null`, is refused
before upgrade. Browser device clients are deliberately unsupported in Phase 1.

`POST /api/device/pair` has a **4096-byte** body budget enforced in raw ASGI before
JSON parsing, including streamed requests without Content-Length. All attempts
(successful, bad-token, malformed and oversized) consume a peer-IP budget of
**30 per 60 seconds**, independent of invitation consumption. Throttled requests
receive **429** with `Retry-After: 60`; oversized requests receive **413** when
not already throttled. Behind one NAT, clients share a budget. At most 256 peer
buckets exist; active buckets are never evicted to reset an attacker's budget.
New peers are denied while the table is full; expired buckets are reclaimed.
Rate state is local to the single runtime and resets when it restarts.

Invitation entropy, hashed storage, five-minute lifetime, atomic one-use redemption,
TLS validation and mandatory device credentials are unchanged. A rejected rate
attempt cannot consume an invitation. Binary echo remains a Phase 1 framing probe;
stream sequencing, audio replay handling and voice behavior belong to Phase 2.


---

## Dual-Mode Local Gateway Extensions (`device-v1`)

The `device-v1` envelope and contract (`scripts/generate_device_contract.py` → `docs/fixtures/device-v1/schema.json` and `packages/eno_core/lib/src/schema.g.dart`) include the following authenticated multimodal controls and HTTPS companion endpoints on the TLS device listener (`:8443`):

### Additional Client → Server Control Messages
- `chat_submit` (turn-scoped): `{ "text": str, "conversation_id"?: Id, "model_id"?: Id, "persona"?: str, "mode"?: str, "attachments": [Id], "want_audio": bool, "generate_image": bool, "regenerate": bool }`. Requires non-empty `text` or `attachments`.
- `models_list` (session-scoped): `{}` — requests the live `model_capabilities` inventory.
- `model_select` (session-scoped): `{ "model_id": Id }` — switches the active local MLX chat/VLM/STT/TTS model and broadcasts updated `model_capabilities`.
- `conversation_subscribe` (session-scoped): `{ "conversation_id": Id }` — subscribes the session to live cross-device `sync_event` updates for an owner-authorized conversation.

### Additional Server → Client Control Messages
- `model_capabilities` (session-scoped): `{ "active_model": str, "stt_model"?: str, "tts_model"?: str, "vision_available": bool, "image_generation_available": bool, "stt_available": bool, "tts_available": bool, "models": [ModelDescriptor] }`.
- `turn_status` (turn-scoped): `{ "status": "accepted" | "queued" | "loading_model" | "started" | "completed" | "cancelled", "conversation_id"?: Id, "model_id"?: str, "queue_position"?: uint32, "message_id"?: uint32, "ttft_ms"?: uint32, "elapsed_ms"?: uint32, "tokens_per_sec"?: float }`.
- `image_progress` (turn-scoped): `{ "progress": 0.0..1.0, "step"?: uint32, "total_steps"?: uint32 }`.
- `image_completed` (turn-scoped): `{ "asset_id": Id, "mime": "image/png" | "image/jpeg", "width": 1..4096, "height": 1..4096 }`.
- `sync_event` (session-scoped): `{ "action": "message_created" | "delta" | "completed" | "cancelled" | "conversation_deleted", "conversation_id": Id, "request_id"?: Id, "role"?: "user" | "assistant", "text"?: str, "seq"?: uint32, "model_id"?: str, "sender_device_id"?: Id, "asset_ids": [Id] }`.

### Authenticated Device HTTPS Endpoints (`/api/device/*`)
All routes below require `Authorization: Bearer <paired_access_token>` and `X-Eno-Device-Id: <device_id>` (validated by `validate_device`):
- `GET /api/device/status` — gateway readiness, capabilities, and queue depth.
- `GET /api/device/models` & `POST /api/device/models/select` — local model inventory and active model selection.
- `GET /api/device/conversations`, `POST /api/device/conversations`, `GET /api/device/conversations/{id}`, `DELETE /api/device/conversations/{id}` — owner-scoped local conversation persistence and sync.
- `POST /api/device/attachments` — binary image upload (≤ 8 MiB), EXIF-transposed, metadata-stripped, downscaled to ≤ 1024 px JPEG, stored privately (`0600`) outside `/public`.
- `GET /api/device/assets/{asset_id}` — owner-verified private media download (`Cache-Control: private, no-store`).

### TLS & Tailscale Trust Modes (`PinnedClient`)
- `TrustMode.pinnedLeaf`: verifies the exact 64-hex SHA-256 DER leaf fingerprint across LAN, Tailscale IP, and `tailscale serve --tcp=8443` TLS passthrough.
- `TrustMode.tailscaleServeCa`: verifies OS root CAs and `.ts.net` hostname when `tailscale serve --https` terminates TLS inside the private tailnet.
- Arbitrary untrusted certificates, wildcard CORS, Tailscale Funnel, and silent cloud fallbacks are strictly forbidden.
