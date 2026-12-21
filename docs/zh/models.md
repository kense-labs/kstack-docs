# 全模态模型生态与显存拟合

KStack 将模型作为一等版本化资产统一管理，覆盖从文本大语言模型、深度推理模型到多模态视觉、向量检索、语音及图像/视频生成的**全模态模型体系**，并内置数学可证的显存自动拟合、多源断点续传与跨节点 P2P 分发。

![全模态模型与 6 引擎编排矩阵](../diagrams/svg/zh/engines-models-matrix.svg)

## 1. 支持的模型类别与内置官方模板

| 模型类别 | 代表模型家族 | 推荐推理引擎 | 对应 `/v1/*` 端点 | 典型最低显存 |
| :--- | :--- | :--- | :--- | :--- |
| **通用大语言模型 (LLM)** | Qwen2.5 (7B / 14B / 32B / 72B)、Llama 3.1/3.3、Mistral、Gemma、InternLM | `vllm`、`sglang`、`llamacpp`、`mindie` | `/v1/chat/completions`、`/v1/completions`、`/v1/responses`、`/v1/messages` | 8–160 GB |
| **深度推理模型 (Reasoning)** | DeepSeek-R1 / R1-Distill (14B / 32B / 70B)、DeepSeek-V3、QwQ | `sglang`、`vllm`、`mindie` | `/v1/chat/completions`、`/v1/responses`、`/v1/batches` | 24–640 GB |
| **多模态视觉模型 (VLM)** | Qwen2.5-VL、InternVL2.5、LLaVA、MiniCPM-V | `vllm`、`sglang` | `/v1/chat/completions`（图文）、`/v1/responses` | 16–80 GB |
| **向量嵌入 (Embedding)** | BAAI/bge-m3、bge-large、jina-embeddings-v3、E5、GTE | `kstack-embeddings`、`vllm` | `/v1/embeddings` | 2–8 GB |
| **重排模型 (Rerank)** | BAAI/bge-reranker-v2-m3、Jina/Cohere Reranker | `kstack-embeddings`、`vllm` | `/v1/rerank` | 2–8 GB |
| **语音识别 (ASR)** | OpenAI Whisper Large V3 / Turbo、FunASR | `sglang`、`vllm` | `/v1/audio/transcriptions`（Multipart） | 6–12 GB |
| **语音合成与实时对话 (TTS/RT)** | CosyVoice、Fish-Speech、Kokoro、实时语音大模型 | `vllm`、`sglang` | `/v1/audio/speech`、`/v1/audio/voices`、`/v1/realtime` (`wss://`) | 6–24 GB |
| **图像生成与编辑 (Image)** | FLUX.1-dev、FLUX.1-schnell、SDXL、SD3.5 | `diffusers` | `/v1/images/generations`、`/v1/images/edits` | 16–32 GB |
| **视频生成 (Video)** | Wan2.1、CogVideoX、HunyuanVideo | `diffusers`、自定义镜像 | `/v1/videos`、`/v1/videos/{id}/content`、`/v1/videos/sync` | 24–80 GB |

每个已注册模型都可绑定显式 **推理契约（Inference Contract：`operations_json` / `modalities_json`）**，控制台部署向导、Playground 与网关路由会自动校验模态与接口兼容性。

## 2. 量化格式与自动显存拟合（`model_fit.k`）

部署前，[`src/domain/model_fit.k`](../../src/domain/model_fit.k) 自动结合模型权重大小、精度/量化等级、目标上下文长度（KV Cache）及运行时余量，计算最小所需单卡显存与张量并行度（TP）：

$$\text{VRAM}_{\text{req}} \approx \text{Weight}_{\text{GB}}(\text{参数量}, \text{量化}) + \text{KV}_{\text{GB}}(\text{上下文}, \text{并发}) + \text{RuntimeHeadroom}$$

| 精度 / 量化格式 | 单参数字节数 | 典型适用场景 | 推荐引擎 |
| :--- | :---: | :--- | :--- |
| **BF16 / FP16** | ~2.0 B | H100 / A100 / 昇腾 910B 满精度生产服务 | `vllm`、`sglang`、`mindie`、`diffusers` |
| **FP8 (E4M3)** | ~1.0 B | Hopper / Ada 架构（H100 / H20 / L40S / 4090）高吞吐服务 | `vllm`、`sglang` |
| **INT8 / SmoothQuant** | ~1.0 B | Ampere / 昇腾平衡精度与显存 | `vllm`、`mindie` |
| **AWQ / GPTQ (INT4)** | ~0.55 B | 单卡/双卡高性价比运行 32B–72B 大模型 | `vllm`、`sglang` |
| **GGUF (Q4_K_M / Q8_0)** | ~0.55–1.05 B | Apple Silicon Metal、CPU+GPU 混合、边缘工作站 | `llamacpp` |

`model_fit::plan_fit` 经 **Z3 定理 #13** 数学证明：
- 自动推导满足 `1 <= tp_degree <= gpu_count` 的合法张量并行度，且确保 `headroom_gb >= 0`；
- 结合节点实时硬件探针，自动排除被外部进程占用（`foreign_processes`）或触发致命 XID 隔离的故障卡。

## 3. 多源拉取、断点续传与跨节点分发

KStack 内置 [`model_downloader.k`](../../src/infrastructure/model_downloader.k) 与 [`pull_store.k`](../../src/infrastructure/pull_store.k)，支持四大真实权重源：

1. **HuggingFace Hub（`huggingface`）**：原生 `?blobs=true` 解析、AEAD 加密存储的 `HF_TOKEN` 鉴权、镜像源规则重写与 HTTP 206 Range 断点续传。
2. **魔搭 ModelScope（`modelscope`）**：原生 `&Recursive=True` 目录递归遍历，适配国内集群高速拉取。
3. **企业私有 S3 / 对象存储（`s3`）**：支持鉴权对象拉取与内网高速同步。
4. **直链 URL 与本地存储扫描导入（`url` / `local`）**：支持 `POST /api/v1/storages/{id}/scan` 只读预览与 `POST /api/v1/storages/{id}/import` 一键扫描挂载目录并入库注册。

**分发与安全保障**：
- **跨源 3xx 自动剥离 `Authorization`**：Hub 重定向至第三方 CDN 预签名 URL 时自动剥离鉴权头，防止 Token 泄漏。
- **实时进度、取消与断线清理**：下载落盘 `.part` 临时文件并上报字节进度，取消或断线自动清理残片，支持 HTTP 206 续传（**Z3 定理 #21** 证明 Range 边界安全）。
- **共享存储与节点 P2P 同步**：共享卷直接通过 `model.register_path` RPC 秒级就绪；非共享本地 NVMe 存储自动通过节点间 **P2P 中继（`/api/v1/peer-transfers`）** 分发，并支持远程 `model.evict` RPC 真实释放磁盘空间。
