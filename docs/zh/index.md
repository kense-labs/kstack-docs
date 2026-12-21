# KStack 官方文档总览

欢迎查阅 **纯 K 版 KStack** 官方技术文档。KStack 基于 K 语言（`klang >= 0.8.3`）与 KBoot 框架构建，将异构 GPU/NPU 算力调度、6 大推理引擎容器编排、全模态 OpenAI `/v1/*` 数据面网关、多云与 HPC 纳管统一为三个零依赖原生 AOT 二进制。

![KStack 全景四层架构](../diagrams/svg/zh/kstack-architecture.svg)

## 推荐阅读路线

| 目标场景 | 推荐入口 | 核心内容 |
| :--- | :--- | :--- |
| **快速部署或替换 Go 版 KStack** | [快速部署与平滑迁移](quickstart.md) | 离线打包 `make package-kstack`、本地 `kact` 全栈运行、`kstack-migrate.sh` 只读影子校验、零停机切流与 30 秒回滚。 |
| **深入理解底层架构** | [系统架构设计](architecture.md) | 四层 DDD 分层、三二进制拓扑、独立 16-Worker SSE 透传池、双协议 Agent Hub（`agent_mux` + Go `yamux` v0）与 SQLite WAL 零动态 SQL 设计。 |
| **规划模型与显存规格** | [全模态模型生态](models.md) | 文本 LLM、深度推理（DeepSeek-R1/QwQ）、多模态 VLM、Embedding/Rerank、语音 ASR/TTS、文生图/视频模型，BF16/FP8/AWQ/GGUF 量化与 `model_fit.k` 显存估算。 |
| **推理引擎选型与编排** | [6 大推理引擎编排](engines.md) | **vLLM**、**SGLang**、**llama.cpp**、**华为昇腾 MindIE**、**kstack-embeddings** 与 **Diffusers** 参数翻译、Ray 多机并行及 Docker/Podman/K3s/KRun 异构设备挂载。 |
| **调优推理延迟与卡利用率** | [推理策略、路由与调度](strategies.md) | 无锁 Round-Robin、Least-Load、4096B HRW 前缀缓存亲和、vLLM & SGLang 双模式 PD 分离、`spread`/`pack`/`dedicated` 放置、10 种 `yield_policy` 抢占让位、Cron 休眠与单飞 Wake-on-Request。 |
| **接入业务与客户端 SDK** | [OpenAI `/v1/*` 数据面](gateway.md) | 35 个推理与批处理端点、真 Chunked SSE、`/v1/responses` & `/v1/messages`、`wss://` Realtime、逐行 Checkpoint 异步 Batch、并发压测与 MCP 工具。 |
| **纳管异构加速卡与多云** | [7 加速卡、7 云与异构集群](hardware-and-clouds.md) | NVML v3 / Metal / ROCm / 昇腾 / 海光 / 昆仑 / PPU；7 大外部 GPU 云；External K8s & Slurm 纳管；IB/RoCEv2 全网状带宽压测。 |
| **生产运维与形式化可信度** | [平台功能全景](features.md) · [形式化验证与基准](verification.md) | OCI v2 校验缓存、O(1) 流式存储、TSDB/OTLP/诊断包、POSIX PTY 终端、流式 AI 诊断助手、插件沙箱、86 套 TLA+ 规约与 48 项 Z3 证明。 |

## 核心生产保障

1. **零 Stub、零降级伪实现**：全部 **505 项** 控制面、数据面、Agent、硬件与云厂商能力均为真实执行链路，不存在改写 DB 状态伪造成功或静态 Mock 返回。
2. **确定性低开销**：无 GC STW 停顿；60s 混合混沌压测（16,430 ops）稳态内存仅 **34.7 MB RSS**；大文件上传固定 **256 KiB** O(1) 内存流式落盘；SSE 网关首包额外开销仅 **1.5 ms**。
3. **数学级并发安全**：**86 套 KStack TLA+ 规约**（400 条不变式、351 个负反例）与 **48 项 Z3 SMT 证明** 覆盖 RBAC 权限格、HTTP Reactor 分离、单飞唤醒、批处理幂等 Checkpoint 与会话围栏。
