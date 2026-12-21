namespace model_fit;
import std;

// Pure-K domain rules for hardware VRAM sizing, tensor-parallel degree planning,
// and instance lifecycle invariants (anchored to InstanceLifecycle.tla and Z3).

struct FitPlan {
    fits:           bool = false,
    recommended_tp: i64  = 1,
    total_vram_gb:  i64  = 0,
    headroom_gb:    i64  = 0,
}

// Compute minimum power-of-2 tensor-parallel degree in 1..=gpu_count whose combined VRAM
// meets required_gb. Guaranteed no divide-by-zero and bounded in [1, 64].
fn plan_fit(required_gb: i64, per_gpu_gb: i64, gpu_count: i64, out: FitPlan&) -> bool {
    out = FitPlan { .. };
    if required_gb < 1 || required_gb > 16384 || per_gpu_gb < 1 || per_gpu_gb > 2048 || gpu_count < 1 || gpu_count > 64 {
        return false;
    }
    let total = per_gpu_gb * gpu_count;
    out.total_vram_gb = total;
    if total < required_gb {
        out.fits = false;
        out.recommended_tp = gpu_count;
        out.headroom_gb = 0;
        return true;
    }
    var tp: i64 = 1;
    while tp < gpu_count && tp * per_gpu_gb < required_gb {
        tp = tp * 2;
    }
    if tp > gpu_count { tp = gpu_count; }
    out.fits = tp * per_gpu_gb >= required_gb;
    out.recommended_tp = tp;
    out.headroom_gb = (tp * per_gpu_gb) - required_gb;
    return true;
}

// Instance-level lifecycle guard (anchored to InstanceLifecycle.tla).
// Returns next instance state or "" if rejected.
fn next_instance_state(dep_desired: const u8[:], cur_state: const u8[:], op: const u8[:]) -> const u8[:] {
    if dep_desired != "active" { return ""; }
    if op == "restart" {
        if cur_state == "running" || cur_state == "sleeping" || cur_state == "error" { return "running"; }
        return "";
    }
    if op == "sleep" {
        if cur_state == "running" { return "sleeping"; }
        return "";
    }
    if op == "wake" {
        if cur_state == "sleeping" { return "running"; }
        return "";
    }
    return "";
}
