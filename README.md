# KStack — Pure-K GPU Compute & AI Inference Platform

**KStack** is a 100% Pure-K GPU compute scheduler, multi-engine inference orchestrator, and OpenAI-compatible multi-modal AI gateway engineered as a drop-in, formally verified replacement for Go KStack.

- **Three native AOT binaries**: `stack-models` (control & data plane), `kstack-agent` (node daemon), `kstack-web` (console & installer) — packaged together with the console SPA in **4.9 MB**.
- **Zero-stub parity**: **505/505 REAL** endpoints (402 control plane, 35 `/v1/*` data plane, 54 agent streams/RPCs, 7 accelerator drivers, 7 cloud providers) plus 9 Kense-native integrations.
- **Formally verified**: **86 KStack TLA+ specs** (400 invariants, 351 negative counterexamples), **48 Z3 SMT proofs**, **29 Tier 1–5 hardening checks**, and **100% live Chromium E2E** (52 routes, 133 interactive components, 77 DTO validators).

## Documentation Map

- [Documentation Index](docs/index.md)
- [Quick Start & Zero-Downtime Go Cutover](docs/quickstart.md)
- [System Architecture Design](docs/architecture.md)
- [Model Ecosystem & VRAM Fitting](docs/models.md)
- [6 Inference Engines & Container Orchestration](docs/engines.md)
- [Inference Strategies, Routing, PD Disaggregation & Scheduling](docs/strategies.md)
- [OpenAI `/v1/*` Data Plane Gateway](docs/gateway.md)
- [7 Accelerator Vendors, 7 Cloud Providers & K8s/Slurm](docs/hardware-and-clouds.md)
- [Platform Capabilities: Storage, OCI, Observability, PTY & Plugins](docs/features.md)
- [7 Vector Architecture Diagrams](docs/diagrams.md)
- [Formal Verification, Security & Benchmarks](docs/verification.md)
