# KStack — 100% 纯 K GPU 算力与 AI 推理平台

**KStack** 是面向生产级异构 GPU 集群与大规模 AI 推理打造的 100% 纯 K 云原生平台，覆盖全模态模型管理、6 大推理引擎容器编排、副本级智能路由与 PD 分离推理、7 厂商加速卡探测、7 大外部 GPU 云与 K8s/Slurm 纳管，并可作为 Go 语言版 KStack 的**零停机无缝替代方案**。

- **三二进制原生 AOT 架构**：`stack-models`（控制面 + `/v1/*` 推理数据面）、`kstack-agent`（节点守护与复用隧道）、`kstack-web`（控制台与安装端点），含全量前端 SPA 的离线发布包仅 **4.9 MB**，60s 混合压测稳态内存 **34.7 MB RSS**。
- **全量零 Stub 对齐**：**505/505 REAL** 真实执行链路（402 控制面路由 + 35 `/v1/*` 数据面端点 + 54 Agent 复用流/RPC + 7 厂商加速卡驱动 + 7 外部 GPU 云），外加 9 项 Kense OS 原生 SSO/RBAC/KAct 承接。
- **形式化与全栈门禁守护**：**86 套 KStack TLA+ 规约**（400 条不变式、351 个负反例）、**48 项 Z3 SMT 边界证明**、**29 项 Tier 1–5 安全对抗测试**、185 个 K 文件 **0 动态 SQL**、以及 **52 路由 / 133 交互组件 100% 实时 Chromium E2E** 零错误通过。

## 核心文档导航

- [文档总览](docs/zh/index.md)
- [快速部署与 Go 版零停机平滑迁移](docs/zh/quickstart.md)
- [系统架构设计](docs/zh/architecture.md)
- [全模态模型生态与显存拟合](docs/zh/models.md)
- [6 大推理引擎与容器编排](docs/zh/engines.md)
- [推理策略、副本路由、PD 分离与弹性调度](docs/zh/strategies.md)
- [OpenAI `/v1/*` 数据面网关](docs/zh/gateway.md)
- [7 厂商加速卡、7 外部云与 K8s/Slurm 异构集群](docs/zh/hardware-and-clouds.md)
- [平台功能全景：OCI、流式存储、观测、终端与插件](docs/zh/features.md)
- [7 张高清矢量架构图解](docs/zh/diagrams.md)
- [形式化验证、安全对抗与性能基准](docs/zh/verification.md)
