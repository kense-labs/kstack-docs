# KStack Pure-K vs Go-KStack Full Parity Matrix

Baseline reference (read-only): `projects/kstack/` (`internal/server/api/api.go` 395 routes + `plugins.go` 13 routes + `plugin_overrides.go` 3 routes + `/v1/*` data plane + `internal/proto` Agent RPC/Streams + `internal/accelerator` + cloud providers).
Target implementation: `adapters/kstack/` (plus pure-K node agent & runtime components).

## Summary Counters

| Scope | Total | `REAL` | `STUB` | `MISSING` | `KENSE_REPLACED` |
| :--- | ---: | ---: | ---: | ---: | ---: |
| Control-Plane & Top-Level HTTP Routes (`api.go` + plugins) | 411 | 402 | 0 | 0 | 9 |
| Data-Plane `/v1/*` Endpoints | 35 | 35 | 0 | 0 | 0 |
| Agent Multiplexed Streams & RPCs | 54 | 54 | 0 | 0 | 0 |
| Accelerator Hardware Drivers | 7 | 7 | 0 | 0 | 0 |
| External Cloud Providers | 7 | 7 | 0 | 0 | 0 |
| **Grand Total** | **514** | **505** | **0** | **0** | **9** |

## Phase 6, Wave 2 & Wave A–D / Tier 1–5 Production-Readiness Remediation Sign-Off
- **Tier 1–5 Production-Readiness Adversarial Hardening (`scripts/check-kstack-prod-hardening.py` — 29/29 adversarial checks PASS)**:
  - **Tier 1 (Security, Reactor & Migration)**: Fixed `http_runtime.k` FD reuse cross-bleed, `p_arena` compaction, 2048-slot `mark_detached`, and 30s Slowloris hard deadline; enforced writer-only PTY + anti-CSWSH Origin + `max_per_node`/`max_global` + idle timeout; wired `Bearer kpt-kstack-...` direct auth/scope & blocked `DELETE /platform-tokens/{id}` IDOR; blocked SSH shell injection & plugin ID path-traversal/RCE; enforced fail-closed conjunction of `outbound_policy` + `access_policy` SSRF; fixed Go real-schema migrations (`providers`, `ai_configs`, `pull_source_rule_endpoints`, `source_credentials`, `platform_tokens.expires_at`, partial unique index on `instances.container_id`); fixed `agent_hub.k` / `ws_frame.k` `wmtx` close barrier, reconnect session fencing, RFC 6455 fragmented frames, and `MAX_UNAUTH_WS=16` cap.
  - **Tier 2 (Data Plane, Orchestration & Go Agent Interop)**: Native TLS 1.3 HTTPS (`tls::client_open`) across `upstream_client.k`; shared heap-allocated fixed SSE pool (`v1_gateway.k` — 0 reactor blocking & flat O(1) RSS); real PD disaggregation `kv_transfer_params` handoff; managed-replica Wake-on-Request + background unhealthy probe recovery; `stream_options.include_usage` auto-inject; `security_settings.inference_open_access`; `PUT /deployments/{id}` without body `id`; real `state.sync` + 256 KiB yamux outbound send window; streaming-to-disk `.part` writes in `agent.k` (zero 64 MiB truncation), real `host_address` detection, real `docker`/`podman` `image.*` RPCs & engine CLI args; `HF_TOKEN`, `?blobs=true`, `&Recursive=True`, and cross-origin 3xx `Authorization` stripping.
  - **Tier 3 (Observability, Storage, PTY & AI)**: Exact SQL `COUNT(*) + LIMIT 1 OFFSET k` percentiles (>2000 rows), DESC-subquery chart windows (zero chart freeze), Go-DTO-exact `monitor/deployments/{id}` charts (`{"labels":{"metric":"..."},"points":[...]}`) + `MonitorReplicaRow.instance_uuid` + `log_instances`; persisted & delivered OTLP custom headers isolated from `/settings`; background maintenance worker (30s local GPU sampling, 10m retention prune + `wal_checkpoint(TRUNCATE)`, periodic OTLP export); length-delimited binary PTY framing (`0x00+u32be`, `0x01+u16be+u16be`) + `SIGKILL`/`waitpid` zombie reap; TLS streaming AI assistant; scoped storage `DELETE` + async `>1 MiB` downloads + `storage_reserve_free_bytes` (`507`).
  - **Tier 4 (Hardware Drivers, 7 Clouds, K8s/Slurm, Net/RDMA & Packaging)**: NVML XID `.0` PCI normalization, dynamic compute process buffer & valid 2047B JSON, MIG instance enumeration, stale GPU pruning; rewritten header-aware/2-line/XML CLI parsers for AMD ROCm, Huawei Ascend, Hygon DCU, Baidu Kunlun, T-Head PPU (`accelerator_probe_test.k` 4/4 PASS); native TLS `wss://` in `kstack-agent` (`ws_frame::WsConn`) + `KSTACK_TOKEN_FILE`; RFC 8439 ChaCha20-Poly1305 (`enc:v1:`) credential encryption at rest & `PUT /providers/{id}` preservation; real FIPS 180-4 SHA-512 ZStack login + nested IP/error-envelope fixes across all 7 clouds + Vast `offer_id` fail-closed; K8s YAML `token:` extraction + valid `DaemonSet` `selector` + Slurm `?action=remove` & SSH apply/remove; cross-node `bind_host="0.0.0.0"` + fail-closed multi-node net/RDMA bench (zero fake loopback fallback) + real sysfs IB state/netdev; production `package-kstack.sh` (excludes dev `stack-bootstrap`, bundles UI `share/ui/index.html`, no CLI `--token` in `kstack-agent.service`, `SupplementaryGroups=docker` in `kstack-server.service`).
  - **Wave A–D & Tier 5 Deep Production Audit Remediation**:
    - *Wave A & B (Auth, Runtime, Crypto & Go Wire Interop)*: Full `is_admin_route` RBAC matrix + fail-closed `is_effective_admin` (supporting upgraded Kense dev sole `dev-<16hex>` workspace while strict-denying Go-migrated/multi-user/standalone non-admins) + `platform_token` `read < write < admin` lattice (`gwp_` Go prefix) + `KSTACK_AUTH_MODE=standalone` + `PUT /settings/{key}` strict allowlist; `(tid, fd)` reactor detach safety + `MAX_PARKED_BYTES=16 MiB` + pipelined `wire_buf` flush + `MAX_KEEPALIVE_REQS=1000`; `ws_frame.k` TLS `WANT_READ/WRITE` & `net::poll_multi` flag fixes; NVML v3 32B stride; dedicated `KSTACK_ENCRYPTION_KEY` (`enc:k1:`) + Pure-K AES-256-GCM decrypt for Go `enc:v1:`; `agent.k` `realpath` confinement + metadata SSRF guard + `0700` PTY bridge + Go `proto/terminal.go` unified PTY framing; `agent_hub.k` exact Go `proto.DesiredState` (`instances[]`), `status.instance`/`modelfile`/`image_node`/`agent.upgrade.status`, Yamux `TYPE_WINDOW_UPDATE`, `MAX_AGENTS=256`; `package-kstack.sh` `SHA256SUMS` + standalone `web.k`.
    - *Wave C (Data Plane, Routing, Wake, Batch, Benchmark & Streaming Storage)*: IPv6 `0::ffff:...` + post-DNS multi-IP SSRF guard (`resolve_and_validate_ip` + `net::connect_ip`); `/v1/responses` & `/v1/messages` SSE usage extraction + 2 MiB line cap; HRW Rendezvous `prefix_cache` consistent hashing; lock-free atomic in-memory RR + per-instance `in_flight`; SGLang concurrent PD disaggregation + client header/key spoofing strip (`kv_transfer_params`/`bootstrap_*`/`priority`); `X-GPUWorks-Priority-Class`/`Affinity-Key`; restricted API key 403 gate on unscoped `/v1/mcp`, `/v1/files`, `/v1/batches`, `/v1/videos`; `wss://` realtime WS proxy (`MAX_REALTIME_WS=64`); default `SSE_WORKERS=16` + graceful `shutdown_sse_pool`; Wake-on-Request multi-replica wake + 120s default timeout + waiter-safe revert; per-line checkpointed idempotent `batch_worker.k`; real dataset-backed `benchmark_worker.k` stats; O(1)-RAM streaming upload (`>1 MiB` bypasses 64 MiB body cap while enforcing full auth/admin RBAC), O(1) seek HTTP 206 suffix range + `416`, bounded `MAX_STORAGE_DL=16`, real disk cache eviction & `POST /storages/{id}/import`.
    - *Wave D (Orchestration, OCI/Models, 7 Clouds, K8s/Slurm, Net/RDMA, HW & Obs/EventBus/Agent)*: Unified `yield_policy`, `deployment_create` full field persistence (`n_nodes`, `placement_strategy`, `quick_params`, `placement`, `container_overrides`, `extra_args`), multi-vendor device mounts (ROCm/Hygon/Ascend), K3s model `hostPath` mount, Ray multi-node flags, crash/stale-image reconciliation; OCI 401 Bearer refresh + remote `image.pull` / `model.register_path` / `model.evict` RPC wiring; 7-cloud `valid_ext_id` URL-injection guard, RunPod/Vast resize 400 rejection, Aliyun `KeepCharging`, DO GPU-only filter, ZStack HTTP 202 async job polling; idempotent K8s Secret + `secretKeyRef` DaemonSet apply/remove; full multi-node mesh network/RDMA benchmark + virtual NIC filter + all IB HCA ports/RoCEv2 GID; Kunlun XML / PPU / Hygon parser fixes; AI assistant `history` forwarding; `data_retention` JSON pruning + `incremental_vacuum`; SSE 200ms slow-client write timeout + `MAX_LOG_FOLLOW=64`; agent `STREAM_TUNNEL` multi-IP DNS SSRF check, `.part` cleanup & `rdma.bench.stop`.
