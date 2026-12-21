# Formal Verification, Security Hardening & Benchmarks

KStack treats production correctness as an automated, fail-closed engineering gate — combining **TLC TLA+ model checking**, **Z3 SMT proofs**, **adversarial security suites**, **Go vs Pure-K dual-track contract testing**, **60s chaos soak**, and **100% live Chromium browser E2E**.

![Formal Verification Matrix](diagrams/svg/formal-verification-matrix.svg)

## 1. Formal Verification Summary

| Verification Layer | Tool / Gate | Verified Coverage |
| :--- | :--- | :--- |
| **TLA+ Model Checking** | `scripts/model-check.sh` (TLC 2.19) | **86 KStack TLA+ specs**, **400 checked invariants**, **351 KStack negative counterexamples** (359 repo-wide models, 986 repo-wide counterexamples — 0 failures) |
| **Z3 SMT Boundary Proofs** | `scripts/verify_stack_runtime.py` | **48 Z3 SMT proofs** covering VRAM fit, SSRF IPv4/IPv6 fence, RBAC lattice, platform token lattice, HTTP 206 Range, 16 MiB parked arena, and batch checkpoint idempotency |
| **Formal Traceability Gate** | `scripts/check-kstack-formal-traceability.py` | **86/86 `.tla` + `.cfg`**, **40 source-anchored specs** — **100% traced** |

### Highlighted Source-Anchored TLA+ Specs (Inspect In-Site)

- [`KStackRbacAdminBoundary.tla`](../specs/tla/KStackRbacAdminBoundary.tla) — Fail-closed RBAC admin boundary & `read < write < admin` platform token scope lattice
- [`HttpDetachTidSafety.tla`](../specs/tla/HttpDetachTidSafety.tla) & [`HttpReactorDetachSafety.tla`](../specs/tla/HttpReactorDetachSafety.tla) — `(tid, fd)` ownership preventing double-close and cross-connection bleed
- [`WakeSingleFlightWaiters.tla`](../specs/tla/WakeSingleFlightWaiters.tla) & [`ReplicaHealthRecovery.tla`](../specs/tla/ReplicaHealthRecovery.tla) — Single-flight Wake-on-Request, waiter-safe timeout reversion, and no post-send POST replay
- [`BatchCheckpointIdempotency.tla`](../specs/tla/BatchCheckpointIdempotency.tla) — Crash-safe JSONL checkpointing with zero duplicate line execution
- [`AgentHubSessionFencing.tla`](../specs/tla/AgentHubSessionFencing.tla) & [`EventBusReserveSlot.tla`](../specs/tla/EventBusReserveSlot.tla) — Stale session fencing, 256 KiB yamux flow window, and bounded SSE slots

## 2. Production Hardening & Security Gates

| Suite | Command | Result |
| :--- | :--- | :--- |
| **Zero-Dynamic-SQL Static Gate** | `python3 -B scripts/check-kstack-sql-safety.py` | **185 K files scanned, 0 dynamic SQL interpolations** |
| **Tier 1–5 Adversarial Hardening** | `python3 -B scripts/check-kstack-prod-hardening.py` | **29/29 PASS** (RBAC, token lattice, settings allowlist, SSRF DNS rebind, AEAD crypto, O(1) upload & 206/416, restricted API keys, cloud ext_id guard, systemd audit) |
| **Security Boundary Fuzzing** | `python3 -B scripts/check-kstack-security-fuzz.py` | **5/5 suites (50+ adversarial vectors) PASS** |

## 3. End-to-End, Dual-Track, Chaos & Performance Benchmarks

| Verification Suite | Scope | Measured Result |
| :--- | :--- | :--- |
| **Live Chromium 100% E2E** (`check-kstack-full.py` + `check-kstack-e2e-100pct.py`) | Real KAuth + KPolicy + KStack + `kstack-agent` + PTY + SSE Playground | **52/52 routes (100%)**, **133/133 components (100%)**, **77/77 DTO validators**, 827 API calls, 243 UI clicks, **0 errors** |
| **Full Backend Matrix** (`check-kstack-full-matrix.py`) | Every route, `/v1/*` endpoint & agent RPC/stream | **402/402 CP + 35/35 `/v1/*` + 54/54 Agent (100%) PASS** |
| **Go vs Pure-K Dual-Track** (`check-kstack-dual-track.py`) | Live schema & status parity against Go KStack | **9/9 sections PASS** (93 GET + 29 `/v1/*` + 21 List + 17 Detail, 0 Go-only keys missing) |
| **Go Interop & Live Cutover** (`check-kstack-go-agent-interop.py`, `check-kstack-live-migration.py`) | Mixed Go `yamux` v0 fleet + shadow-verify + cutover + rollback | **5/5 interop PASS** · **8/8 live migration & rollback PASS** |
| **High-Scale Perf & 100-Way WAL** (`check-kstack-perf.py`) | 50 nodes / 400 GPUs / 80 deployments / 10k requests / 10k logs | **5/5 PASS**: 13/13 `USING INDEX`, p50 **0.5–5.0 ms**, SSE overhead **1.5 ms**, 100/100 WAL **0 `SQLITE_BUSY`** |
| **Chaos & 60s Mixed Soak** (`check-kstack-chaos.py`, `check-kstack-soak.py`) | 60s mixed load, 24 concurrent SSE + 8 abrupt RSTs, 4 agents + mid-flight SIGKILL | **16,430 ops OK, 0 errors, 0 FD leak**, steady RSS **34.7 MB** |

See the complete 514-item route & protocol ledger in [PARITY_MATRIX.md](../PARITY_MATRIX.md).
