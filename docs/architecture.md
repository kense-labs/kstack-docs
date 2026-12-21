# System Architecture Design

KStack is engineered in **100% Pure K** using a strict **4-layer DDD architecture** (`domain` -> `application` -> `infrastructure` -> `interfaces`) compiled into three self-contained AOT binaries with zero reflection and zero GC stop-the-world pauses.

![KStack 4-Layer Architecture](diagrams/svg/kstack-architecture.svg)

## 1. Three-Binary Production Topology

| Binary | Responsibility | Runtime Characteristics |
| :--- | :--- | :--- |
| **`stack-models`** | Control Plane (402 `/api/v1/*` routes), OpenAI `/v1/*` Data Plane (35 endpoints), Agent Hub, Scheduler, OCI/Model Manager, Cloud/K8s/Slurm Drivers, TSDB & Maintenance | Event-driven HTTP/1.1 Keep-Alive Reactor + fixed 16-worker detached SSE pool + SQLite WAL |
| **`kstack-agent`** | Node daemon running on GPU/NPU hosts: dual-protocol multiplexed WSS tunnel, 7-vendor hardware telemetry, container/image RPCs, POSIX PTY terminal, P2P relay | Single static binary, `KSTACK_TOKEN_FILE`, `realpath` filesystem sandbox, `0700` PTY bridge |
| **`kstack-web`** | Static Console SPA server (52 routes, `@kense/ui`), `/install.sh` node bootstrapper, reverse proxy hooks | Ultra-lightweight static asset & installer entrypoint |

## 2. Four-Layer DDD Codebase Layout

```text
adapters/kstack/
├── service.k                 # stack-models entry point, background workers & graceful shutdown
├── agent.k                   # kstack-agent node daemon (WSS tunnel, 54 streams/RPCs, PTY, P2P)
├── web.k                     # kstack-web standalone console server
├── src/domain/               # Pure zero-I/O domain logic (41 unit tests + Z3/TLA+ proofs)
│   ├── model_fit.k           # VRAM / KV headroom / Tensor-Parallel planner
│   ├── scheduler_plan.k      # spread / pack / dedicated node placement & yield victim selector
│   ├── route_selector.k      # round_robin / least_load / HRW prefix_cache / pd_disagg
│   ├── sleep_wake.k          # awake / sleeping / waking / stopping FSM & 10 yield policies
│   ├── upstream_url.k        # Strict URL parsing, IPv4/IPv6 private & short-IP SSRF classifier
│   └── platform_token.k      # read < write < admin scope lattice (kpt- & Go gwp_ tokens)
├── src/application/          # Orchestrators & API boundaries
│   ├── rest_api_v1.k         # Direct /api/v1/* router, RBAC admin boundary & SSE/WS dispatch
│   ├── v1_gateway.k          # OpenAI /v1/* proxy, 16-worker SSE pool, PD disagg, Batch, MCP
│   └── stack_platform.k      # Kense OS project-scoped /stack actions
├── src/infrastructure/       # Real protocol drivers, persistence & OS/FFI integrations
│   ├── http_runtime.k        # Custom HTTP/1.1 Keep-Alive reactor, (tid, fd) detach & >1 MiB streaming
│   ├── upstream_client.k     # TLS 1.3 client, post-DNS multi-IP SSRF pin, chunked SSE passthrough
│   ├── engine_orchestrator.k # 6-engine CLI builder, Docker/Podman/K3s/KRun & Ray multi-node
│   ├── agent_hub.k           # Dual-protocol WS hub (agent_mux + Go yamux v0, MAX_AGENTS=256)
│   ├── accelerator_probe.k   # NVML v3 / Metal / ROCm / Ascend / Hygon / Kunlun / PPU drivers
│   ├── cloud_providers.k     # 7 external GPU cloud HTTP/GraphQL/signed protocol drivers
│   ├── hetero_clusters.k     # External K8s Secret+DaemonSet & Slurm HPC enrollment
│   ├── network_bench.k       # Physical NIC/IB/RoCEv2 discovery & multi-node mesh benchmark
│   ├── storage_ops.k         # O(1)-RAM 256 KiB streaming upload & fseeko HTTP 206 Range
│   ├── oci_registry.k        # OCI v2 pull/verify cache, 401 Bearer refresh & remote image.pull
│   ├── model_downloader.k    # HF/ModelScope/URL/S3 resumable download & P2P sync
│   ├── observability_ops.k   # TSDB, exact SQL percentiles, Prometheus/OTLP, .tar.gz diag bundle
│   ├── terminal_ws.k         # Go proto/terminal.go binary PTY WebSocket relay
│   ├── ai_assistant.k        # Live cluster-context streaming AI ops assistant
│   └── plugin_host.k         # Env-isolated subprocess plugin host & dynamic console manifest
└── src/interfaces/           # Wire entrypoints (model_api.k, stack_web.k)
```

## 3. Concurrency & Reactor Architecture

1. **HTTP/1.1 Keep-Alive Reactor (`http_runtime.k`)**:
   - Handles up to `MAX_KEEPALIVE_REQS = 1000` pipelined requests per connection with a **30s Slowloris hard deadline** and **`MAX_PARKED_BYTES = 16 MiB`** compacted arena.
   - Long-lived streams (SSE `/v1/*`, `/api/v1/events`, `/instances/{uuid}/logs`, WebSocket `/agent/connect`, `/terminal`, `/v1/realtime`) **detach** from the reactor using `(tid, fd)` ownership tuples (`HttpDetachTidSafety.tla`) so a slow stream never blocks control-plane latency and an FD can never be double-closed across threads.
   - Uploads to `PUT /api/v1/storages/{id}/files/upload` with `Content-Length > 1 MiB` bypass the in-memory HTTP body buffer inside the reactor while running full `rest_api_v1` auth & admin RBAC, streaming straight to disk in **256 KiB** O(1)-RAM chunks.
2. **Detached 16-Worker SSE Pool (`v1_gateway.k`)**:
   - Pre-spawns 16 (configurable via `KSTACK_SSE_WORKERS`, up to 64) persistent worker threads backed by a 128-slot ring queue, delivering **flat O(1) RSS** and **1.5 ms** TTFT proxy overhead while isolating reactor threads from upstream LLM generation times.
3. **Zero-Dynamic-SQL SQLite WAL Persistence**:
   - Every SQL statement across all **185 K source files** is parameterized (0 dynamic SQL interpolations, enforced by `scripts/check-kstack-sql-safety.py`), indexed (13/13 `USING INDEX`), and tuned for **100-way concurrent WAL** with 0 `SQLITE_BUSY` errors.
4. **Dual-Protocol Agent Hub (`agent_hub.k` + `ws_frame.k`)**:
   - Single endpoint `/api/v1/agent/connect` (`MAX_AGENTS = 256`, `MAX_UNAUTH_WS = 16`) inspects the first binary frame to transparently serve both Pure-K `agent_mux` (`KM`) and legacy Go `yamux` v0 (`0x00`) with 256 KiB `TYPE_WINDOW_UPDATE` flow control and reconnect session fencing (`AgentHubSessionFencing.tla`).

## 4. Kense OS Native Integration & Standalone Mode

KStack runs seamlessly either **embedded inside Kense OS** (delegating SSO, RBAC, billing receipts, and process supervision to KAuth / KPolicy / KBill / KAct — 9 `KENSE_REPLACED` compatibility routes) or **standalone** (`KSTACK_AUTH_MODE=standalone`, authenticating directly against SQLite `users` + Argon2id + platform tokens).

<!-- KS_SCROLLY_WALKTHROUGH -->