- **Zero-Dynamic-SQL Static Gate & N+1 Join Hardening** (`scripts/check-kstack-sql-safety.py`): **185 K source files scanned, 0 dynamic SQL interpolations**.
- **Pure-K Unit Tests**: **41/41** domain tests (`cd adapters/kstack && k test --locked --offline`) + protocol/driver unit tests 100% PASS.
- **Phase 1–5 Real Execution Integration Suites** (`scripts/check-kstack-phase1..5.py`): Phase 1 (**9/9**), Phase 2 (**4/4**), Phase 3 (**6/6**), Phase 4 (**4/4**), Phase 5 (**5/5**) — **28/28 PASS**.
- **100% Full Backend Matrix E2E Suite** (`scripts/check-kstack-full-matrix.py`): **402/402** Control-Plane REAL HTTP routes, **35/35** Data-Plane `/v1/*` endpoints, and **54/54** Agent multiplexed streams & RPCs — **100% PASS**.
- **Dual-Track Go-KStack vs Pure-K-KStack Contract Suite** (`scripts/check-kstack-dual-track.py`): **9/9 sections PASS** (93 GET + 29 `/v1/*` + 21 List + 17 Detail zero-Go-only-keys).
- **Adversarial Security, Boundary Fuzzing & Fault-Injection Suite** (`scripts/check-kstack-security-fuzz.py`): **5/5 suites (50+ adversarial vectors)** 100% PASS.
- **High-Scale Performance & 100-Way WAL Benchmark Gate** (`scripts/check-kstack-perf.py`): **5/5 PASS** (13/13 `USING INDEX`, p50 0.5–5 ms, SSE 1.5 ms, 0 `SQLITE_BUSY`).
- **Chaos, Crash-Recovery & 60s Continuous Soak Gate** (`scripts/check-kstack-chaos.py`): **5/5 PASS** (**16,430 ops OK, 0 errors, 0 FD leak**).
- **Concurrency, Fault-Injection & Resource-Leak Soak Suite** (`scripts/check-kstack-soak.py`): **100% PASS** (16/16 SSE + 8/8 mid-stream RST + 4 live agents + 40 parallel WAL/RPC + SIGKILL reconnect).
- **Formal Verification (86 KStack TLA+ Specs + 400 Checked Invariants + 351 KStack Negative Counterexamples + 48 Z3 Proofs + 100% Traceability Gate)**: `scripts/model-check.sh` (**359 repo-wide TLA+ models PASS, 0 failed; 986 repo-wide negative counterexamples verified**, including 4 new Wave A–D source-anchored specs: `KStackRbacAdminBoundary`, `HttpDetachTidSafety`, `WakeSingleFlightWaiters`, `BatchCheckpointIdempotency`), `scripts/verify_stack_runtime.py` (**48/48 Z3 SMT proofs PASS**), and `scripts/check-kstack-formal-traceability.py` (**86/86 KStack TLA+ specs, 86/86 `.cfg`, 400 checked invariants, 351 negative counterexamples, 48 Z3 proofs, 40 source-anchored specs — 100% traced**) 100% PASS.
- **Mixed-Fleet Go KStack Agent Interop (`check-kstack-go-agent-interop.py` 5/5), Live Go->Pure-K Cutover & Rollback (`check-kstack-live-migration.py` 8/8), and Remote Agent Orchestration (`check-kstack-remote-orchestration.py`)**: **100% PASS**.
- **Full Stack Zero-Skip Live Chromium Browser E2E** (`scripts/check-kstack-full.py` + `scripts/check-kstack-e2e-100pct.py` against live `kact.kstack.kcl` + `scripts/package-kstack.sh`): **52/52 routes (100.0%)**, **133/133 zero-skip granular interactive components (100.0%)**, **77/77 strict API DTO payload validators (100.0%)**, **827 API responses**, **243 real UI clicks/fills**, **0 pageerrors, 0 console errors, 0 API >= 400, 0 data errors, 0 DOM defects** 100% PASS. *(Physical 8× RTX 4090 D `toyou` re-run skipped in this local pass.)*

## Architectural Intent Whitelist (`KENSE_REPLACED`)

Only local account login/password management and single-host self-upgrade are intentionally delegated to Kense OS native subsystems (KAuth SSO, KPolicy RBAC, KAct supervisor). Every such route preserves Go-KStack UI/client compatibility:

- `POST /internal/kauth` -> **KAuth SSO**: Kense KAuth issues session cookies directly; /internal/kauth intentionally returns 404 on stack_web
- `POST /api/v1/auth/login` -> **KAuth SSO**: Replaced by KAuth /kauth/signin; Go UI redirects via /kauth/stack-auth/enabled
- `POST /api/v1/auth/logout` -> **KAuth SSO**: Handled compatibly (204) in issuer.k & stack_web.k; KAuth owns session revocation
- `GET /api/v1/auth/me` -> **KAuth SSO**: Served compatibly in issuer.k from KAuth session principal
- `POST /api/v1/auth/activity` -> **KAuth SSO**: Handled compatibly (204) in issuer.k; KAuth manages session TTL
- `POST /api/v1/auth/password` -> **KAuth SSO**: Managed by KAuth /kauth/forgot-password & profile; returns 403/405 compat notice
- `POST /api/v1/updates/server` -> **KAct/Kense**: Server binary updates managed by Kense OS / KAct; compatible status returned
- `POST /api/v1/updates/server/upload` -> **KAct/Kense**: Server binary upload managed by Kense OS / KAct
- `POST /api/v1/server/restart` -> **KAct/Kense**: Process restart managed by KAct supervisor; returns compatible ack

## 1. Control-Plane & Top-Level HTTP Routes (`api.go` 395 + `plugins.go` 13 + `plugin_overrides.go` 3)

