# 6 大推理引擎与容器编排

KStack 不绑定单一推理框架。[`engine_orchestrator.k`](../../src/infrastructure/engine_orchestrator.k) 统一编排 **6 大主流推理引擎**，横跨 Docker、Podman、K3s、KRun 与远程 `kstack-agent` 节点，提供精准的引擎参数翻译、Ray 多机并行与按加速卡厂商自动注入的设备挂载。

![6 大推理引擎统一编排矩阵](../diagrams/svg/zh/engines-models-matrix.svg)

## 1. 六大推理引擎能力对比

| 引擎 | 最佳适用场景 | 核心技术特性 | 并行与扩展能力 | 默认镜像 / 启动器 |
| :--- | :--- | :--- | :--- | :--- |
| **`vllm`** | 通用大语言模型、VLM、高吞吐在线/批量推理 | PagedAttention、连续批处理、FP8/AWQ/GPTQ、自动前缀缓存、`/sleep` 与 `/wake_up`、两阶段 PD 分离 | TP (`--tensor-parallel-size`)、PP、DP、Ray 多节点 (`n_nodes > 1`) | `vllm/vllm-openai:latest` |
| **`sglang`** | 深度推理模型（DeepSeek-R1/V3）、多轮前缀复用、结构化输出、ASR | RadixAttention 树状 KV 缓存、受限解码加速、**Bootstrap Room 并发 PD 分离**、超低首字延迟 | TP (`--tp`)、DP、多机分布式、独立 Prefill/Decode 池 | `lmsysorg/sglang:latest` |
| **`llamacpp`** (`llama.cpp`) | 边缘节点、Apple Metal、GGUF 低显存部署、CPU+GPU 混算 | 零 Python 依赖、亚秒级冷启动、Q4_K_M / Q8_0 极致显存压缩 | `--ctx-size`、层卸载、多卡切分 | `ghcr.io/ggerganov/llama.cpp:server` |
| **`mindie`** | 华为昇腾 910B / 910C NPU 集群 | 原生 CANN 与昇腾算子图优化、独立启动参数（零 vLLM 参数污染） | 昇腾多卡 TP/DP、自动挂载 `/dev/davinci*` | `swr.cn-south-1.myhuaweicloud.com/ascendhub/mindie:latest` |
| **`kstack-embeddings`** | 高 QPS 知识库检索（`bge-m3`）与精排（`bge-reranker-v2-m3`） | 极低内存开销、CPU/Metal/CUDA 通用、原生对接 `/v1/embeddings` 与 `/v1/rerank` | 多副本水平扩展 | 内置 / `kstack-embeddings` |
| **`diffusers`** | 文生图（`FLUX.1`、`SDXL`）、图像编辑与视频生成 | 扩散模型推理服务，原生对接 `/v1/images/*` 与 `/v1/videos/*` | 多副本水平扩展 | `kstack/diffusers-server:latest` |

## 2. 无污染的引擎参数编译

多引擎平台常见隐患是将 vLLM 参数误传给 llama.cpp 或 MindIE 导致容器启动崩溃。KStack 严格按引擎规范翻译 `quick_params`、`extra_args` 与 `n_nodes`：

- **vLLM**：自动生成 `--tensor-parallel-size <tp>`、`--max-model-len <ctx>`、`--served-model-name`；当 `n_nodes > 1` 时自动注入 `--distributed-executor-backend ray` 并拼接用户 `extra_args`。
- **SGLang**：精准映射 `--tp <tp>` 与 `--context-length <ctx>`，在 PD 分离模式下配置 Prefill/Decode 角色与 Bootstrap 端口。
- **llama.cpp**：自动归一化 `llama.cpp` / `llamacpp`，上下文映射为 `--ctx-size <ctx>`，绝不混入 vLLM 专有参数。
- **华为昇腾 MindIE**：走独立 MindIE 参数与环境变量组装管线，零参数污染。

## 3. 按加速卡厂商自动设备挂载

`engine_orchestrator.k` 读取目标节点的真实硬件探测结果，在 Docker、Podman、K3s Pod 与 KRun 沙箱中自动挂载对应加速设备：

| 加速卡厂商 | 容器 / Pod 自动挂载设备 |
| :--- | :--- |
| **NVIDIA CUDA** | `--gpus device=<自动选卡位掩码>` / `NVIDIA_VISIBLE_DEVICES`（严格避开外部占卡与 XID 隔离卡） |
| **AMD ROCm / 海光 DCU** | `--device /dev/kfd --device /dev/dri` + ROCm 可见卡索引 |
| **华为昇腾 NPU** | `--device /dev/davinci0`、`/dev/davinci_manager`、`/dev/devmm_svm`、`/dev/hisi_hdc` |
| **Apple Metal** | 宿主机原生 Metal 加速执行环境 |

在 **K3s / Kubernetes** 编排路径下，KStack 自动将权重存储目录以 `hostPath` 卷挂载入 Pod Manifest，引擎容器直接零拷贝读取预分发权重。

## 4. 实例收敛、真实探活与滚动更新

1. **拒绝伪造健康状态**：新拉起的实例初始状态一律标记为 **`starting`**，绝不跳过探活直接标 `healthy`；后台 `probe_and_recover_unhealthy` 持续轮询引擎 `health_path`（默认 `/health`），收到真实 HTTP 200 后才接入流量。
2. **崩溃自愈与镜像滚动替换**：`reconcile_deployment_replicas` 持续比对期望副本数、镜像版本与活跃实例，自动重建 `stopped`/`failed` 崩溃副本，并在部署镜像更新时自动滚动替换旧镜像实例。
3. **无残留彻底清理**：`terminate_deployment_processes` 在停止/删除部署时，即使本地 `pid == 0` 也会彻底清理 `docker` / `podman` / `k3s` / `krun` 与 `remote_*` 远程容器，杜绝显存泄漏与僵尸进程。
