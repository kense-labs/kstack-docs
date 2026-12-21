namespace route_selector;
import std;

// Pure-K multi-replica routing policy selector
// (round_robin, least_load, prefix_cache, pd_disagg; anchored to RoutingPolicySelection.tla & Z3).

fn fnv1a_64_u64(data: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    let lim = if data.len < 4096 { data.len } else { 4096 };
    for i in lim {
        h = (h ^ data[i]) * 1099511628211;
    }
    return h;
}

fn fnv1a_64(data: const u8[:]) -> i64 {
    return (fnv1a_64_u64(data) & 9223372036854775807) as i64;
}

// Rendezvous (Highest Random Weight) consistent-hash score for (key_hash, replica_slot).
fn hrw_score(key_hash: u64, slot: i64) -> u64 {
    var x: u64 = key_hash ^ (((slot as u64) + 1) * 11400714819323198485);
    x = (x ^ (x >> 30)) * 13787848793156543929;
    x = (x ^ (x >> 27)) * 10723151780598845931;
    return x ^ (x >> 31);
}

// Always returns an index in [0, count - 1] when count > 0, or -1 when count <= 0.
fn select_replica(policy: const u8[:], count: i64, counter: i64,
                  loads: const i64[:], prefix_key: const u8[:]) -> i64 {
    if count <= 0 { return -1; }
    if count == 1 { return 0; }
    if policy == "least_load" && loads.len >= count {
        var best: i64 = 0;
        for i in count {
            if loads[i] < loads[best] { best = i; }
        }
        return best;
    }
    if policy == "prefix_cache" && prefix_key.len > 0 {
        let kh = fnv1a_64_u64(prefix_key);
        var best: i64 = 0;
        var best_s: u64 = hrw_score(kh, 0);
        for i in count {
            if i == 0 { continue; }
            let sc = hrw_score(kh, i);
            if sc > best_s { best_s = sc; best = i; }
        }
        return best;
    }
    if policy == "pd_disagg" {
        // Prefill-decode split: route long prompts (>=512B) to first half (prefill pool), short decode to second half.
        let split = count / 2;
        let idx_base = if counter >= 0 { counter } else { 0 };
        if prefix_key.len >= 512 {
            return idx_base % split;
        }
        return split + (idx_base % (count - split));
    }
    let c = if counter >= 0 { counter } else { 0 };
    return c % count;
}
