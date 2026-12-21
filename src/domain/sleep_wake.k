namespace sleep_wake;
import std;

// Pure-K state machine for deployment lifecycle sleep/wake/retire transitions
// (anchored to DeploymentSleepWake.tla).

let ST_STOPPED:  i32 = 0;
let ST_ACTIVE:   i32 = 1;
let ST_SLEEPING: i32 = 2;
let ST_WAKING:   i32 = 3;
let ST_RETIRING: i32 = 4;

fn parse_state(s: const u8[:]) -> i32 {
    if s == "active" || s == "awake" { return ST_ACTIVE; }
    if s == "sleeping" { return ST_SLEEPING; }
    if s == "waking" { return ST_WAKING; }
    if s == "retiring" || s == "deleting" { return ST_RETIRING; }
    return ST_STOPPED;
}

fn state_name(st: i32) -> const u8[:] {
    if st == ST_ACTIVE { return "active"; }
    if st == ST_SLEEPING { return "sleeping"; }
    if st == ST_WAKING { return "waking"; }
    if st == ST_RETIRING { return "retiring"; }
    return "stopped";
}

fn can_sleep(st: i32) -> bool {
    return st == ST_ACTIVE;
}

fn can_wake(st: i32) -> bool {
    return st == ST_SLEEPING;
}

fn can_finish_wake(st: i32) -> bool {
    return st == ST_WAKING;
}

fn can_stop(st: i32) -> bool {
    return st == ST_ACTIVE || st == ST_SLEEPING || st == ST_WAKING;
}

fn can_start(st: i32) -> bool {
    return st == ST_STOPPED || st == ST_SLEEPING;
}

fn can_retire(st: i32) -> bool {
    return st == ST_STOPPED;
}

fn apply_action(cur: i32, action: const u8[:]) -> i32 {
    if cur == ST_RETIRING { return -1; }
    if action == "start" {
        if !can_start(cur) { return -1; }
        return ST_ACTIVE;
    }
    if action == "stop" {
        if !can_stop(cur) { return -1; }
        return ST_STOPPED;
    }
    if action == "sleep" {
        if !can_sleep(cur) { return -1; }
        return ST_SLEEPING;
    }
    if action == "wake" {
        if !can_wake(cur) { return -1; }
        return ST_WAKING;
    }
    if action == "wake_ready" {
        if !can_finish_wake(cur) { return -1; }
        return ST_ACTIVE;
    }
    if action == "restart" {
        if cur != ST_ACTIVE && cur != ST_SLEEPING { return -1; }
        return ST_ACTIVE;
    }
    if action == "retire" {
        if !can_retire(cur) { return -1; }
        return ST_RETIRING;
    }
    return -1;
}

fn valid_schedule_action(action: const u8[:]) -> bool {
    return action == "sleep" || action == "wake" || action == "replicas";
}

fn valid_yield_policy(policy: const u8[:]) -> bool {
    return policy == "none" || policy == "sleep" || policy == "preempt" ||
           policy == "never" || policy == "idle" || policy == "timeslice" ||
           policy == "anytime" || policy == "evict" || policy == "stop" ||
           policy == "yield_on_demand";
}

fn valid_routing_policy(policy: const u8[:]) -> bool {
    return policy == "round_robin" || policy == "least_load" || policy == "prefix_cache" || policy == "pd_disagg" ||
           policy == "least_request" || policy == "prefix_affinity" || policy == "failover";
}

// Fluent deployment lifecycle state machine wrapper.
struct Lifecycle {
    state: i32 = ST_STOPPED,
}

fn label(lc: const Lifecycle&) -> const u8[:] {
    return state_name(lc.state);
}

fn can_apply(lc: const Lifecycle&, action: const u8[:]) -> bool {
    return apply_action(lc.state, action) >= 0;
}

fn transition(lc: Lifecycle&, action: const u8[:]) -> bool {
    let next = apply_action(lc.state, action);
    if next < 0 { return false; }
    lc.state = next;
    return true;
}
