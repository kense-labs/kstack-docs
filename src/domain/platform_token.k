namespace platform_token;
import std;
import kboot_auth;

// Pure-K domain rules for personal platform management tokens (`kpt-kstack-...`)
// (anchored to PlatformTokenLifecycle.tla).

struct TokenRecord {
    prefix:      u8[..23]  = "",
    secret_hash: u8[..64]  = "",
    subject:     u8[..64]  = "",
    scope:       u8[..127] = "",
    expires_ms:  i64       = 0, // 0 = no expiry
    revoked:     bool      = false,
}

fn is_token_bearer(auth_hdr: const u8[:]) -> bool {
    return starts_with(auth_hdr, "Bearer kpt-kstack-") || starts_with(auth_hdr, "Bearer gwp_");
}

fn extract_prefix(raw: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if starts_with(raw, "kpt-kstack-") {
        if raw.len < 19 { return false; }
        out.append(raw[..19]);
        return true;
    }
    if starts_with(raw, "gwp_") {
        if raw.len < 12 { return false; }
        out.append(raw[..12]);
        return true;
    }
    return false;
}

fn hash_secret(raw: const u8[:], out_hex: u8[>..]&) {
    out_hex.clear();
    kboot_auth::sha256_hex(raw, out_hex);
}

fn verify(rec: const TokenRecord&, raw: const u8[:], req_scope: const u8[:], now_ms: i64) -> i32 {
    if rec.revoked { return 401; }
    if rec.expires_ms > 0 && now_ms >= rec.expires_ms { return 401; }
    if rec.secret_hash.len != 64 || raw.len < 12 { return 401; }
    var actual: u8[>..] = [];
    hash_secret(raw, actual);
    if !kboot_auth::ct_eq(rec.secret_hash[..], actual[..]) { return 401; }
    if rec.scope.len == 0 { return 403; }
    if rec.scope[..] == "admin" { return 200; }
    if rec.scope[..] == req_scope { return 200; }
    if req_scope == "read" && rec.scope[..] == "write" { return 200; }
    return 403;
}
