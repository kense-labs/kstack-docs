# 7 厂商加速卡、7 外部云、K8s/Slurm 与 RDMA 网络实测

KStack 通过统一硬件探测层与真实协议驱动，将异构 GPU/NPU/DCU/XPU/PPU 加速卡、7 大外部 GPU 云、外部 Kubernetes/Slurm HPC 集群以及 InfiniBand/RoCEv2 高速互联纳入同一套控制面。

![7 加速卡、7 云与异构集群纳管](../diagrams/svg/zh/hardware-clouds-hetero.svg)

## 1. 七大厂商硬件加速卡驱动（`accelerator_probe.k` & `gpu_probe.k`）

| 厂商 / 芯片架构 | 底层探测实现 | 采集指标与健康巡检能力 |
| :--- | :--- | :--- |
| **NVIDIA CUDA (NVML v3)** | 直连 `libnvidia-ml.so.1` FFI（v3 32B 步长）+ `dmesg` 扫描 | GPU 利用率、显存占用/总量、温度、功耗、规范化 `.0` PCI 总线 ID、NVLink 拓扑、MIG 实例枚举、外部占卡进程（`foreign_processes`）、致命 XID 自动隔离 |
| **Apple Silicon Metal** | macOS 原生 `Metal.framework` FFI | 芯片型号、统一内存容量与实时状态探测 |
| **AMD ROCm** | 表头感知 `rocm-smi` CSV 解析 + `/sys/class/drm/card*/device` sysfs 回退 | 利用率、显存、温度、功耗、PCI 拓扑，自动挂载 `/dev/kfd` 与 `/dev/dri` |
| **华为昇腾 NPU** | 双行表格式 `npu-smi info` 解析器 | 芯片型号、HBM 占用/总量、AI Core 利用率、温度、功耗，自动映射 `/dev/davinci*` |
| **海光 DCU** | `hy-smi` 解析器（含 MiB 单位换算） | 利用率、显存、温度、功耗，兼容 ROCm 设备节点挂载 |
| **百度昆仑 XPU** | XML `<xpu>` 精准节点解析（`xpu-smi`） | XPU 利用率、显存、温度、功耗 |
| **平头哥 PPU** | `ppu-smi` 解析器（`utilization.ppu` / `temperature.ppu`） | PPU 利用率、显存、温度、功耗 |

下线或拔出的旧卡会在同步周期自动清理，触发致命 XID 的故障卡会被调度器自动隔离（**Z3 定理 #37** 证明故障卡与外部占卡绝不被选中）。

## 2. 七大外部 GPU 云厂商原生协议对接（`cloud_providers.k`）

全部 7 家云厂商均采用真实 HTTP / GraphQL / 签名协议实现，凭据统一经 **AEAD 落盘加密**（`enc:k1:`，兼容解密 Go `enc:v1:`），支持 `valid_ext_id` URL 注入防护、RFC 3986 编码与 `PUT /providers/{id}` 密钥保留：

| 云厂商 | 协议实现亮点 | 支持生命周期动作 |
| :--- | :--- | :--- |
| **阿里云 (Aliyun)** | 签名 OpenAPI（停机默认 `StoppedMode=KeepCharging`） | GPU 实例同步、开机/停机/重启、变更规格、自动安装 Agent |
| **AutoDL** | 鉴权 JSON API + HTTP 200 错误信封校验 | 实例同步、电源控制、SSH 自动部署 Agent |
| **优云智算 (CompShare)** | 鉴权 JSON API + HTTP 200 错误信封校验 | 实例同步、电源控制、SSH 自动部署 Agent |
| **DigitalOcean** | REST v2 自动过滤非 GPU 普通 CPU Droplet，规范电源请求体 | GPU Droplet 同步、电源控制、变更规格、Agent 安装 |
| **RunPod** | GraphQL API + `runtime.ports` 精确解析 SSH 映射端口 | Pod 同步、开关机/销毁（对不支持的 resize 返回 `400`） |
| **Vast.ai** | REST API，强制 `offer_id` Fail-Closed 校验与 `success:false` 检查 | 实例同步、显式 `offer_id` 创建、开关机（resize 返回 `400`） |
| **ZStack 私有云** | FIPS 180-4 SHA-512 登录鉴权 + HTTP 202 异步 Job 轮询 | GPU 虚机同步、电源控制、规格变更、Agent 安装 |

## 3. 外部 Kubernetes 与 Slurm HPC 集群纳管（`hetero_clusters.k`）

- **外部 Kubernetes（`/api/v1/kube/clusters`、`/kube/manifest.yaml`、`/kube/enroll`）**：
  - 支持导出 Manifest 或直接对外部 K8s API 执行幂等 `/apply` 与 `/remove`；
  - `/apply` 按序创建 **Namespace -> Secret `kstack-agent-token`（`409 -> PUT`）-> 通过 `secretKeyRef` 引用密文的 DaemonSet（`409 -> PUT`）**，严禁将 `enroll_token` 明文写入 Pod 环境变量，且 `GET /kube/clusters` 自动脱敏；
  - `/remove` 同步清理 DaemonSet 与 Secret（`404 -> 200`）。
- **Slurm HPC（`/api/v1/slurm/clusters`、`/slurm/setup.sh`、`/slurm/check.sh`、`/slurm/enroll`）**：
  - 生成部署/自检脚本，支持 SSH 远程应用与 `?action=remove` 移除，持续接收认证 GPU 节点可用性上报（`slurm_unavailable`）。

## 4. 物理网卡、RDMA 拓扑发现与全网状实测（`network_bench.k`）

- **物理 NIC 与 IB/RoCEv2 发现**：自动过滤 Linux 虚拟网卡（`lo`、`veth*`、`docker*`、`br-*` 等），完整枚举 `/sys/class/infiniband` 下全部 HCA 端口（`ports/*`）与 RoCEv2 GID 索引。
- **多节点全网状实测（Fail-Closed）**：`POST /api/v1/networks/{id}/tests` 对集群全部节点对（`0 <= i < j < N`，最多 28 对）执行真实跨节点 TCP/RDMA 带宽与延迟压测，每次使用独立端口并在结束后通过 `rdma.bench.stop` RPC 清理；对端不可达时严格返回 `502`，绝不回退为伪造的本机回环带宽。
