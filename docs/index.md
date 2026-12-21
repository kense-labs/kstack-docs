# KStack Documentation Index

Welcome to the official documentation for **Pure-K KStack** — a production-grade GPU compute orchestration and multi-modal AI inference platform written in K (`klang >= 0.8.3`).

![KStack 4-Layer Architecture](diagrams/svg/kstack-architecture.svg)

## Reading Paths

| Goal | Start Here | What You Will Learn |
| :--- | :--- | :--- |
| **Deploy or Migrate from Go KStack** | [Quick Start & Cutover](quickstart.md) | Offline bundle build, local `kact` dev stack, turnkey `shadow-verify`, zero-downtime `cutover`, and 30-second `rollback`. |
| **Understand the Core Architecture** | [System Architecture](architecture.md) | 4-layer DDD layout, 3-binary topology, detached 16-worker SSE pool, dual-protocol Agent Hub (`agent_mux` + Go `yamux` v0), and SQLite WAL zero-dynamic-SQL design. |
| **Plan Models & VRAM Sizing** | [Model Ecosystem](models.md) | LLM, Reasoning (DeepSeek-R1/QwQ), VLM, Embedding, Rerank, Audio (ASR/TTS), Image & Video models, quantization sizing (`BF16`/`FP8`/`AWQ`/`GGUF`), and `model_fit.k`. |
| **Choose an Inference Engine** | [6 Inference Engines](engines.md) | Deep dive into **vLLM**, **SGLang**, **llama.cpp**, **Huawei MindIE**, **kstack-embeddings**, and **Diffusers** across Docker, Podman, K3s, KRun, and Ray. |
| **Tune Latency & GPU Utilization** | [Inference Strategies](strategies.md) | Lock-free Round-Robin, Least-Load, 4096B HRW Prefix-Cache, vLLM & SGLang PD Disaggregation, `spread`/`pack`/`dedicated` placement, 10 `yield_policy` rules, Cron Sleep, and single-flight Wake-on-Request. |
| **Integrate Clients & Apps** | [OpenAI `/v1/*` Gateway](gateway.md) | 35 OpenAI/Anthropic/MCP/Realtime endpoints, true chunked SSE streaming, checkpointed async Batch, and API key scoping. |
| **Connect GPUs, Clouds & HPC** | [Hardware, Clouds & HPC](hardware-and-clouds.md) | 7 accelerator drivers, 7 external GPU clouds, External Kubernetes & Slurm enrollment, and IB/RoCEv2 mesh benchmarks. |
| **Operate & Audit in Production** | [Platform Features](features.md) · [Verification](verification.md) | OCI v2 cache, O(1)-RAM storage, TSDB/Prometheus/OTLP, POSIX PTY terminal, streaming AI ops assistant, plugin sandbox, 86 TLA+ specs, and 48 Z3 proofs. |

## Key Engineering Guarantees

1. **Zero Stubs / Zero Fake Fallbacks**: Every one of the **505** control-plane, data-plane, agent, hardware, and cloud capabilities executes a real protocol path — verified against live services and dedicated contract mock servers.
2. **Deterministic Resource Footprint**: No GC stop-the-world pauses; **34.7 MB** steady RSS across 60s chaos soak (16,430 ops), **256 KiB** O(1)-RAM streaming uploads, and **1.5 ms** SSE gateway proxy overhead.
3. **Mathematically Guarded Concurrency**: **86 KStack TLA+ specs** (400 invariants, 351 negative counterexamples) and **48 Z3 SMT proofs** guard RBAC boundaries, reactor FD detachment, single-flight Wake-on-Request, batch checkpoint idempotency, and session fencing.
