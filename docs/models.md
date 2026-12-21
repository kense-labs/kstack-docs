# Model Ecosystem, Modalities & VRAM Fitting

KStack treats models as first-class versioned artifacts spanning **every major generative and retrieval modality**, backed by automatic VRAM/TP fitting, multi-source resumable downloads, and node-level presence tracking.

![Multi-Modal Model Matrix](diagrams/svg/engines-models-matrix.svg)

## 1. Supported Model Categories & Built-in Catalog

| Category | Representative Families | Primary Engines | OpenAI `/v1/*` Endpoints | Typical Min VRAM |
| :--- | :--- | :--- | :--- | :--- |
| **General LLMs (Chat / Code)** | Qwen2.5 (7B / 14B / 32B / 72B), Llama 3.1/3.3, Mistral, Gemma, Yi, InternLM | `vllm`, `sglang`, `llamacpp`, `mindie` | `/v1/chat/completions`, `/v1/completions`, `/v1/responses`, `/v1/messages` | 8–160 GB |
| **Deep Reasoning Models** | DeepSeek-R1 / DeepSeek-R1-Distill (14B / 32B / 70B), DeepSeek-V3, QwQ | `sglang`, `vllm`, `mindie` | `/v1/chat/completions`, `/v1/responses`, `/v1/batches` | 24–640 GB |
| **Vision-Language (VLM)** | Qwen2.5-VL, InternVL2.5, LLaVA, MiniCPM-V | `vllm`, `sglang` | `/v1/chat/completions` (image_url / base64), `/v1/responses` | 16–80 GB |
| **Embeddings (Dense & Hybrid)** | BAAI/bge-m3, bge-large, jina-embeddings-v3, E5, GTE | `kstack-embeddings`, `vllm` | `/v1/embeddings` | 2–8 GB |
| **Cross-Encoder Rerankers** | BAAI/bge-reranker-v2-m3, Cohere/Jina rerankers | `kstack-embeddings`, `vllm` | `/v1/rerank` | 2–8 GB |
| **Speech Recognition (ASR)** | OpenAI Whisper Large V3 / Turbo, FunASR | `sglang`, `vllm` | `/v1/audio/transcriptions` (multipart) | 6–12 GB |
| **Text-to-Speech & Realtime** | CosyVoice, Fish-Speech, Kokoro, Realtime Audio LLMs | `vllm`, `sglang` | `/v1/audio/speech`, `/v1/audio/voices`, `/v1/realtime` (`wss://`) | 6–24 GB |
| **Image Generation & Editing** | FLUX.1-dev, FLUX.1-schnell, SDXL, SD3.5, Qwen-Image | `diffusers` | `/v1/images/generations`, `/v1/images/edits` | 16–32 GB |
| **Video Generation** | Wan2.1, CogVideoX, HunyuanVideo | `diffusers`, custom | `/v1/videos`, `/v1/videos/{id}/content`, `/v1/videos/sync` | 24–80 GB |

Each registered model can declare an explicit **Inference Contract** (`operations_json` and `modalities_json`) so the gateway validates modality compatibility and surfaces accurate templates in the Console UI and Playground.

## 2. Precision, Quantization & Memory Sizing (`model_fit.k`)

Before scheduling a deployment, [`src/domain/model_fit.k`](../src/domain/model_fit.k) computes the required VRAM footprint and tensor-parallel (TP) layout:

$$\text{VRAM}_{\text{req}} \approx \text{Weight}_{\text{GB}}(\text{params}, \text{quant}) + \text{KV}_{\text{GB}}(\text{context\_len}, \text{batch}) + \text{RuntimeHeadroom}$$

| Format | Bytes / Param | Target Use Case | Recommended Engines |
| :--- | :---: | :--- | :--- |
| **BF16 / FP16** | ~2.0 B | Full-fidelity production LLM/VLM/Reasoning on H100/A100/Ascend | `vllm`, `sglang`, `mindie`, `diffusers` |
| **FP8 (E4M3)** | ~1.0 B | High-throughput Hopper/Ada (H100/H20/L40S/4090) serving | `vllm`, `sglang` |
| **INT8 / SmoothQuant** | ~1.0 B | Balanced throughput & accuracy on Ampere/L40/Ascend | `vllm`, `mindie` |
| **AWQ / GPTQ (INT4)** | ~0.55 B | 4x memory compression for 32B–72B models on single/dual GPUs | `vllm`, `sglang` |
| **GGUF (Q4_K_M / Q8_0)** | ~0.55–1.05 B | Apple Metal, hybrid CPU+GPU, edge workstations | `llamacpp` |

`model_fit::plan_fit(required_gb, per_gpu_gb, gpu_count, out)` guarantees (proved via **Z3 proof #13**):
- `out.tp_degree` fits within available GPUs (`1 <= tp_degree <= gpu_count`) and respects power-of-two TP alignment when required.
- `out.headroom_gb >= 0` after accounting for per-GPU usable VRAM and excluding externally occupied GPUs (`foreign_processes`) or fatal XID quarantined devices.

## 3. Multi-Source Acquisition, Resumable Downloads & Node Distribution

KStack's [`model_downloader.k`](../src/infrastructure/model_downloader.k) and [`pull_store.k`](../src/infrastructure/pull_store.k) support four real weight sources:

1. **HuggingFace Hub (`huggingface`)**: Native `?blobs=true` resolution, `HF_TOKEN` authentication (sealed via AEAD encryption), mirror endpoint rules, and HTTP 206 Range resumable downloads.
2. **ModelScope (`modelscope`)**: Native `&Recursive=True` file enumeration with resumable transfers for domestic Mainland China clusters.
3. **S3 / Object Storage (`s3`)**: Private enterprise model registries using signed/authenticated HTTP transfers.
4. **Direct URL / Local Storage Import (`url` / `local`)**: Direct archive/weight fetch or `POST /api/v1/storages/{id}/import` scanning local/NFS/shared storage mounts and registering discovered models directly into the catalog.

**Security & Reliability Guarantees**:
- **Cross-origin 3xx `Authorization` stripping**: Redirects from Hub endpoints to CDN presigned URLs automatically strip `Authorization` headers so tokens never leak to third-party CDNs.
- **Pause / Cancel / Resume**: In-flight downloads stream to `.part` files, report live byte progress, clean incomplete shards on disconnect, and resume cleanly with HTTP 206 `Range` (verified by **Z3 proof #21**).
- **Cross-Node Distribution & Eviction**: On shared storage, `sync_to_node` dispatches remote `model.register_path` RPCs; on non-shared local NVMe storage, KStack orchestrates node-to-node **P2P relay transfers** (`/api/v1/peer-transfers`) or remote pulls, and cleanly frees disk via remote `model.evict` RPCs.
