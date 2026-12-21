# Inference Strategies, Routing, PD Disaggregation & Scheduling

KStack combines **replica-level request routing**, **Prefill-Decode (PD) disaggregation**, **multi-node GPU placement & preemption**, and **elastic Sleep / Wake-on-Request** into one cohesive, formally verified inference control loop.

![Inference Routing & PD Disaggregation](diagrams/svg/inference-routing-pd.svg)

## 1. Replica-Level Routing Policies (`route_selector.k`)

Every deployment selects a routing policy via `routing_policy` and tracks live load in lock-free atomic in-memory counters (`serving_ops.k` — zero SQLite write amplification and zero crash-leaked `in_flight` rows):

| Policy | Algorithm | Best For | Key Advantage |
| :--- | :--- | :--- | :--- |
| **`round_robin`** | Lock-free atomic counter `fetch_add(1) % N` | Uniform short requests, embeddings, image gen | Predictable O(1) balance across healthy replicas |
| **`least_load`** | Selects healthy replica with minimum live `in_flight` requests | Variable-length LLM generation & reasoning workloads | Prevents head-of-line queuing behind long outputs |
| **`prefix_cache`** | **Rendezvous (HRW) consistent hashing** over up to 4,096 bytes of prompt prefix (or `X-KStack-Affinity-Key` / `X-GPUWorks-Affinity-Key`) | Multi-turn chat, RAG system prompts, coding agents, vLLM APC / SGLang RadixAttention | Maximizes KV-cache hit rate AND minimizes remapping when replicas scale up/down |
| **`pd_disagg`** | Dedicated Prefill + Decode replica pool split (`<= 16` decode candidates) | Long-context LLMs & high-concurrency reasoning models | Eliminates Prefill compute bursts from stalling Decode TPOT |

### Client Affinity & Safe Pre-Send Failover

- Callers can explicitly pin sessions or repository contexts via `X-KStack-Affinity-Key` (or Go-compatible `X-GPUWorks-Affinity-Key`).
- **Pre-Send Failover Only**: `v1_gateway.k` marks an instance unhealthy and fails over to the next healthy candidate **only on pre-send connect/TLS failure (`-2`)** (or idempotent `GET` read errors). Non-idempotent `POST` requests are **never** blindly replayed after request bytes have been transmitted (verified by `ReplicaHealthRecovery.tla`).
- **Response Headers**: Every proxied response reports `X-KStack-Routing`, `X-KStack-Instance`, and (in PD mode) `X-KStack-PD-Prefill`.

<a id="pd-disaggregation"></a>

## 2. Prefill-Decode (PD) Disaggregation

Long-prompt Prefill is compute-bound while token-by-token Decode is memory-bandwidth-bound. Running both on the same replica causes severe TPOT jitter. KStack natively supports **both production PD architectures** inside `v1_gateway.k`:

### Mode A: vLLM Two-Stage Sequential KV Handoff
1. `strip_top_level_json_keys()` strips any client-spoofed `kv_transfer_params`, `bootstrap_*`, or `priority` keys to prevent injection or duplicate JSON keys.
2. KStack forwards the prompt to a healthy **Prefill** instance with `max_tokens: 1`, `stream: false`, and `kv_transfer_params: {"do_remote_decode": true, "do_remote_prefill": false}`.
3. If Prefill returns a `4xx` client error, KStack propagates it cleanly instead of swallowing it into a generic 502.
4. Otherwise, KStack extracts the returned `kv_transfer_params` metadata and dispatches the **Decode** request with injected `kv_transfer_params` to a healthy Decode replica for true chunked SSE streaming.

### Mode B: SGLang Concurrent Bootstrap-Room PD Disaggregation
1. For SGLang PD deployments, KStack generates a unique `bootstrap_room` identifier paired with the Prefill replica's `bootstrap_host` and `bootstrap_port`.
2. A background `sglang_prefill_worker` thread fires the Prefill request **concurrently** while the main stream dispatches Decode with matching bootstrap coordinates.
3. The Decode replica pulls KV cache directly over RDMA / Mooncake / NIXL and streams tokens back to the caller immediately.

## 3. Multi-Node Scheduling, Placement & Yield Preemption

![Scheduling, Yield & Sleep/Wake FSM](diagrams/svg/scheduling-sleep-wake.svg)

### Placement Strategies (`scheduler_plan.k`)

| Strategy | Behavior | Ideal Workload |
| :--- | :--- | :--- |
| **`spread`** | Selects eligible online node with maximum free VRAM | High-availability multi-replica production services |
| **`pack`** | Bin-packs onto the tightest-fitting node with sufficient VRAM | Consolidating smaller models to keep whole nodes free for large TP=8 models |
| **`dedicated`** | Requires exclusive unshared node residency | Ultra-low-latency SLA or benchmarking workloads |

### Yield & Preemption Policies (`sleep_wake.k`)

When a high-priority deployment cannot fit due to VRAM deficit, `scheduler_plan::select_yield_victim` evaluates active lower-priority deployments and selects the minimal-deficit yield candidate:

- **Yieldable policies**: `evict`, `stop`, `sleep`, `preempt`, `yield_on_demand`, `idle`, `timeslice`, `anytime`.
- **Protected policies**: `none`, `never` — guaranteed **never** to be evicted or preempted.
- **Priority Classes**: Operators configure named priority classes (`/api/v1/priority-classes`), bind API keys to default priority (`/api/v1/apikeys/{id}/priority`), or override per request via `X-KStack-Priority-Class` / `X-GPUWorks-Priority-Class`.

## 4. Elastic Sleep, Cron Schedules & Single-Flight Wake-on-Request

To eliminate idle GPU waste without sacrificing availability:

1. **Manual & Cron Sleep/Wake**: Deployments can enter `sleeping` (invoking the engine's `/sleep` endpoint to offload VRAM) either on demand or via 5-field Cron schedules (`/api/v1/deployments/{id}/schedules`, Z3 proof #23).
2. **Single-Flight Wake-on-Request (`serving_ops.k`)**:
   - When a `/v1/*` inference request targets a `sleeping` deployment, the first caller atomically transitions state to `waking` and wakes **all** sleeping replicas simultaneously.
   - Concurrent incoming requests join the same wake wait loop instead of issuing redundant `/wake_up` calls.
   - Waiters poll health with **250 ms backoff** up to `120s` default (`600s` max).
   - **Waiter-Safe Timeout Reversion**: If one caller's timeout expires, `waking -> sleeping` reversion executes **only when `active_waiters == 0`**, formally proved in [`WakeSingleFlightWaiters.tla`](../specs/tla/WakeSingleFlightWaiters.tla).

## 5. Async Batch Queue & Concurrent Benchmark Sweeps

- **Idempotent Checkpointed Batch (`/v1/batches`, `batch_worker.k`)**: Processes JSONL files asynchronously in background workers with **per-line checkpointing (`skip_done = completed + failed`)** and incremental partial output/error persistence. Process restarts resume cleanly without duplicating lines (`BatchCheckpointIdempotency.tla` + Z3 proof #48).
- **Real Concurrent Benchmark Engine (`/api/v1/benchmarks`, `benchmark_worker.k`)**: Loads real prompts from imported datasets (`kstack_benchmark_assets`), executes live concurrent HTTP inference sweeps, and computes exact `avg / p50 / p95 / p99` TTFT, TPOT, E2E latency, actual ISL/OSL, token throughput, and error counts directly from `kstack_benchmark_requests`.
