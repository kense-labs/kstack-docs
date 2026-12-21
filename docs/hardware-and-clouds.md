# 7 Accelerator Vendors, 7 Cloud Providers, K8s/Slurm & RDMA

KStack abstracts heterogeneous silicon, multi-cloud GPU capacity, external Kubernetes/Slurm clusters, and high-speed InfiniBand/RoCEv2 interconnects behind one unified control plane.

![7 Accelerators, 7 Clouds & Hetero Clusters](diagrams/svg/hardware-clouds-hetero.svg)

## 1. Seven Hardware Accelerator Drivers (`accelerator_probe.k` & `gpu_probe.k`)

| Vendor / Stack | Driver Mechanism | Collected Telemetry & Health Signals |
| :--- | :--- | :--- |
| **NVIDIA CUDA (NVML v3)** | Direct `libnvidia-ml.so.1` FFI (v3 32B struct stride) + `dmesg` scanner | GPU utilization, VRAM used/total, temperature, power draw, PCIe bus ID (`.0` normalized), NVLink topology, MIG instances, external compute processes (`foreign_processes`), fatal XID quarantine |
| **Apple Silicon Metal** | Native macOS `Metal.framework` FFI | Device name, unified memory capacity, active telemetry on macOS ARM64 hosts |
| **AMD ROCm** | Header-aware `rocm-smi` CSV parser + `/sys/class/drm/card*/device` sysfs fallback | GPU utilization, VRAM, temperature, power, PCI topology, `/dev/kfd` & `/dev/dri` mount discovery |
| **Huawei Ascend NPU** | Two-line `npu-smi info` parser | NPU chip model, HBM used/total, AI Core utilization, temperature, power, `/dev/davinci*` mapping |
| **Hygon DCU** | `hy-smi` parser with MiB unit scaling | DCU utilization, VRAM, temperature, power, ROCm-compatible device nodes |
| **Baidu Kunlun XPU** | XML `<xpu>` / `<xpu ...>` parser (`xpu-smi`) | XPU utilization, memory, temperature, power |
| **T-Head PPU** | `ppu-smi` parser (`utilization.ppu` / `temperature.ppu`) | PPU utilization, memory, temperature, power |

Stale GPU records from removed or offline cards are automatically pruned during telemetry sync, and fatal XID cards are fenced out of scheduling (**Z3 proof #37**).

## 2. Seven External GPU Cloud Providers (`cloud_providers.k`)

All 7 cloud drivers implement real HTTP/GraphQL/signed vendor APIs with **AEAD encryption at rest** (`enc:k1:` / Go `enc:v1:`), strict `valid_ext_id` URL-injection protection, RFC 3986 encoding, and `PUT /providers/{id}` secret preservation:

| Provider | Protocol Highlights | Supported Operations |
| :--- | :--- | :--- |
| **Aliyun (Alibaba Cloud)** | Signed OpenAPI (`StoppedMode=KeepCharging`) | Sync GPU ECS instances, start/stop/reboot, resize, auto-agent install |
| **AutoDL** | Authenticated JSON API + HTTP-200 error envelope validation | Sync instances, power control, SSH agent install |
| **CompShare** | Authenticated JSON API + HTTP-200 error envelope validation | Sync instances, power control, SSH agent install |
| **DigitalOcean** | REST v2 (`droplets`) filtering GPU droplets only; clean power actions | Sync GPU droplets, power control, resize, SSH agent install |
| **RunPod** | GraphQL API + `runtime.ports` SSH mapping extraction | Sync pods, start/stop/terminate (rejects unsupported resize with `400`) |
| **Vast.ai** | REST API with fail-closed `offer_id` check & `success:false` inspection | Sync instances, create (`offer_id` required), power control (rejects resize `400`) |
| **ZStack** | FIPS 180-4 SHA-512 session login + HTTP 202 async job polling | Sync GPU VMs, power control, resize, SSH agent install |

## 3. External Kubernetes & Slurm HPC Enrollment (`hetero_clusters.k`)

- **External Kubernetes (`/api/v1/kube/clusters`, `/kube/manifest.yaml`, `/kube/enroll`)**:
  - Generates complete YAML manifests and supports direct idempotent `/apply` and `/remove` against live Kubernetes API servers.
  - `/apply` creates **Namespace -> Secret `kstack-agent-token` (`409 -> PUT`) -> DaemonSet referencing `secretKeyRef` (`409 -> PUT`)** — enrollment tokens are **never** placed in plaintext Pod env specs and are redacted from `GET /kube/clusters`.
  - `/remove` cleanly deletes both DaemonSet and Secret (`404 -> 200`).
- **Slurm HPC (`/api/v1/slurm/clusters`, `/slurm/setup.sh`, `/slurm/check.sh`, `/slurm/enroll`)**:
  - Generates node setup/check scripts, validates enrollment tokens, supports SSH apply/remove (`?action=remove`), and ingests authenticated GPU-node availability reports (`slurm_unavailable`).

## 4. Network Topology & Multi-Node RDMA / TCP Mesh Benchmarks (`network_bench.k`)

- **Physical NIC & RDMA Discovery**: Automatically filters Linux virtual interfaces (`lo`, `veth*`, `docker*`, `br-*`, etc.) and enumerates **all** InfiniBand HCA ports (`ports/*`) and RoCEv2 GID indices from `/sys/class/infiniband`.
- **Fail-Closed Multi-Node Mesh Benchmarking**: `POST /api/v1/networks/{id}/tests` runs real pairwise benchmarks across **all** node pairs (`0 <= i < j < N`, up to 28 pairs) using per-run RDMA ports and `rdma.bench.stop` cleanup. Multi-node tests strictly fail closed (`502`) when peers are unreachable — never fabricating loopback bandwidth numbers.
