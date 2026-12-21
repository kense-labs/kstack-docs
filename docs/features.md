# Platform Capabilities: Storage, OCI, Observability, PTY & Plugins

Beyond inference routing and scheduling, KStack delivers a complete **production GPU operations platform** spanning 52 console routes and 402 control-plane REST/SSE/WebSocket endpoints.

![Agent Multiplexed Tunnel, P2P & Storage](diagrams/svg/agent-tunnel-p2p.svg)

## 1. OCI v2 Image Distribution & Pull Proxy (`oci_registry.k`)

- **Real OCI v2 Manifest & Blob Verification**: Pulls manifests and layer blobs over native TLS 1.3 with real **SHA-256 digest validation** (zero placeholder digests), automatic **401 Bearer token refresh**, and AEAD-sealed registry credentials.
- **Pull Proxy & Cross-Node Sync**: Supports mirror/pull-source rules, proxy clusters, sync groups, archive URL inspection, and remote `image.pull` / `image.inspect` / `image.remove` RPC dispatch over the Agent Hub.

## 2. O(1)-RAM Streaming Storage & Confined File Browser (`storage_ops.k`)

- **O(1)-RAM Large-File Uploads (`> 1 MiB`)**: `http_runtime.k` intercepts `PUT /api/v1/storages/{id}/files/upload` above 1 MiB, enforces full `rest_api_v1` auth and admin RBAC, supports `Expect: 100-continue`, streams straight to disk in a fixed **256 KiB** buffer, and computes live SHA-256 without touching the 64 MiB HTTP body limit.
- **O(1) Seek HTTP 206 Range Downloads**: Uses portable POSIX `fseeko` / `fread` (`libSystem.B.dylib` / `libc.so.6` / `libc.so`) for exact byte ranges, suffix ranges (`bytes=-N`), and `416 Range Not Satisfiable` (Z3 proofs #15 & #45), with bounded async workers (`MAX_STORAGE_DL=16`).
- **Path Safety & Capacity Guards**: Strict `realpath` + `valid_root` confinement prevents symlink traversal escapes (Z3 proofs #11 & #30); `storage_reserve_free_bytes` rejects writes with `507` before disks fill (Z3 proof #35); `DELETE /api/v1/storages/{id}/cache` removes real `.part`/`.tmp`/`.cache` artifacts on disk and reports actual freed bytes.

## 3. Real-Time Observability, Event Bus & Diagnostics (`observability_ops.k`, `event_bus.k`)

- **Persistent Event Bus (`/api/v1/events`)**: Real long-lived SSE stream supporting `Last-Event-ID` resume, monotonic sequence numbers, and **200 ms per-client write timeout** to prevent slow clients from stalling event broadcasts (`EventBusReserveSlot.tla`).
- **Live Container & Pod Log Streaming (`/api/v1/instances/{uuid}/logs`)**: Real live log tailing over local runtimes or remote `logtail` agent streams, capped at `MAX_LOG_FOLLOW=64`.
- **Exact SQL Analytics & TSDB**: Exact `COUNT(*) + LIMIT 1 OFFSET k` percentiles (zero 2,000-row truncation, Z3 proof #42), DESC-subquery chart windows, Go-DTO-exact deployment monitor series, and background maintenance (30s GPU sampling, `data_retention` pruning of `kstack_sched_events`/`kstack_requests`, `incremental_vacuum`, `wal_checkpoint(TRUNCATE)`).
- **Prometheus, OTLP & Diagnostics Bundles**: Native `/metrics`, persisted OTLP export with isolated custom headers, and real `.tar.gz` cluster diagnostic bundle generation and download.

## 4. WebSocket POSIX PTY Terminal (`terminal_ws.k` & `agent.k`)

- Real kernel POSIX PTY (`openpty` + `TIOCSWINSZ` resize) for both **host shells** and **container `exec -it <container> <shell>`** over the multiplexed WSS agent tunnel.
- Unified **Go `proto/terminal.go` binary framing** (`[type:1B][len:u16be][payload]`), anti-CSWSH `Origin` validation, admin RBAC, per-node/global session quotas (Z3 proof #33), idle timeout, `0700` PTY bridge script permissions, and `SIGKILL`/`waitpid` zombie reaping.

## 5. Streaming AI Operations Assistant (`ai_assistant.k`)

- Reads live cluster telemetry, node health, GPU VRAM utilization, and deployment status directly from SQLite as grounded diagnostic context.
- Supports multi-turn `history` forwarding, native TLS 1.3 SSE streaming responses (60s upstream timeout), structured cluster findings, and model VRAM-fit recommendations.

## 6. Isolated Plugin Host (`plugin_host.k`)

- Full 16-route plugin lifecycle: catalog, install, enable, disable, restart, upgrade, rollback, logs, overrides, Prometheus metrics, and dynamic `/console/manifest`.
- Runs plugins in **env-isolated subprocesses** (stripping server secrets and encryption keys) with strict plugin ID path-traversal and shell-injection rejection.
