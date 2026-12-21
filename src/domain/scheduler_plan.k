namespace scheduler_plan;
import std;

// Pure-K domain scheduler: placement policy selection (balanced/spread/pack/dedicated)
// and VRAM yield victim selection (anchored to SchedulerPlacementAndYield.tla & Z3).

struct NodeCand {
    node_id:           i64  = 0,
    online:            bool = false,
    paused:            bool = false,
    free_vram_gb:      i64  = 0,
    total_vram_gb:     i64  = 0,
    running_instances: i64  = 0,
}

struct YieldCand {
    dep_id:          i64      = 0,
    active:          bool     = false,
    yield_policy:    u8[..15] = "none",
    vram_gb:         i64      = 0,
    priority_weight: i32      = 50,
}

fn eligible(n: const NodeCand&, req_vram_gb: i64, dedicated: bool) -> bool {
    if !n.online || n.paused || req_vram_gb < 0 || n.free_vram_gb < req_vram_gb { return false; }
    if dedicated && n.running_instances > 0 { return false; }
    return true;
}

fn is_eligible(n: const NodeCand&, req_vram_gb: i64, dedicated: bool) -> bool {
    return eligible(n, req_vram_gb, dedicated);
}

fn can_yield_for(c: const YieldCand&, deficit_gb: i64) -> bool {
    let yp = c.yield_policy[..];
    return c.active && (yp == "sleep" || yp == "preempt") && c.vram_gb >= deficit_gb;
}

// Returns best index in `nodes`, or -1 if no eligible node exists.
fn pick_node(policy: const u8[:], req_vram_gb: i64, nodes: const NodeCand[:]) -> i64 {
    let ded = policy == "dedicated";
    var best: i64 = -1;
    for i in nodes.len {
        if !eligible(nodes[i], req_vram_gb, ded) { continue; }
        if best < 0 {
            best = i;
            continue;
        }
        let cur = nodes[i];
        let prev = nodes[best];
        if policy == "spread" {
            if cur.running_instances < prev.running_instances ||
               (cur.running_instances == prev.running_instances && cur.free_vram_gb > prev.free_vram_gb) {
                best = i;
            }
        } else if policy == "pack" {
            // Bin-packing: pick tightest eligible fit (least remaining free VRAM) to leave large GPUs unfragmented.
            if cur.free_vram_gb < prev.free_vram_gb ||
               (cur.free_vram_gb == prev.free_vram_gb && cur.running_instances > prev.running_instances) {
                best = i;
            }
        } else {
            // balanced / dedicated: prefer highest free VRAM, tie-break by fewest instances.
            if cur.free_vram_gb > prev.free_vram_gb ||
               (cur.free_vram_gb == prev.free_vram_gb && cur.running_instances < prev.running_instances) {
                best = i;
            }
        }
    }
    return best;
}

// Select lowest-priority yieldable active deployment that frees enough VRAM (free + victim >= req).
// Never yields deployments with yield_policy == "none" or inactive deployments.
fn select_yield_victim(req_vram_gb: i64, free_vram_gb: i64, cands: const YieldCand[:]) -> i64 {
    if req_vram_gb <= free_vram_gb { return -1; }
    let deficit = req_vram_gb - free_vram_gb;
    var best: i64 = -1;
    for i in cands.len {
        let c = cands[i];
        if !c.can_yield_for(deficit) { continue; }
        if best < 0 || c.priority_weight < cands[best].priority_weight ||
           (c.priority_weight == cands[best].priority_weight && c.vram_gb < cands[best].vram_gb) {
            best = i;
        }
    }
    return best;
}
