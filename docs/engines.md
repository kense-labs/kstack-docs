# 6 Inference Engines & Container Orchestration

KStack does not lock you into a single inference runtime. [`engine_orchestrator.k`](../src/infrastructure/engine_orchestrator.k) unifies **6 first-class inference engines** across Docker, Podman, K3s, KRun, and remote `kstack-agent` nodes with clean per-engine CLI translation and vendor-aware hardware mounting.

![6-Engine Orchestration Matrix](diagrams/svg/engines-models-matrix.svg)

## 1. Engine Comparison Matrix

| Engine | Best For | Key Strengths | Parallelism & Scaling | Default Image / Launcher |
| :--- | :--- | :--- | :--- | :--- |
| **`vllm`** | General LLMs, VLMs, high-throughput batch & OpenAI API serving | PagedAttention, continuous batching, FP8/AWQ/GPTQ, automatic prefix caching, `/sleep` & `/wake_up`, 2-stage PD disaggregation | TP (`--tensor-parallel-size`), PP, DP, Ray multi-node (`n_nodes > 1`) | `vllm/vllm-openai:latest` |
| **`sglang`** | Reasoning models (DeepSeek-R1/V3), multi-turn prefix reuse, structured JSON, ASR | RadixAttention tree KV cache, constrained decoding, **concurrent Bootstrap Room PD disaggregation**, low-TTFT streaming | TP (`--tp`), DP, multi-node distributed, Prefill/Decode pools | `lmsysorg/sglang:latest` |
| **`llamacpp`** (`llama.cpp`) | Edge servers, Apple Metal, GGUF quantized models, CPU+GPU hybrid | Zero Python runtime overhead, sub-second cold start, Q4_K_M/Q8_0 low-VRAM efficiency | `--ctx-size`, GPU layer offload, multi-GPU split | `ghcr.io/ggerganov/llama.cpp:server` |
| **`mindie`** | Huawei Ascend 910B / 910C NPU clusters | Native CANN & Ascend graph optimization, isolated launcher flags (zero vLLM flag pollution) | Ascend NPU TP/DP, `/dev/davinci*` auto-mount | `swr.cn-south-1.myhuaweicloud.com/ascendhub/mindie:latest` |
| **`kstack-embeddings`** | High-QPS RAG vectorization (`bge-m3`) and cross-encoder reranking | Minimal RAM footprint, CPU/Metal/CUDA portable, native `/v1/embeddings` & `/v1/rerank` | Multi-replica horizontal scaling | Built-in / `kstack-embeddings` |
| **`diffusers`** | Text-to-image (`FLUX.1`, `SDXL`), image editing, video generation pipelines | Native diffusion pipeline serving for `/v1/images/*` and `/v1/videos/*` | Multi-replica horizontal scaling | `kstack/diffusers-server:latest` |

## 2. Clean Per-Engine CLI & Parameter Translation

A common failure mode in multi-engine platforms is leaking vLLM flags (`--tensor-parallel-size`, `--max-model-len`) into `llama.cpp` or `mindie`. KStack compiles deployment `quick_params`, `extra_args`, and `n_nodes` strictly per engine:

- **vLLM**: Emits `--tensor-parallel-size <tp>`, `--max-model-len <ctx>`, `--served-model-name`, `--distributed-executor-backend ray` when `n_nodes > 1`, plus user `extra_args`.
- **SGLang**: Translates TP to `--tp <tp>`, context to `--context-length <ctx>`, and injects PD disaggregation flags (`--disaggregation-mode prefill|decode`, `--disaggregation-bootstrap-port`).
- **llama.cpp**: Normalizes both `llama.cpp` and `llamacpp`, translating context cleanly to `--ctx-size <ctx>` without passing any vLLM-specific flags.
- **MindIE**: Generates isolated Ascend MindIE startup arguments and environment bindings without vLLM flag contamination.

## 3. Vendor-Aware Hardware Device Mounting

`engine_orchestrator.k` inspects the target node's accelerator vendor and automatically attaches the exact host devices inside Docker, Podman, K3s Pods, and KRun sandboxes:

| Accelerator Vendor | Automatic Container / Pod Device Mount |
| :--- | :--- |
| **NVIDIA CUDA** | `--gpus device=<selected_indices>` / `NVIDIA_VISIBLE_DEVICES` (respecting free-GPU bitmask & MIG) |
| **AMD ROCm / Hygon DCU** | `--device /dev/kfd --device /dev/dri` + ROCm visible device indices |
| **Huawei Ascend NPU** | `--device /dev/davinci0`, `/dev/davinci_manager`, `/dev/devmm_svm`, `/dev/hisi_hdc` |
| **Apple Metal** | Native host execution / local Metal accelerator runtime |

For **K3s / Kubernetes** deployments, KStack automatically mounts the model storage directory as a `hostPath` volume inside the generated Pod manifest so engine containers read pre-synced weights directly without re-downloading.

## 4. Lifecycle Convergence, Health Probing & Rolling Updates

1. **No Optimistic Fake-Healthy**: Newly launched instances always enter state **`starting`** (never prematurely marked `healthy`). The background probe loop (`probe_and_recover_unhealthy`) polls each engine's configured `health_path` (default `/health`) and promotes `starting -> healthy` only after a real HTTP 200.
2. **Crash Self-Healing & Stale-Image Rolling Updates**: `reconcile_deployment_replicas` continuously compares desired replicas and target image against live instances — automatically recreating crashed (`stopped`/`failed`) instances and rolling out replacements when the deployment image is updated.
3. **Complete Runtime Cleanup**: `terminate_deployment_processes` tears down local PIDs, `docker`/`podman` containers, `k3s` Pods, `krun` sandboxes, and `remote_*` agent containers even when local `pid == 0`, preventing orphaned GPU processes and leaked VRAM.