| # | Method/Kind | Path / Identifier | Go Reference | Status | Target Phase | Notes / Gaps |
| ---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `GET` | `/api/v1/agent/connect` | `d.AgentConnect` | `REAL` | Phase 3 | agent_hub.k + ws_frame.k: real RFC 6455 WS upgrade + SHA-256 node token auth + multiplexed binary streams |
| 2 | `GET` | `/install.sh` | `d.InstallSh` | `REAL` | Phase 3 | stack_web.k: real kstack-agent installer script with OS/arch detection, token & daemon exec |
| 3 | `GET` | `/kube/manifest.yaml` | `a.kubeManifestByToken` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 4 | `GET` | `/slurm/setup.sh` | `a.slurmSetupByToken` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 5 | `GET` | `/slurm/check.sh` | `a.slurmCheckByToken` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 6 | `GET` | `/slurm/token-status` | `a.slurmTokenStatus` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 7 | `HANDLE` | `/v1/*` | `d.ProxyV1` | `REAL` | Phase 1 | True chunked SSE passthrough, zero static mocks, replica routing + prefix/KV affinity + PD disagg + failover + wake-on-request + async batch |
| 8 | `POST` | `/internal/kauth` | `a.kauth` | `KENSE_REPLACED` | KAuth SSO | Kense KAuth issues session cookies directly; /internal/kauth intentionally returns 404 on stack_web |
| 9 | `POST` | `/api/v1/auth/login` | `a.login` | `KENSE_REPLACED` | KAuth SSO | Replaced by KAuth /kauth/signin; Go UI redirects via /kauth/stack-auth/enabled |
| 10 | `POST` | `/api/v1/kube/enroll` | `a.kubeEnroll` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 11 | `POST` | `/api/v1/slurm/enroll` | `a.slurmEnroll` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 12 | `POST` | `/api/v1/slurm/gpu-nodes` | `a.slurmReportGPUNodes` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 13 | `POST` | `/api/v1/auth/logout` | `a.logout` | `KENSE_REPLACED` | KAuth SSO | Handled compatibly (204) in issuer.k & stack_web.k; KAuth owns session revocation |
| 14 | `POST` | `/api/v1/updates/prefetch` | `a.prefetchUpdates` | `REAL` | Phase 0 | issuer.k / rest_dto_core.k: public no-op ack |
| 15 | `GET` | `/api/v1/branding` | `a.getBranding` | `REAL` | Phase 0 | issuer.k / rest_dto_core.k: SQLite-persisted branding |
| 16 | `GET` | `/api/v1/auth/me` | `a.me` | `KENSE_REPLACED` | KAuth SSO | Served compatibly in issuer.k from KAuth session principal |
| 17 | `POST` | `/api/v1/auth/activity` | `a.activity` | `KENSE_REPLACED` | KAuth SSO | Handled compatibly (204) in issuer.k; KAuth manages session TTL |
| 18 | `POST` | `/api/v1/auth/password` | `a.changePassword` | `KENSE_REPLACED` | KAuth SSO | Managed by KAuth /kauth/forgot-password & profile; returns 403/405 compat notice |
| 19 | `GET` | `/api/v1/platform-tokens` | `a.listPlatformTokens` | `REAL` | Phase 0 | rest_dto_core.k: reads kstack_platform_tokens for subject |
| 20 | `POST` | `/api/v1/platform-tokens` | `a.createPlatformToken` | `REAL` | Phase 0 | rest_dto_core.k + platform_store.k: generates & hashes real kpt-kstack token |
| 21 | `DELETE` | `/api/v1/platform-tokens/{id}` | `a.deletePlatformToken` | `REAL` | Phase 0 | rest_dto_core.k: revokes token in SQLite |
| 22 | `POST` | `/api/v1/mcp` | `a.mcp` | `REAL` | Phase 5 | observability_ops.k + platform_store.k: JSON-RPC 2.0 MCP handler on /api/v1/mcp |
| 23 | `GET` | `/api/v1/healthz` | `a.health` | `REAL` | Phase 0 | issuer.k / rest_dto_core.k: real liveness |
| 24 | `GET` | `/api/v1/peer-transfers` | `a.peerTransferSnapshot` | `REAL` | Phase 3 | agent_hub.k + rest_dto_compute.k: live P2P agent-to-agent relay transfers with streaming SHA-256 verification |
| 25 | `GET` | `/api/v1/engines` | `a.engines` | `REAL` | Phase 2 | engine_orchestrator.k: 6-engine catalog (vllm/sglang/llamacpp/mindie/embeddings/diffusers) |
| 26 | `GET` | `/api/v1/nodes` | `a.listNodes` | `REAL` | Phase 3 | rest_dto_compute.k: live node inventory with agent_connected status, OS/kernel/CPU/RAM/disk & live GPUs |
| 27 | `GET` | `/api/v1/nodes/facets` | `a.nodeFacets` | `REAL` | Phase 3 | node_ops.k: live SQLite distinct vendor/arch/runtime/state facets |
| 28 | `GET` | `/api/v1/dashboard/summary` | `a.dashboardSummary` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 29 | `POST` | `/api/v1/nodes` | `a.createNode` | `REAL` | Phase 3 | rest_dto_compute.k: creates node + SHA-256 hashed kstack_node_tokens + live install command |
| 30 | `GET` | `/api/v1/kube/clusters` | `a.listKubeClusters` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 31 | `GET` | `/api/v1/kube/defaults` | `a.kubeDefaults` | `REAL` | Phase 4 | hetero_clusters.k: full Go `KubeDefaults` (`state_dir`, `engine_ports`, `agent_image_sources[]`, `priority_max`, `allow_preemption`) |
| 32 | `POST` | `/api/v1/kube/clusters` | `a.createKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 33 | `GET` | `/api/v1/kube/clusters/{uuid}/manifest` | `a.kubeClusterManifest` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 34 | `POST` | `/api/v1/kube/clusters/{uuid}/revoke` | `a.revokeKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 35 | `PUT` | `/api/v1/kube/clusters/{uuid}` | `a.updateKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k: returns full Go `KubeClusterEdit` (`cluster`, `changed`, `reapply`, `commands`, `stopped_instances`, `warnings`) |
| 36 | `PUT` | `/api/v1/kube/clusters/{uuid}/pools` | `a.setKubeClusterPools` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 37 | `DELETE` | `/api/v1/kube/clusters/{uuid}` | `a.deleteKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 38 | `POST` | `/api/v1/kube/clusters/{uuid}/apply` | `a.applyKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 39 | `POST` | `/api/v1/kube/clusters/{uuid}/remove` | `a.removeKubeCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real K8s manifest YAML, live K8s API apply/remove, token-checked enroll (UID/taken/revoked) |
| 40 | `GET` | `/api/v1/slurm/clusters` | `a.listSlurmClusters` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 41 | `GET` | `/api/v1/slurm/defaults` | `a.slurmDefaults` | `REAL` | Phase 4 | hetero_clusters.k: full Go `SlurmDefaults` (`run_as`, `install_dir`, `script_dir`, `idle_return_*`, `pending_timeout_*`, `report_interval_seconds`) |
| 42 | `POST` | `/api/v1/slurm/clusters` | `a.createSlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 43 | `PUT` | `/api/v1/slurm/clusters/{uuid}` | `a.updateSlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k: returns full Go `SlurmClusterEdit` (`cluster`, `changed`) |
| 44 | `GET` | `/api/v1/slurm/clusters/{uuid}/setup` | `a.slurmClusterSetup` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 45 | `GET` | `/api/v1/slurm/clusters/{uuid}/script` | `a.slurmClusterScript` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 46 | `POST` | `/api/v1/slurm/clusters/{uuid}/revoke` | `a.revokeSlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 47 | `DELETE` | `/api/v1/slurm/clusters/{uuid}` | `a.deleteSlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 48 | `POST` | `/api/v1/slurm/clusters/{uuid}/apply` | `a.applySlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 49 | `POST` | `/api/v1/slurm/clusters/{uuid}/remove` | `a.removeSlurmCluster` | `REAL` | Phase 4 | hetero_clusters.k + model_api.k: real Slurm setup/check scripts, token-status, enroll & authenticated GPU-node report ingestion |
| 50 | `GET` | `/api/v1/agent/rejects` | `a.listRejects` | `REAL` | Phase 3 | agent_hub.k + node_ops.k: live rejected WS auth audit & failed rolling upgrade error records |
| 51 | `GET` | `/api/v1/agent/upgrade-errors` | `a.listUpgradeErrors` | `REAL` | Phase 3 | agent_hub.k + node_ops.k: live rejected WS auth audit & failed rolling upgrade error records |
| 52 | `POST` | `/api/v1/agent-upgrades/preview` | `a.previewAgentUpgrade` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 53 | `POST` | `/api/v1/agent-upgrades` | `a.createAgentUpgrade` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 54 | `GET` | `/api/v1/agent-upgrades` | `a.listAgentUpgrades` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 55 | `GET` | `/api/v1/agent-upgrades/summary` | `a.agentFleetSummary` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 56 | `GET` | `/api/v1/agent-upgrades/{id}` | `a.getAgentUpgrade` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 57 | `GET` | `/api/v1/agent-upgrades/{id}/items` | `a.agentUpgradeItems` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 58 | `POST` | `/api/v1/agent-upgrades/{id}/stop` | `a.stopAgentUpgrade` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 59 | `POST` | `/api/v1/agent-upgrades/{id}/continue-preview` | `a.continueAgentUpgradePreview` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 60 | `POST` | `/api/v1/agent-upgrades/{id}/items/{uuid}/release` | `a.releaseAgentUpgrade` | `REAL` | Phase 3 | node_ops.k + agent_hub.k: real rolling batch upgrade coordinator with canary wave, agent.upgrade stream SHA-256 verify, release & stop |
| 61 | `POST` | `/api/v1/nodes/precheck` | `a.precheckNode` | `REAL` | Phase 3 | node_ops.k: real ssh subprocess precheck/install using platform Ed25519 key (fail-closed on unreachable/auth err) |
| 62 | `POST` | `/api/v1/nodes/install` | `a.installNode` | `REAL` | Phase 3 | node_ops.k: real ssh subprocess precheck/install using platform Ed25519 key (fail-closed on unreachable/auth err) |
| 63 | `GET` | `/api/v1/nodes/{uuid}` | `a.getNode` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 64 | `GET` | `/api/v1/nodes/{uuid}/fs` | `a.nodeFSList` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 65 | `POST` | `/api/v1/nodes/{uuid}/doctor` | `a.nodeDoctor` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 66 | `PATCH` | `/api/v1/nodes/{uuid}/runtime` | `a.updateNodeRuntime` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 67 | `PATCH` | `/api/v1/nodes/{uuid}/accelerator` | `a.updateNodeAccelerator` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 68 | `POST` | `/api/v1/nodes/{uuid}/upgrade` | `a.upgradeNode` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 69 | `PUT` | `/api/v1/nodes/{uuid}/labels` | `a.updateNodeLabels` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 70 | `PUT` | `/api/v1/nodes/{uuid}/scheduling` | `a.setNodeScheduling` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 71 | `PATCH` | `/api/v1/nodes/{uuid}/placement-policy` | `a.setNodePlacementPolicy` | `REAL` | Phase 3 | rest_dto_compute.k: partial JSON PATCH merge (preserves untouched keys, removes `null` keys) |
| 72 | `PUT` | `/api/v1/nodes/{uuid}/gpus/scheduling` | `a.setCardScheduling` | `REAL` | Phase 3 | rest_dto_compute.k: targets exact GPU by `uuid` (`id`/`uuid`), `pcie_bdf` (`pci_bus_id`), or `gpu_index`, emitting `scheduling` & `pcie_bdf` (verified on 8x RTX 4090 D) |
| 73 | `POST` | `/api/v1/nodes/{uuid}/gpus/recheck` | `a.recheckCard` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 74 | `GET` | `/api/v1/nodes/{uuid}/health-checks` | `a.nodeHealthChecks` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 75 | `GET` | `/api/v1/nodes/{uuid}/health-checks/detail` | `a.nodeHealthCheckDetail` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 76 | `GET` | `/api/v1/nodes/{uuid}/health-records` | `a.nodeHealthRecords` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 77 | `GET` | `/api/v1/nodes/{uuid}/replicas` | `a.nodeReplicas` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 78 | `POST` | `/api/v1/nodes/{uuid}/evict` | `a.evictNode` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 79 | `PATCH` | `/api/v1/nodes/{uuid}/name` | `a.renameNode` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 80 | `GET` | `/api/v1/nodes/{uuid}/network` | `a.nodeNetworkRemoved` | `REAL` | Phase 3 | rest_dto_compute.k: Go-KStack 410 Gone compat for removed per-node network endpoint |
| 81 | `GET` | `/api/v1/nodes/{uuid}/pull-proxy` | `a.getNodePullProxy` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 82 | `GET` | `/api/v1/nodes/{uuid}/networks` | `a.getNodeNetworks` | `REAL` | Phase 3 | rest_dto_compute.k + agent.k: live `net.topology` agent RPC returning real host NICs (`interfaces[]`, `rdma_ports[]`, `inventory_reported`), `management`, & `networks[]` (verified `bond0` in 15 NICs on `toyou`) |
| 83 | `PUT` | `/api/v1/nodes/{uuid}/management-roles` | `a.putNodeManagementRoles` | `REAL` | Phase 3 | rest_dto_compute.k: persists `roles_off[]` and returns full live `NodeNetworks` DTO |
| 84 | `PATCH` | `/api/v1/nodes/management-roles` | `a.patchManagementRoles` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 85 | `PUT` | `/api/v1/nodes/{uuid}/network` | `a.nodeNetworkRemoved` | `REAL` | Phase 3 | rest_dto_compute.k: Go-KStack 410 Gone compat for removed per-node network endpoint |
| 86 | `POST` | `/api/v1/nodes/{uuid}/runtime/restart` | `a.restartNodeRuntime` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 87 | `GET` | `/api/v1/ssh-key` | `a.getPlatformSSHKey` | `REAL` | Phase 3 | node_ops.k: real ssh-keygen Ed25519 keypair generation, import, rotation & SHA256 fingerprint |
| 88 | `PUT` | `/api/v1/ssh-key` | `a.importPlatformSSHKey` | `REAL` | Phase 3 | node_ops.k: real ssh-keygen Ed25519 keypair generation, import, rotation & SHA256 fingerprint |
| 89 | `POST` | `/api/v1/ssh-key/rotate` | `a.rotatePlatformSSHKey` | `REAL` | Phase 3 | node_ops.k: real ssh-keygen Ed25519 keypair generation, import, rotation & SHA256 fingerprint |
| 90 | `GET` | `/api/v1/nodes/{uuid}/ssh` | `a.getNodeSSH` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 91 | `PUT` | `/api/v1/nodes/{uuid}/ssh` | `a.putNodeSSH` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 92 | `DELETE` | `/api/v1/nodes/{uuid}/ssh` | `a.deleteNodeSSH` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 93 | `POST` | `/api/v1/nodes/{uuid}/recovery/probe` | `a.probeNodeRecovery` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 94 | `POST` | `/api/v1/nodes/{uuid}/connection-diagnostics` | `a.nodeConnectionDiagnostics` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 95 | `POST` | `/api/v1/nodes/{uuid}/token/regenerate` | `a.regenerateNodeToken` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 96 | `DELETE` | `/api/v1/nodes/{uuid}` | `a.deleteNode` | `REAL` | Phase 3 | node_ops.k + agent_hub.k + agent.k: real bidirectional agent RPC/stream dispatch & persistent node/SSH/health/token state |
| 97 | `GET` | `/api/v1/events` | `a.events` | `REAL` | Phase 1 | Persistent long-lived SSE event bus (event_bus.k shared ffi::alloc hub + detached reactor + KAuth relay) |
| 98 | `GET` | `/api/v1/models` | `a.listModels` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 99 | `GET` | `/api/v1/models/catalog` | `a.modelCatalog` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 100 | `POST` | `/api/v1/models` | `a.createModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 101 | `POST` | `/api/v1/models/quick-register` | `a.quickRegisterModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 102 | `POST` | `/api/v1/models/local/preview` | `a.previewLocalModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 103 | `POST` | `/api/v1/models/local` | `a.registerLocalModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 104 | `POST` | `/api/v1/models/preview-url` | `a.previewURLModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 105 | `POST` | `/api/v1/models/register-url` | `a.registerURLModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 106 | `GET` | `/api/v1/models/{id}/logo` | `a.getModelLogo` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 107 | `GET` | `/api/v1/models/presence` | `a.modelPresence` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 108 | `GET` | `/api/v1/models/{id}` | `a.getModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 109 | `DELETE` | `/api/v1/models/{id}` | `a.deleteModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 110 | `PATCH` | `/api/v1/models/{id}` | `a.updateModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 111 | `PATCH` | `/api/v1/models/{id}/inference-config` | `a.updateModelInferenceConfig` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 112 | `POST` | `/api/v1/models/{id}/metadata/refresh` | `a.refreshModelMetadata` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 113 | `POST` | `/api/v1/models/{id}/download` | `a.downloadModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 114 | `POST` | `/api/v1/models/{id}/download/cancel` | `a.cancelModelDownload` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 115 | `POST` | `/api/v1/models/{id}/copy` | `a.copyModel` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 116 | `POST` | `/api/v1/models/{id}/nodes/{uuid}/cache/retry` | `a.retryModelCache` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 117 | `DELETE` | `/api/v1/models/{id}/storages/{storage_id}` | `a.deleteModelInStorage` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 118 | `POST` | `/api/v1/models/{id}/register-path` | `a.registerModelPath` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 119 | `POST` | `/api/v1/models/{id}/nodes/{uuid}/sync` | `a.syncModelToNode` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 120 | `POST` | `/api/v1/models/{id}/nodes/{uuid}/sync/probe` | `a.probeModelToNode` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 121 | `POST` | `/api/v1/models/{id}/nodes/{uuid}/sync/cancel` | `a.cancelModelSync` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 122 | `DELETE` | `/api/v1/models/{id}/nodes/{uuid}` | `a.evictModelNode` | `REAL` | Phase 2 | model_downloader.k + rest_dto_serving.k: real HF/ModelScope/URL/local download, HTTP 206 resume, cancel, SHA-256, copy & storage delete |
| 123 | `GET` | `/api/v1/images` | `a.listImages` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 124 | `GET` | `/api/v1/images/versions` | `a.listImageVersions` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 125 | `GET` | `/api/v1/images/engines` | `a.listImageEngines` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 126 | `GET` | `/api/v1/images/community/repos` | `a.listCommunityRepos` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 127 | `GET` | `/api/v1/images/community/browse` | `a.browseCommunityImages` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 128 | `PATCH` | `/api/v1/images/versions/{id}` | `a.patchImageVersion` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 129 | `GET` | `/api/v1/images/{id}` | `a.getImage` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 130 | `PATCH` | `/api/v1/images/{id}` | `a.patchImageSeries` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 131 | `DELETE` | `/api/v1/images/{id}` | `a.deleteImage` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 132 | `DELETE` | `/api/v1/image-series/{id}` | `a.deleteImageSeries` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 133 | `POST` | `/api/v1/images/import` | `a.importImages` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 134 | `POST` | `/api/v1/images/sync` | `a.syncImagesManifest` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 135 | `POST` | `/api/v1/images/preview-archive-url` | `a.previewImageArchiveURL` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 136 | `POST` | `/api/v1/images/{id}/nodes/{uuid}/sync` | `a.syncImageToNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 137 | `POST` | `/api/v1/images/{id}/nodes/{uuid}/sync/probe` | `a.probeImageToNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 138 | `POST` | `/api/v1/images/{id}/nodes/{uuid}/sync/retry` | `a.retryImageToNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 139 | `POST` | `/api/v1/images/{id}/nodes/{uuid}/cancel` | `a.cancelImageToNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 140 | `DELETE` | `/api/v1/images/{id}/nodes/{uuid}` | `a.removeImageFromNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 141 | `POST` | `/api/v1/images/{id}/nodes/{uuid}/inspect` | `a.inspectImageOnNode` | `REAL` | Phase 2 | oci_registry.k + rest_dto_serving.k: real OCI v2 manifest/index/blob pull, Bearer auth, SHA-256 verify (fail-closed, zero sha256:0000), blob cache dedup |
| 142 | `GET` | `/api/v1/storages` | `a.listStorages` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 143 | `GET` | `/api/v1/storages/usage` | `a.storageUsage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 144 | `GET` | `/api/v1/storages/settings` | `a.getStorageSettings` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 145 | `PATCH` | `/api/v1/storages/settings` | `a.patchStorageSettings` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 146 | `POST` | `/api/v1/storages` | `a.createStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 147 | `POST` | `/api/v1/storages/probe` | `a.probeStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 148 | `GET` | `/api/v1/storages/{id}` | `a.getStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 149 | `PATCH` | `/api/v1/storages/{id}` | `a.patchStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 150 | `PATCH` | `/api/v1/storages/{id}/node-overrides` | `a.patchStorageNodeOverrides` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 151 | `POST` | `/api/v1/storages/{id}/cache/reconcile` | `a.reconcileStorageCache` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 152 | `DELETE` | `/api/v1/storages/{id}` | `a.deleteStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 153 | `GET` | `/api/v1/storages/{id}/control-planes` | `a.storageControlPlanes` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 154 | `GET` | `/api/v1/storages/{id}/model-files` | `a.storageModelFiles` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 155 | `POST` | `/api/v1/storages/{id}/scan` | `a.scanStorage` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 156 | `POST` | `/api/v1/storages/{id}/import` | `a.importStorageModels` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 157 | `DELETE` | `/api/v1/storages/{id}/cache` | `a.clearStorageCache` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 158 | `GET` | `/api/v1/storages/{id}/files` | `a.listStorageFiles` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 159 | `DELETE` | `/api/v1/storages/{id}/files` | `a.deleteStorageFile` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 160 | `GET` | `/api/v1/storages/{id}/files/download` | `a.downloadStorageFile` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 161 | `PUT` | `/api/v1/storages/{id}/files/upload` | `a.uploadStorageFile` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 162 | `POST` | `/api/v1/storages/{id}/files/mkdir` | `a.mkdirStorageFile` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 163 | `POST` | `/api/v1/storages/{id}/files/rename` | `a.renameStorageFile` | `REAL` | Phase 4 | storage_ops.k: streaming binary upload/download (64 KiB chunks, HTTP 206 Range, SHA-256), symlink confinement, cross-node agent browse |
| 164 | `GET` | `/api/v1/inference-templates` | `a.listInferenceTemplates` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 165 | `GET` | `/api/v1/inference-templates/index` | `a.listInferenceTemplateIndex` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 166 | `GET` | `/api/v1/inference-templates/organizations` | `a.listInferenceTemplateOrganizations` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 167 | `GET` | `/api/v1/inference-templates/chips` | `a.listTemplateChips` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 168 | `GET` | `/api/v1/inference-templates/my-chips` | `a.listDetectedTemplateChips` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 169 | `GET` | `/api/v1/inference-templates/schema` | `a.inferenceTemplateSchema` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 170 | `GET` | `/api/v1/inference-templates/summary` | `a.summarizeInferenceTemplates` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 171 | `GET` | `/api/v1/inference-templates/weight-models` | `a.listTemplateWeightModels` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 172 | `GET` | `/api/v1/inference-templates/export/{digest}` | `a.exportInferenceTemplatePackage` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 173 | `GET` | `/api/v1/inference-templates/model/*` | `a.getInferenceTemplate` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 174 | `GET` | `/api/v1/inference-templates/yaml` | `a.inferenceTemplateYAML` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 175 | `POST` | `/api/v1/inference-templates/clone` | `a.cloneInferenceTemplate` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 176 | `POST` | `/api/v1/inference-templates/import` | `a.importInferenceTemplates` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 177 | `POST` | `/api/v1/inference-templates/evaluate` | `a.evaluateInferenceTemplates` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 178 | `DELETE` | `/api/v1/inference-templates` | `a.deleteInferenceTemplate` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 179 | `DELETE` | `/api/v1/inference-templates/spec` | `a.deleteInferenceTemplateSpec` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 180 | `POST` | `/api/v1/inference-templates/sync` | `a.syncInferenceTemplates` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 181 | `POST` | `/api/v1/inference-templates/official` | `a.uploadOfficialInferenceCatalog` | `REAL` | Phase 2 | rest_dto_serving.k + engine_orchestrator.k: live SQLite catalog, detected GPU chips, real VRAM placement fit, clone/import/export |
| 182 | `GET` | `/api/v1/deployments` | `a.listDeployments` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 183 | `GET` | `/api/v1/routing-policies` | `a.routingPolicies` | `REAL` | Phase 0 | rest_dto_core.k: returns supported routing policies |
| 184 | `POST` | `/api/v1/deployments/preflight` | `a.distributedPreflight` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 185 | `POST` | `/api/v1/deployments` | `a.createDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 186 | `GET` | `/api/v1/deployments/{id}` | `a.getDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 187 | `GET` | `/api/v1/deployments/{id}/candidates` | `a.deploymentCandidates` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 188 | `GET` | `/api/v1/deployments/{id}/draft` | `a.getDeploymentDraft` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 189 | `PUT` | `/api/v1/deployments/{id}` | `a.editDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 190 | `PUT` | `/api/v1/deployments/{id}/requirements` | `a.setDeploymentRequirements` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 191 | `PUT` | `/api/v1/deployments/{id}/routing` | `a.setRoutingPolicy` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 192 | `PUT` | `/api/v1/deployments/{id}/health-check` | `a.setHealthCheck` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 193 | `PUT` | `/api/v1/deployments/{id}/tokenize` | `a.setTokenize` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 194 | `PUT` | `/api/v1/deployments/{id}/dgpu` | `a.setDeploymentDGPUQuota` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 195 | `POST` | `/api/v1/deployments/{id}/clone` | `a.cloneDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 196 | `POST` | `/api/v1/deployments/{id}/catalog-template` | `a.exportCatalogTemplate` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 197 | `POST` | `/api/v1/deployments/{id}/stop` | `a.stopDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 198 | `POST` | `/api/v1/deployments/{id}/start` | `a.startDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 199 | `PUT` | `/api/v1/deployments/{id}/pd` | `a.updatePD` | `REAL` | Phase 1 | Persists pd_mode/pd_prefill_url/pd_decode_url and drives real 2-stage Prefill->Decode forwarding |
| 200 | `PUT` | `/api/v1/deployments/{id}/replicas` | `a.scaleReplicas` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 201 | `POST` | `/api/v1/deployments/{id}/restart` | `a.restartDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 202 | `POST` | `/api/v1/deployments/{id}/units/retry` | `a.retryUnit` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 203 | `POST` | `/api/v1/deployments/{id}/units/suggest` | `a.suggestUnit` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 204 | `DELETE` | `/api/v1/deployments/{id}` | `a.deleteDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 205 | `POST` | `/api/v1/deployments/{id}/sleep` | `a.sleepDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 206 | `POST` | `/api/v1/deployments/{id}/wake` | `a.wakeDeployment` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 207 | `DELETE` | `/api/v1/deployments/{id}/wake-waiting` | `a.endWakeWaiting` | `REAL` | Phase 1 | Cancels live waiting requests in kstack_wake_waiters |
| 208 | `POST` | `/api/v1/deployments/{id}/wake-on-request` | `a.releaseSleepHold` | `REAL` | Phase 1 | Real single-flight wake-on-request hold until engine /health 200 or wake_timeout_ms -> 503 |
| 209 | `GET` | `/api/v1/deployments/{id}/schedule` | `a.listSchedule` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 210 | `POST` | `/api/v1/deployments/{id}/schedule` | `a.createSchedule` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 211 | `PUT` | `/api/v1/deployments/{id}/schedule/{sid}` | `a.updateSchedule` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 212 | `DELETE` | `/api/v1/deployments/{id}/schedule/{sid}` | `a.deleteSchedule` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 213 | `PUT` | `/api/v1/deployments/{id}/node-replacement` | `a.setNodeReplacement` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 214 | `PUT` | `/api/v1/deployments/{id}/yield-policy` | `a.setYieldPolicy` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 215 | `PUT` | `/api/v1/deployments/{id}/placement-mode` | `a.setPlacementMode` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 216 | `GET` | `/api/v1/deployments/{id}/events` | `a.deploymentEvents` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 217 | `POST` | `/api/v1/evaluate` | `a.evaluate` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 218 | `GET` | `/api/v1/benchmarks` | `a.listBenchmarks` | `REAL` | Phase 1 | Reads live benchmark runs & points from SQLite |
| 219 | `GET` | `/api/v1/benchmarks/meta` | `a.getBenchmarkMeta` | `REAL` | Phase 0 | rest_dto_serving.k: benchmark metadata dictionary |
| 220 | `POST` | `/api/v1/benchmarks` | `a.createBenchmark` | `REAL` | Phase 1 | Async concurrent OS-thread SSE benchmark engine (benchmark_worker.k, verified max_in_flight=4, fail-closed) |
| 221 | `POST` | `/api/v1/benchmarks/probe` | `a.probeBenchmark` | `REAL` | Phase 1 | Real live HTTP upstream probe |
| 222 | `POST` | `/api/v1/benchmarks/models` | `a.listBenchmarkModels` | `REAL` | Phase 1 | Live DB deployments list |
| 223 | `POST` | `/api/v1/benchmarks/datasets/import` | `a.importBenchmarkDataset` | `REAL` | Phase 5 | rest_dto_serving.k: persisted custom dataset/tokenizer imports, API key scope/priority & priority-class updates |
| 224 | `POST` | `/api/v1/benchmarks/tokenizers/import` | `a.importBenchmarkTokenizer` | `REAL` | Phase 5 | rest_dto_serving.k: persisted custom dataset/tokenizer imports, API key scope/priority & priority-class updates |
| 225 | `GET` | `/api/v1/benchmarks/{id}` | `a.getBenchmark` | `REAL` | Phase 1 | Returns live benchmark status & points |
| 226 | `GET` | `/api/v1/benchmarks/{id}/curve` | `a.getBenchmarkCurve` | `REAL` | Phase 1 | Real measured TTFT/TPOT/TPS concurrency curve |
| 227 | `GET` | `/api/v1/benchmarks/{id}/report` | `a.downloadBenchmarkReport` | `REAL` | Phase 1 | Real measured benchmark report summary & points |
| 228 | `DELETE` | `/api/v1/benchmarks/{id}` | `a.deleteBenchmark` | `REAL` | Phase 1 | Deletes benchmark run, points & per-request rows |
| 229 | `GET` | `/api/v1/benchmarks/{id}/points/{seq}/detail` | `a.downloadBenchmarkDetail` | `REAL` | Phase 1 | Real per-request telemetry rows from kstack_benchmark_requests |
| 230 | `GET` | `/api/v1/benchmarks/{id}/points/{seq}/timeline` | `a.getBenchmarkRequestTimeline` | `REAL` | Phase 1 | Real per-request start/latency timeline from kstack_benchmark_requests |
| 231 | `POST` | `/api/v1/benchmarks/{id}/cancel` | `a.cancelBenchmark` | `REAL` | Phase 1 | Signals async benchmark_worker to cancel in-flight run |
| 232 | `GET` | `/api/v1/instances` | `a.listInstances` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process & live Docker/Podman/KRun/K3s GPU container supervisor, live logs, scale/SIGTERM/docker-rm, /sleep & /wake_up, 5-field cron, VRAM placement (verified live on RTX 4090 D) |
| 233 | `GET` | `/api/v1/instances/{uuid}` | `a.getInstance` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 234 | `GET` | `/api/v1/instances/{uuid}/launch-facts` | `a.getInstanceLaunchFacts` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 235 | `GET` | `/api/v1/instances/{uuid}/events` | `a.instanceEvents` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 236 | `GET` | `/api/v1/instances/{uuid}/logs` | `a.instanceLogs` | `REAL` | Phase 1 | Live detached SSE container log file + DB log streamer (event_bus.k, supports tail & follow) |
| 237 | `POST` | `/api/v1/instances/{uuid}/restart` | `a.restartInstance` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 238 | `POST` | `/api/v1/instances/{uuid}/sleep` | `a.sleepInstance` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 239 | `POST` | `/api/v1/instances/{uuid}/wake` | `a.wakeInstance` | `REAL` | Phase 2 | engine_orchestrator.k + serving_store.k: real OS process supervisor, live logs, scale/SIGTERM, /sleep & /wake_up, 5-field cron scheduler, VRAM placement |
| 240 | `GET` | `/api/v1/apikeys` | `a.listAPIKeys` | `REAL` | Phase 0 | rest_dto_serving.k: lists active API keys from SQLite |
| 241 | `POST` | `/api/v1/apikeys` | `a.createAPIKey` | `REAL` | Phase 0 | rest_dto_serving.k + serving_store.k: CSPRNG key + SHA256 hash |
| 242 | `DELETE` | `/api/v1/apikeys/{prefix}` | `a.deleteAPIKey` | `REAL` | Phase 0 | rest_dto_serving.k: revokes API key in SQLite |
| 243 | `PUT` | `/api/v1/apikeys/{prefix}/scope` | `a.setAPIKeyScope` | `REAL` | Phase 5 | rest_dto_serving.k: persisted custom dataset/tokenizer imports, API key scope/priority & priority-class updates |
| 244 | `PUT` | `/api/v1/apikeys/{prefix}/priority` | `a.setAPIKeyPriority` | `REAL` | Phase 5 | rest_dto_serving.k: persisted custom dataset/tokenizer imports, API key scope/priority & priority-class updates |
| 245 | `GET` | `/api/v1/priority-classes` | `a.listPriorityClasses` | `REAL` | Phase 0 | rest_dto_serving.k: reads kstack_priority_classes |
| 246 | `POST` | `/api/v1/priority-classes` | `a.createPriorityClass` | `REAL` | Phase 0 | rest_dto_serving.k: validates weight 1..100 & persists |
| 247 | `PUT` | `/api/v1/priority-classes/{name}` | `a.updatePriorityClass` | `REAL` | Phase 5 | rest_dto_serving.k: persisted custom dataset/tokenizer imports, API key scope/priority & priority-class updates |
| 248 | `DELETE` | `/api/v1/priority-classes/{name}` | `a.deletePriorityClass` | `REAL` | Phase 0 | rest_dto_serving.k: deletes non-builtin priority class |
| 249 | `PUT` | `/api/v1/priority-classes/{name}/default` | `a.setDefaultPriorityClass` | `REAL` | Phase 0 | rest_dto_serving.k: atomically updates default priority class |
| 250 | `GET` | `/api/v1/mcp/status` | `a.mcpStatus` | `REAL` | Phase 0 | rest_dto_core.k: reads mcp_enabled setting |
| 251 | `PUT` | `/api/v1/mcp/settings` | `a.putMCPSettings` | `REAL` | Phase 0 | rest_dto_core.k: persists mcp_enabled setting |
| 252 | `GET` | `/api/v1/providers/kinds` | `a.providerKinds` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 253 | `GET` | `/api/v1/providers` | `a.listProviders` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 254 | `POST` | `/api/v1/providers` | `a.addProvider` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 255 | `GET` | `/api/v1/providers/{id}` | `a.getProvider` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 256 | `PUT` | `/api/v1/providers/{id}` | `a.updateProvider` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 257 | `DELETE` | `/api/v1/providers/{id}` | `a.deleteProvider` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 258 | `POST` | `/api/v1/providers/{id}/sync` | `a.syncProvider` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 259 | `GET` | `/api/v1/providers/{id}/clusters` | `a.providerClusters` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 260 | `GET` | `/api/v1/providers/{id}/hpc-clusters` | `a.providerHPCClusters` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 261 | `POST` | `/api/v1/providers/{id}/instances` | `a.createProviderInstance` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 262 | `GET` | `/api/v1/providers/{id}/instances` | `a.providerInstances` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 263 | `DELETE` | `/api/v1/providers/{id}/instances/{externalID}` | `a.deleteProviderInstance` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 264 | `POST` | `/api/v1/providers/{id}/instances/{externalID}/power` | `a.powerProviderInstance` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 265 | `POST` | `/api/v1/providers/{id}/instances/{externalID}/resize` | `a.resizeProviderInstance` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 266 | `POST` | `/api/v1/providers/{id}/install` | `a.installAgentOnInstance` | `REAL` | Phase 4 | cloud_providers.k: real protocol drivers for all 7 clouds (sync/create/power/resize/delete/clusters, fail-closed 502) |
| 267 | `GET` | `/api/v1/networks` | `a.listNetworks` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 268 | `POST` | `/api/v1/networks` | `a.createNetwork` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 269 | `GET` | `/api/v1/networks/{id}` | `a.getNetwork` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 270 | `PUT` | `/api/v1/networks/{id}` | `a.updateNetwork` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 271 | `DELETE` | `/api/v1/networks/{id}` | `a.deleteNetwork` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 272 | `POST` | `/api/v1/networks/{id}/attachments` | `a.createNetworkAttachment` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 273 | `POST` | `/api/v1/networks/{id}/attachments/batch` | `a.attachNetworkBatch` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 274 | `POST` | `/api/v1/networks/{id}/hcas` | `a.editNetworkHCAs` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 275 | `PUT` | `/api/v1/networks/{id}/attachments/{attachmentID}` | `a.updateNetworkAttachment` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 276 | `DELETE` | `/api/v1/networks/{id}/attachments/{attachmentID}` | `a.deleteNetworkAttachment` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 277 | `POST` | `/api/v1/networks/{id}/tests` | `a.startNetworkTest` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 278 | `POST` | `/api/v1/networks/{id}/tests/estimate` | `a.estimateNetworkTest` | `REAL` | Phase 4 | network_bench.k: real host NIC/RDMA topology discovery & cross-node KSTACK-NET/1 TCP RTT/bandwidth bench across live agents |
| 279 | `GET` | `/api/v1/nodes/{uuid}/terminal` | `a.nodeTerminal` | `REAL` | Phase 5 | terminal_ws.k + agent.k: real RFC 6455 WS PTY bridge, node terminal settings & session audit |
| 280 | `GET` | `/api/v1/nodes/{uuid}/terminal/settings` | `a.terminalSettings` | `REAL` | Phase 5 | terminal_ws.k + agent.k: real RFC 6455 WS PTY bridge, node terminal settings & session audit |
| 281 | `GET` | `/api/v1/terminal/sessions` | `a.terminalSessionsList` | `REAL` | Phase 5 | terminal_ws.k + agent.k: real RFC 6455 WS PTY bridge, node terminal settings & session audit |
| 282 | `GET` | `/api/v1/pull/source-rules` | `a.listPullSourceRules` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 283 | `POST` | `/api/v1/pull/source-rules` | `a.createPullSourceRule` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 284 | `PUT` | `/api/v1/pull/source-rules/order` | `a.orderPullSourceRules` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 285 | `POST` | `/api/v1/pull/source-rules/test` | `a.testSourceRule` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 286 | `PUT` | `/api/v1/pull/source-rules/{id}` | `a.updatePullSourceRule` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 287 | `DELETE` | `/api/v1/pull/source-rules/{id}` | `a.deletePullSourceRule` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 288 | `GET` | `/api/v1/pull/metadata-sources` | `a.metadataSources` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 289 | `GET` | `/api/v1/pull/proxies` | `a.listPullProxies` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 290 | `POST` | `/api/v1/pull/proxies` | `a.createPullProxy` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 291 | `PUT` | `/api/v1/pull/proxies/order` | `a.orderPullProxies` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 292 | `PUT` | `/api/v1/pull/proxies/{id}` | `a.updatePullProxy` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 293 | `DELETE` | `/api/v1/pull/proxies/{id}` | `a.deletePullProxy` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 294 | `GET` | `/api/v1/pull/sync-groups` | `a.listSyncGroups` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 295 | `POST` | `/api/v1/pull/sync-groups` | `a.createSyncGroup` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 296 | `PUT` | `/api/v1/pull/sync-groups/{id}` | `a.updateSyncGroup` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 297 | `DELETE` | `/api/v1/pull/sync-groups/{id}` | `a.deleteSyncGroup` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 298 | `GET` | `/api/v1/pull/credentials` | `a.listCredentials` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 299 | `POST` | `/api/v1/pull/credentials` | `a.createCredential` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 300 | `PUT` | `/api/v1/pull/credentials/{id}` | `a.updateCredential` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 301 | `DELETE` | `/api/v1/pull/credentials/{id}` | `a.deleteCredential` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 302 | `POST` | `/api/v1/pull/credentials/{id}/test` | `a.testCredential` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 303 | `GET` | `/api/v1/pull/registry-credentials` | `a.registryCredentialsRemoved` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 304 | `POST` | `/api/v1/pull/registry-credentials` | `a.registryCredentialsRemoved` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 305 | `PUT` | `/api/v1/pull/registry-credentials/{id}` | `a.registryCredentialsRemoved` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 306 | `DELETE` | `/api/v1/pull/registry-credentials/{id}` | `a.registryCredentialsRemoved` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 307 | `POST` | `/api/v1/pull/registry-credentials/{id}/test` | `a.registryCredentialsRemoved` | `REAL` | Phase 2 | pull_store.k: full CRUD, priority reorder, live HTTP connectivity /test, secret masking, mirror/auth resolution & 410 Gone for removed registry-credentials |
| 308 | `GET` | `/api/v1/settings` | `a.getSettings` | `REAL` | Phase 5 | observability_ops.k: persisted settings map with Go defaults (`deployment.start_timeout_sec=1800`, `orphan_cleanup=false`) |
| 309 | `PUT` | `/api/v1/settings/{key}` | `a.putSetting` | `REAL` | Phase 5 | observability_ops.k: validated persisted settings (`deployment.start_timeout_sec` 60..86400) |
| 310 | `GET` | `/api/v1/telemetry/export` | `a.getTelemetryExport` | `REAL` | Phase 5 | observability_ops.k: Prometheus /metrics & real OTLP HTTP resourceMetrics delivery (fail-closed 502) |
| 311 | `PUT` | `/api/v1/telemetry/export` | `a.putTelemetryExport` | `REAL` | Phase 5 | observability_ops.k: Prometheus /metrics & real OTLP HTTP resourceMetrics delivery (fail-closed 502) |
| 312 | `POST` | `/api/v1/telemetry/export/test` | `a.testTelemetryExport` | `REAL` | Phase 5 | observability_ops.k: Prometheus /metrics & real OTLP HTTP resourceMetrics delivery (fail-closed 502) |
| 313 | `GET` | `/api/v1/security/settings` | `a.getSecuritySettings` | `REAL` | Phase 0 | rest_dto_core.k: reads persisted security_settings |
| 314 | `PATCH` | `/api/v1/security/settings` | `a.patchSecuritySettings` | `REAL` | Phase 0 | rest_dto_core.k: persists security_settings |
| 315 | `PATCH` | `/api/v1/branding` | `a.patchBranding` | `REAL` | Phase 0 | rest_dto_core.k: persists branding in kstack_settings |
| 316 | `GET` | `/api/v1/data-retention` | `a.getDataRetention` | `REAL` | Phase 5 | observability_ops.k: exact Go `DataRetentionView` with all 12 fields & all 8 `DataRetentionLimits` bounds |
| 317 | `PUT` | `/api/v1/data-retention` | `a.putDataRetention` | `REAL` | Phase 5 | observability_ops.k: validates all 12 fields + bounds, runs SQLite retention prune, returns top-level `DataRetentionView` + `pruned_rows` |
| 318 | `GET` | `/api/v1/data-retention/status` | `a.getDataRetentionStatus` | `REAL` | Phase 5 | observability_ops.k: real SQLite retention pruning across metrics/gpu_samples/logs/requests & store stats |
| 319 | `GET` | `/api/v1/analytics/usage` | `analyticsRoute(a, Analytics.Usage` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 320 | `GET` | `/api/v1/analytics/quality` | `analyticsRoute(a, Analytics.Quality` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 321 | `GET` | `/api/v1/analytics/gpus` | `analyticsRoute(a, Analytics.GPUs` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 322 | `GET` | `/api/v1/analytics/gpu-time` | `analyticsRoute(a, Analytics.GPUTime` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 323 | `GET` | `/api/v1/analytics/key-usage` | `a.getKeyUsage` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 324 | `GET` | `/api/v1/updates` | `a.getUpdates` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 325 | `PUT` | `/api/v1/updates/channel` | `a.putUpdateChannel` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 326 | `PUT` | `/api/v1/updates/auto-check` | `a.putUpdateAutoCheck` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 327 | `GET` | `/api/v1/updates/server/versions` | `a.serverVersionChoices` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 328 | `GET` | `/api/v1/updates/server/result` | `a.serverUpgradeResult` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 329 | `POST` | `/api/v1/updates/server` | `a.upgradeServerFromChannel` | `KENSE_REPLACED` | KAct/Kense | Server binary updates managed by Kense OS / KAct; compatible status returned |
| 330 | `POST` | `/api/v1/updates/server/upload` | `a.upgradeServerFromUpload` | `KENSE_REPLACED` | KAct/Kense | Server binary upload managed by Kense OS / KAct |
| 331 | `GET` | `/api/v1/usage-report` | `a.getUsageReport` | `REAL` | Phase 0 | rest_dto_core.k: reads persisted usage_report setting |
| 332 | `PUT` | `/api/v1/usage-report/enabled` | `a.putUsageReportEnabled` | `REAL` | Phase 0 | rest_dto_core.k: persists usage_report toggle |
| 333 | `GET` | `/api/v1/usage-report/preview` | `a.getUsageReportPreview` | `REAL` | Phase 0 | rest_dto_core.k + parity_ops.k: live SQLite counts |
| 334 | `GET` | `/api/v1/diagnostics/debug-session` | `a.getDebugSession` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 335 | `POST` | `/api/v1/diagnostics/debug-session` | `a.postDebugSession` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 336 | `DELETE` | `/api/v1/diagnostics/debug-session` | `a.deleteDebugSession` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 337 | `GET` | `/api/v1/diagnostics/bundles` | `a.getDiagnosticsBundles` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 338 | `POST` | `/api/v1/diagnostics/bundles` | `a.postDiagnosticsBundle` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 339 | `GET` | `/api/v1/diagnostics/bundles/{id}` | `a.getDiagnosticsBundle` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 340 | `GET` | `/api/v1/diagnostics/bundles/{id}/download` | `a.downloadDiagnosticsBundle` | `REAL` | Phase 5 | observability_ops.k: live debug session & real gzip-compressed .tar.gz diagnostics bundle creation/download |
| 341 | `GET` | `/api/v1/experience` | `a.getExperience` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 342 | `PUT` | `/api/v1/experience/enabled` | `a.putExperienceEnabled` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 343 | `POST` | `/api/v1/experience/reset` | `a.postExperienceReset` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 344 | `POST` | `/api/v1/experience/password` | `a.postExperiencePassword` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 345 | `GET` | `/api/v1/notices` | `a.getNotices` | `REAL` | Phase 0 | rest_dto_core.k: reads kstack_notices + unread count |
| 346 | `GET` | `/api/v1/console/manifest` | `a.consoleManifest` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 347 | `POST` | `/api/v1/notices/read` | `a.postNoticesRead` | `REAL` | Phase 0 | rest_dto_core.k: marks notice IDs read in SQLite |
| 348 | `GET` | `/api/v1/server/outbound-policy` | `a.getServerOutboundPolicy` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 349 | `PUT` | `/api/v1/server/outbound-policy` | `a.putServerOutboundPolicy` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 350 | `POST` | `/api/v1/server/outbound-policy/check` | `a.checkServerOutboundPolicy` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 351 | `GET` | `/api/v1/server/listen` | `a.getServerListen` | `REAL` | Phase 5 | observability_ops.k: reads persisted `server_listen` & returns exact Go `ServerListen` DTO (`restart_mode="command"`) |
| 352 | `PUT` | `/api/v1/server/listen` | `a.putServerListen` | `REAL` | Phase 5 | observability_ops.k: validates & persists `console`/`agent`/`gateway` arrays, returns full `ServerListen` DTO |
| 353 | `POST` | `/api/v1/server/restart` | `a.restartServer` | `KENSE_REPLACED` | KAct/Kense | Process restart managed by KAct supervisor; returns compatible ack |
| 354 | `GET` | `/api/v1/metrics/query` | `a.metricsQuery` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 355 | `GET` | `/api/v1/logs/search` | `a.logsSearch` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 356 | `GET` | `/api/v1/logs/context` | `a.logsContext` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 357 | `GET` | `/api/v1/logs/histogram` | `a.logsHistogram` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 358 | `GET` | `/api/v1/monitor/overview` | `a.monitorOverview` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 359 | `GET` | `/api/v1/scheduling/board` | `a.schedulingBoard` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 360 | `GET` | `/api/v1/scheduling/overview` | `a.schedulingOverview` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 361 | `GET` | `/api/v1/scheduling/history` | `a.schedulingHistory` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 362 | `GET` | `/api/v1/scheduling/timeline` | `a.schedulingTimeline` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 363 | `GET` | `/api/v1/scheduling/activity` | `a.schedulingActivity` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 364 | `GET` | `/api/v1/scheduling/yield-policies` | `a.yieldPolicyDictionary` | `REAL` | Phase 2 | rest_dto_core.k: real yield policy dictionary (none/sleep/stop/evict) |
| 365 | `GET` | `/api/v1/scheduling/node-placement-policies` | `a.nodePlacementPolicyDictionary` | `REAL` | Phase 0 | rest_dto_core.k: placement policy dictionary |
| 366 | `GET` | `/api/v1/monitor/deployments/{id}` | `a.monitorDeployment` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 367 | `GET` | `/api/v1/monitor/deployments/{id}/requests` | `a.monitorRequests` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 368 | `GET` | `/api/v1/monitor/requests/lookup` | `a.monitorRequestLookup` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 369 | `GET` | `/api/v1/monitor/distributions` | `a.monitorDistributions` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 370 | `GET` | `/api/v1/monitor/deployments/{id}/latency` | `a.monitorLatency` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 371 | `GET` | `/api/v1/monitor/metrics` | `a.monitorMetrics` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 372 | `GET` | `/api/v1/monitor/series` | `a.monitorSeries` | `REAL` | Phase 5 | observability_ops.k: persistent TSDB SQLite aggregations, percentiles, log context/histograms & persisted settings/policy |
| 373 | `GET` | `/api/v1/gpus` | `a.listGPUs` | `REAL` | Phase 3 | rest_dto_compute.k + accelerator_probe.k: live 7-vendor GPU telemetry (VRAM, util, temp, power, NVLink, MIG, XID, `foreign_processes[]`, `occupants[]`, `?node_uuid`/`?vendor`/`?model` filters & real `facets.{nodes,models,vendors}`) |
| 374 | `GET` | `/api/v1/dgpus` | `a.listDGPUs` | `REAL` | Phase 3 | rest_dto_compute.k: live SQLite kstack_dgpus pool inventory |
| 375 | `GET` | `/api/v1/ai/configs` | `a.listAIConfigs` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 376 | `GET` | `/api/v1/ai/presets` | `a.aiPresets` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 377 | `POST` | `/api/v1/ai/configs` | `a.createAIConfig` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 378 | `POST` | `/api/v1/ai/configs/test` | `a.testAIConfig` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 379 | `PATCH` | `/api/v1/ai/configs/{id}` | `a.updateAIConfig` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 380 | `DELETE` | `/api/v1/ai/configs/{id}` | `a.deleteAIConfig` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 381 | `GET` | `/api/v1/ai/available` | `a.aiAvailable` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 382 | `POST` | `/api/v1/ai/ask` | `a.aiAsk` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 383 | `GET` | `/api/v1/ai/instances/{uuid}/findings` | `a.aiInstanceFindings` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 384 | `GET` | `/api/v1/ai/models/{id}/fit` | `a.aiModelFit` | `REAL` | Phase 5 | ai_assistant.k: live SQLite cluster context injection, real LLM test, SSE streaming /ai/ask, findings & VRAM fit |
| 385 | `GET` | `/api/v1/playground/models` | `a.playgroundModels` | `REAL` | Phase 1 | Lists live deployments from SQLite |
| 386 | `GET` | `/api/v1/playground/openapi.json` | `func(w http.ResponseWriter, req *http.Request` | `REAL` | Phase 1 | Serves OpenAPI 3.0.3 Playground specification |
| 387 | `HANDLE` | `/api/v1/playground/v1/*` | `a.withClaims(d.PlaygroundV1` | `REAL` | Phase 1 | True chunked SSE streaming passthrough via v1_gateway::forward_inference + KAuth detached relay |
| 388 | `GET` | `/api/v1/batches` | `a.listBatches` | `REAL` | Phase 1 | Lists async batch jobs from SQLite |
| 389 | `POST` | `/api/v1/batches` | `a.createBatch` | `REAL` | Phase 1 | Enqueues real async background batch_worker forwarding verbatim JSONL body |
| 390 | `GET` | `/api/v1/batches/dictionary` | `a.batchDictionary` | `REAL` | Phase 0 | rest_dto_serving.k: live deployment-backed batch dictionary |
| 391 | `GET` | `/api/v1/batches/{id}` | `a.getBatch` | `REAL` | Phase 1 | Reads live async batch progress & output/error file IDs |
| 392 | `POST` | `/api/v1/batches/{id}/cancel` | `a.cancelBatch` | `REAL` | Phase 1 | Transitions in_progress->cancelling and stops batch_worker cleanly |
| 393 | `GET` | `/api/v1/batches/{id}/files/{kind}` | `a.downloadBatchFile` | `REAL` | Phase 1 | Streams real input/output/error JSONL batch file content |
| 394 | `GET` | `/healthz` | `a.health` | `REAL` | Phase 0 | stack_web.k / rest_dto_core.k: real liveness |
| 395 | `HANDLE` | `/*` | `d.UIHandler` | `REAL` | Phase 0 | stack_web.k: serves compiled Go KStack SPA assets + BrowserRouter fallback |
| 396 | `GET` | `/api/v1/plugins` | `a.listPlugins` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 397 | `GET` | `/api/v1/metrics/plugins` | `a.pluginMetrics` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 398 | `GET` | `/api/v1/plugins/catalog` | `a.pluginCatalog` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 399 | `GET` | `/api/v1/plugins/{id}/state` | `a.pluginState` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 400 | `GET` | `/api/v1/plugins/{id}/impact` | `a.pluginImpact` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 401 | `POST` | `/api/v1/plugins/install` | `a.installPlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 402 | `POST` | `/api/v1/plugins/{id}/enable` | `a.enablePlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 403 | `POST` | `/api/v1/plugins/{id}/disable` | `a.disablePlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 404 | `POST` | `/api/v1/plugins/{id}/restart` | `a.restartPlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 405 | `POST` | `/api/v1/plugins/{id}/upgrade` | `a.upgradePlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 406 | `POST` | `/api/v1/plugins/{id}/rollback` | `a.rollbackPlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 407 | `GET` | `/api/v1/plugins/{id}/logs` | `a.pluginLogs` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 408 | `DELETE` | `/api/v1/plugins/{id}` | `a.uninstallPlugin` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 409 | `GET` | `/api/v1/plugins/overrides` | `a.listPluginOverrides` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 410 | `POST` | `/api/v1/plugins/overrides` | `a.createPluginOverride` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |
| 411 | `DELETE` | `/api/v1/plugins/overrides/{oid}` | `a.removePluginOverride` | `REAL` | Phase 5 | plugin_host.k: isolated plugin subprocess host, upgrade/rollback, overrides, Prometheus metrics & dynamic console manifest |

## 2. OpenAI-Compatible `/v1/*` Data-Plane Endpoints

| # | Method/Kind | Path / Identifier | Go Reference | Status | Target Phase | Notes / Gaps |
| ---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `GET` | `/v1/healthz` | `KStack health` | `REAL` | Phase 0 | v1_gateway.k: returns 200 ok |
| 2 | `GET` | `/v1/openapi.json` | `OpenAPI spec` | `REAL` | Phase 0 | v1_gateway.k: returns OpenAPI 3.0.3 schema |
| 3 | `GET` | `/v1/models` | `px.ModelsHandler` | `REAL` | Phase 0 | v1_gateway.k: API key scoped model list from DB |
| 4 | `POST` | `/v1/chat/completions` | `px.Handler (chat)` | `REAL` | Phase 1 | True chunked SSE passthrough, real TTFT/TPOT/usage, replica routing + affinity + PD disagg + failover + wake-on-request |
| 5 | `POST` | `/v1/completions` | `px.Handler (completions)` | `REAL` | Phase 1 | True chunked SSE passthrough, replica routing, zero static mocks |
| 6 | `POST` | `/v1/embeddings` | `px.Handler (embeddings)` | `REAL` | Phase 1 | Real replica-routed upstream forwarding, zero static mocks |
| 7 | `POST` | `/v1/rerank` | `px.Handler (rerank)` | `REAL` | Phase 1 | Real replica-routed upstream forwarding, zero static mocks |
| 8 | `POST` | `/v1/tokenize` | `px.serveAuxiliary (/tokenize)` | `REAL` | Phase 1 | Real upstream /tokenize proxy gated by tokenize_enabled |
| 9 | `POST` | `/v1/detokenize` | `px.serveAuxiliary (/detokenize)` | `REAL` | Phase 1 | Real upstream /detokenize proxy gated by tokenize_enabled |
| 10 | `POST` | `/v1/audio/speech` | `px.Handler (TTS)` | `REAL` | Phase 1 | Real raw/binary upstream streaming proxy, zero static mocks |
| 11 | `POST` | `/v1/audio/transcriptions` | `px.Handler (ASR)` | `REAL` | Phase 1 | Multipart model extraction + real raw upstream proxy |
| 12 | `GET` | `/v1/audio/voices` | `px.Handler (voices)` | `REAL` | Phase 1 | Real upstream /v1/audio/voices proxy via ?model= |
| 13 | `POST` | `/v1/images/generations` | `px.Handler (image gen)` | `REAL` | Phase 1 | Real replica-routed upstream proxy, zero static mocks |
| 14 | `POST` | `/v1/images/edits` | `px.Handler (image edit)` | `REAL` | Phase 1 | Multipart model extraction + real raw upstream proxy |
| 15 | `POST` | `/v1/videos` | `px.Handler (video create)` | `REAL` | Phase 1 | Real upstream proxy + DB lifecycle tracking, zero static mocks |
| 16 | `GET` | `/v1/videos` | `px.Handler (video list)` | `REAL` | Phase 0 | Queries kstack_videos |
| 17 | `GET` | `/v1/videos/{id}` | `px.Handler (video get)` | `REAL` | Phase 0 | Queries kstack_videos by id |
| 18 | `GET` | `/v1/videos/{id}/content` | `px.Handler (video content)` | `REAL` | Phase 1 | Real upstream binary/content streaming proxy |
| 19 | `DELETE` | `/v1/videos/{id}` | `px.Handler (video delete)` | `REAL` | Phase 0 | Deletes video record |
| 20 | `POST` | `/v1/videos/sync` | `px.Handler (video sync)` | `REAL` | Phase 1 | Real replica-routed upstream proxy, zero static mocks |
| 21 | `POST` | `/v1/systemone` | `px.Handler (decision)` | `REAL` | Phase 1 | Real replica-routed upstream proxy, zero static mocks |
| 22 | `POST` | `/v1/responses` | `px.Handler (responses)` | `REAL` | Phase 1 | True chunked SSE upstream passthrough, zero static mocks |
| 23 | `POST` | `/v1/messages` | `px.Handler (anthropic)` | `REAL` | Phase 1 | True chunked SSE upstream passthrough, zero static mocks |
| 24 | `GET` | `/v1/realtime` | `px.Handler (WS realtime)` | `REAL` | Phase 3 | v1_gateway.k + ws_frame.k: real RFC 6455 WS upgrade & detached bidirectional frame relay to live upstream /v1/realtime |
| 25 | `GET` | `/v1/files` | `batches.V1Handler` | `REAL` | Phase 0 | Lists kstack_batch_files |
| 26 | `POST` | `/v1/files` | `batches.V1Handler` | `REAL` | Phase 1 | OpenAI multipart/form-data + JSON JSONL file upload |
| 27 | `GET` | `/v1/files/{id}` | `batches.V1Handler` | `REAL` | Phase 0 | Reads kstack_batch_files metadata |
| 28 | `GET` | `/v1/files/{id}/content` | `batches.V1Handler` | `REAL` | Phase 0 | Streams stored file content |
| 29 | `DELETE` | `/v1/files/{id}` | `batches.V1Handler` | `REAL` | Phase 0 | Deletes kstack_batch_files row |
| 30 | `GET` | `/v1/batches` | `batches.V1Handler` | `REAL` | Phase 0 | Lists kstack_batches |
| 31 | `POST` | `/v1/batches` | `batches.V1Handler` | `REAL` | Phase 1 | Real async background batch_worker forwarding verbatim JSONL body |
| 32 | `GET` | `/v1/batches/{id}` | `batches.V1Handler` | `REAL` | Phase 0 | Gets kstack_batches row |
| 33 | `POST` | `/v1/batches/{id}/cancel` | `batches.V1Handler` | `REAL` | Phase 1 | Mid-flight async batch cancellation verified |
| 34 | `POST` | `/v1/mcp` | `MCP JSON-RPC 2.0` | `REAL` | Phase 0 | v1_gateway.k + platform_store.k: read-only MCP tools |
| 35 | `POST` | `/v1/agent/heartbeat` | `KStack agent heartbeat` | `REAL` | Phase 0 | Authenticated per-node X-Agent-Token telemetry ingest |

## 3. Agent Multiplexed Tunnel Streams & RPC Methods (`internal/proto`)

| # | Method/Kind | Path / Identifier | Go Reference | Status | Target Phase | Notes / Gaps |
| ---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `STREAM` | `ctrl` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 2 | `STREAM` | `logtail` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 3 | `STREAM` | `tunnel` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 4 | `STREAM` | `peer.relay.send` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 5 | `STREAM` | `peer.relay.receive` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 6 | `STREAM` | `model.read` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 7 | `STREAM` | `model.write` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 8 | `STREAM` | `image.read` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 9 | `STREAM` | `image.write` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 10 | `STREAM` | `terminal` | `proto.Stream*` | `REAL` | Phase 5 | agent.k + terminal_ws.k: real POSIX kernel PTY (openpty + TIOCSWINSZ resize) over multiplexed WS tunnel |
| 11 | `STREAM` | `file.large_read` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 12 | `STREAM` | `agent.upgrade` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 13 | `STREAM` | `diagnostics.read` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 14 | `STREAM` | `telemetry` | `proto.Stream*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 15 | `RPC` | `node.doctor` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 16 | `RPC` | `node.connection_diagnostics` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 17 | `RPC` | `node.set_runtime` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 18 | `RPC` | `node.set_accelerator` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 19 | `RPC` | `fs.list` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 20 | `RPC` | `fs.read_file` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 21 | `RPC` | `fs.stat` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 22 | `RPC` | `net.probe` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 23 | `RPC` | `net.bench.start` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |
| 24 | `RPC` | `net.bench.stop` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |
| 25 | `RPC` | `rdma.bench.serve` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |
| 26 | `RPC` | `rdma.bench.run` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |
| 27 | `RPC` | `accelerator.ping` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 28 | `RPC` | `model.register_path` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 29 | `RPC` | `model.evict` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 30 | `RPC` | `model.cache.evict` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 31 | `RPC` | `model.copy.stop` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 32 | `RPC` | `model.download.stop` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 33 | `RPC` | `model.sync.listen` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 34 | `RPC` | `model.sync.send` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 35 | `RPC` | `model.sync.stop` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 36 | `RPC` | `model.sync.probe` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 37 | `RPC` | `peer.relay.wait_closed` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 38 | `RPC` | `image.sync.listen` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 39 | `RPC` | `image.sync.send` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 40 | `RPC` | `image.sync.stop` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 41 | `RPC` | `image.sync.probe` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 42 | `RPC` | `image.pull` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 43 | `RPC` | `image.load_url` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 44 | `RPC` | `image.cancel` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 45 | `RPC` | `image.remove` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 46 | `RPC` | `image.inspect` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 47 | `RPC` | `runtime.restart` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 48 | `RPC` | `image.exists` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 49 | `RPC` | `bench.probe` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 50 | `RPC` | `bench.cancel` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 51 | `RPC` | `partition.reprobe` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 52 | `RPC` | `agent.upgrade` | `proto.RPC*` | `REAL` | Phase 3 | agent.k + agent_hub.k + agent_mux.k: real multiplexed WS binary stream/RPC verified end-to-end |
| 53 | `RPC` | `kube.node.exists` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |
| 54 | `RPC` | `kube.nodes.selected` | `proto.RPC*` | `REAL` | Phase 4 | agent.k + network_bench.k: live agent RPC over multiplexed WS tunnel (net.bench/rdma.bench fail-closed/kube.node) |

## 4. Hardware Accelerator Drivers (`internal/accelerator`)

| # | Method/Kind | Path / Identifier | Go Reference | Status | Target Phase | Notes / Gaps |
| ---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `ACCEL` | `apple/metal` | `gpu_probe.k::metal` | `REAL` | Phase 0 | Live Metal framework FFI probe on macOS |
| 2 | `ACCEL` | `nvidia/nvml` | `gpu_probe.k::nvidia` | `REAL` | Phase 3 | accelerator_probe.k + gpu_probe.k: extended libnvidia-ml.so.1 FFI (util/VRAM/temp/power/NVLink/MIG/external procs) + dmesg XID scanner + nvml_fixture |
| 3 | `ACCEL` | `amd/rocm` | `accelerator/amd.go` | `REAL` | Phase 3 | accelerator_probe.k: real AMD ROCm rocm-smi CSV & /sys/class/drm/card*/device sysfs driver + unit tests |
| 4 | `ACCEL` | `huawei/ascend` | `accelerator/ascend.go` | `REAL` | Phase 3 | accelerator_probe.k: real Huawei Ascend npu-smi info driver + unit tests |
| 5 | `ACCEL` | `hygon/dcu` | `accelerator/hygon.go` | `REAL` | Phase 3 | accelerator_probe.k: real Hygon DCU hy-smi driver + unit tests |
| 6 | `ACCEL` | `baidu/kunlun` | `accelerator/kunlun.go` | `REAL` | Phase 3 | accelerator_probe.k: real Baidu Kunlun xpu-smi driver + unit tests |
| 7 | `ACCEL` | `t-head/ppu` | `accelerator/ppu.go` | `REAL` | Phase 3 | accelerator_probe.k: real T-Head PPU ppu-smi driver + unit tests |

## 5. External Cloud Providers (`internal/server/provider`)

| # | Method/Kind | Path / Identifier | Go Reference | Status | Target Phase | Notes / Gaps |
| ---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `CLOUD` | `aliyun` | `provider/aliyun` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 2 | `CLOUD` | `autodl` | `provider/autodl` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 3 | `CLOUD` | `compshare` | `provider/compshare` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 4 | `CLOUD` | `digitalocean` | `provider/digitalocean` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 5 | `CLOUD` | `runpod` | `provider/runpod` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 6 | `CLOUD` | `vast` | `provider/vast` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |
| 7 | `CLOUD` | `zstack` | `provider/zstack` | `REAL` | Phase 4 | cloud_providers.k: real HTTP protocol driver + signing/session auth verified against protocol mock (fail-closed) |

