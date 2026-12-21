namespace model_downloader;
import std;
import os;
import json;
import ffi;
import kboot_ddd;
import kboot_orm;
import kboot_http;
import src.domain.storage_path;
import .platform_store;
import .pull_store;
import .upstream_client;
import .event_bus;
import .agent_hub;

// Infrastructure Layer: Real Model Artifact Downloader (HuggingFace / ModelScope / URL / S3)
// with HTTP Range Resume, Streaming SHA-256 Verification, Live Cancellation, Progress Events,
// Real Local Metadata Scanner, Cross-Storage Copy, and Node Distribution.

struct DlWorkerCfg {
    db_path: u8[..511] = "",
}

var g_mdl_started: u64 = 0;
var g_mdl_ahub:    u64 = 0;

fn set_agent_hub(ahub: u64) {
    g_mdl_ahub = ahub;
}

fn default_models_root(out: u8[>..]&) {
    out.clear();
    if env("KSTACK_MODELS_DIR", out) && out.len > 0 { return; }
    if env("KSTACK_RUNTIME_DIR", out) && out.len > 0 {
        out.append("/models");
        return;
    }
    var td: u8[>..] = [];
    if temp_dir(td) && td.len > 0 {
        out.append(td[..]);
        if out[out.len - 1] != '/' { out.push('/'); }
        out.append("kstack-models");
    } else {
        out.append("/tmp/kstack-models");
    }
}

fn sanitize_slug(src: const u8[:], out: u8[>..]&) {
    out.clear();
    for i in src.len {
        let c = src[i];
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' {
            out.push(c);
        } else {
            out.push('-');
        }
    }
    if out.len == 0 { out.append("model"); }
    // Prevent dot-only segments
    if out[..] == "." || out[..] == ".." { out.clear(); out.append("model"); }
}

fn storage_mount_of(db: const kboot_orm::Db&, storage_id: i64, out: u8[>..]&) -> bool {
    out.clear();
    if storage_id > 0 {
        let st, err = kboot_orm::db_prepare(db, "SELECT mount_path FROM kstack_storage_meta WHERE storage_id=? LIMIT 1");
        if !kboot_ddd::is_err(err) {
            defer kboot_orm::sqlite_finalize(st);
            if kboot_orm::sqlite_bind_int(st, 1, storage_id) == 0 && kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
                kboot_orm::stmt_text(st, 0, out);
            }
        }
    }
    if out.len == 0 || out[..] == "/var/lib/kstack/models" {
        // If configured mount does not exist / is default uncreated path, use writable runtime models dir.
        if out.len == 0 || !is_dir(out[..]) {
            default_models_root(out);
            pull_store::ensure_parent_dirs(str(out[..], "/x")[..]);
        }
    }
    return out.len > 0;
}

fn parse_config_json_file(cfg_path: const u8[:], arch_out: u8[>..]&, dtype_out: u8[>..]&, ctx_out: i64&) -> bool {
    var raw: u8[>..] = [];
    if !read_file(cfg_path, raw) || raw.len == 0 { return false; }
    var jn: json::Node[>..] = []; var ja: u8[>..] = [];
    let root, je = json::parse(raw[..], jn, ja);
    if je.len > 0 { return false; }
    let archs = json::member(root, "architectures");
    if archs != null && archs.first != null {
        let a, ok = json::as_string(archs.first);
        if ok && a.len > 0 {
            var tmp_a: u8[>..] = []; tmp_a.append(a);
            arch_out.clear(); arch_out.append(tmp_a[..]);
        }
    } else {
        var mt: u8[>..] = []; platform_store::jstr(root, "model_type", "", mt);
        if mt.len > 0 { arch_out.clear(); arch_out.append(mt[..]); }
    }
    var dt: u8[>..] = []; platform_store::jstr(root, "torch_dtype", "", dt);
    if dt.len == 0 { platform_store::jstr(root, "dtype", "", dt); }
    if dt.len > 0 { dtype_out.clear(); dtype_out.append(dt[..]); }
    let mpe = platform_store::ji64(root, "max_position_embeddings", 0);
    if mpe > 0 { ctx_out = mpe; }
    else {
        let nctx = platform_store::ji64(root, "n_ctx", 0);
        if nctx > 0 { ctx_out = nctx; }
    }
    return true;
}

fn scan_dir_stats(dir_path: const u8[:], total_bytes: i64&, file_count: i64&, has_gguf: bool&) -> bool {
    total_bytes = 0; file_count = 0; has_gguf = false;
    var ents: os::DirEntry[>..] = [];
    if !os::read_dir(dir_path, ents) { return false; }
    for i in ents.len {
        let nm = ents[i].name[..];
        if nm.len == 0 || nm[0] == '.' { continue; }
        let full = str(dir_path, "/", nm);
        let st, ok = os::lstat(full[..]);
        if !ok { continue; }
        if st.kind == 1 {
            file_count += 1;
            total_bytes += st.size;
            if ends_with(nm, ".gguf") { has_gguf = true; }
        }
    }
    return true;
}

// Real local model preview: inspects actual directory on disk + parses config.json!
fn preview_local(dir_path: const u8[:], out: u8[>..]&) -> i32 {
    if dir_path.len == 0 || !is_dir(dir_path) {
        out.append("{\"error\":\"local directory not found\"}");
        return 404;
    }
    var total_b: i64 = 0; var fcnt: i64 = 0; var is_gguf = false;
    let _ = scan_dir_stats(dir_path, total_b, fcnt, is_gguf);
    var arch: u8[>..] = []; var dtype: u8[>..] = []; var ctx: i64 = 0;
    let cfg_p = str(dir_path, "/config.json");
    let _ = parse_config_json_file(cfg_p[..], arch, dtype, ctx);
    if arch.len == 0 { arch.append(if is_gguf { "gguf" } else { "unknown" }); }
    if dtype.len == 0 { dtype.append("bfloat16"); }
    // Basename as suggested name
    var last_sl: i64 = -1;
    for i in dir_path.len { if dir_path[i] == '/' && i + 1 < dir_path.len { last_sl = i; } }
    let base = if last_sl >= 0 { dir_path[last_sl + 1..] } else { dir_path };
    out.append("{\"name\":"); json::format_string(out, base);
    out.append(",\"path\":"); json::format_string(out, dir_path);
    out.append(",\"format\":"); json::format_string(out, if is_gguf { "gguf" } else { "transformers" });
    out.append(",\"architecture\":"); json::format_string(out, arch[..]);
    out.append(",\"dtype\":"); json::format_string(out, dtype[..]);
    format(out, ",\"context_length\":", ctx, ",\"weight_bytes\":", total_b, ",\"file_count\":", fcnt, "}");
    return 200;
}

fn preview_url(db: const kboot_orm::Db&, url: const u8[:], out: u8[>..]&) -> i32 {
    if url.len == 0 { return 400; }
    var auth_h: u8[>..] = [];
    let _ = pull_store::resolve_auth_header(db, url, auth_h);
    var rh: u8[>..] = []; var rb: u8[>..] = [];
    let sc = pull_store::http_request(db, "HEAD", url, auth_h[..], "", 8000, rh, rb);
    if sc < 200 || sc >= 400 {
        format(out, "{\"ok\":false,\"status_code\":", if sc > 0 { sc } else { 0 }, ",\"weight_bytes\":0}");
        return 200;
    }
    var cl_s: u8[>..] = []; var ar_s: u8[>..] = [];
    var sz: i64 = 0;
    if upstream_client::find_header_val(rh[..], "Content-Length", cl_s) {
        let v, ok = parse_int(cl_s[..], 10);
        if ok && v >= 0 { sz = v; }
    }
    let _ = upstream_client::find_header_val(rh[..], "Accept-Ranges", ar_s);
    // Extract filename from URL path
    var last_sl: i64 = -1;
    var qpos = find(url, "?");
    let upath = if qpos > 0 { url[..qpos] } else { url };
    for i in upath.len { if upath[i] == '/' { last_sl = i; } }
    let fname = if last_sl >= 0 && last_sl + 1 < upath.len { upath[last_sl + 1..] } else { "model.bin" };
    out.append("{\"ok\":true,\"name\":"); json::format_string(out, fname);
    format(out, ",\"status_code\":", sc, ",\"weight_bytes\":", sz, ",\"resumable\":",
           if kboot_http::find_fold(ar_s[..], "bytes") >= 0 { "true" } else { "false" }, "}");
    return 200;
}

fn upsert_model_file(db: const kboot_orm::Db&, mid: i64, nid: i64, sid: i64,
                     path: const u8[:], rev: const u8[:], state: const u8[:],
                     acq: const u8[:], sz: i64, dl: i64) {
    let now_s = str(kboot_ddd::now_ms());
    let st, err = kboot_orm::db_prepare(db, """
        INSERT INTO model_files(model_id,node_id,storage_id,path,revision,state,acquisition,size_bytes,downloaded,created_at,updated_at)
        VALUES(?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(model_id,storage_id,node_id) DO UPDATE SET
          path=excluded.path,revision=excluded.revision,state=excluded.state,
          size_bytes=excluded.size_bytes,downloaded=excluded.downloaded,updated_at=excluded.updated_at
        """);
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_int(st, 1, mid);
    let _ = kboot_orm::sqlite_bind_int(st, 2, nid);
    let _ = kboot_orm::sqlite_bind_int(st, 3, sid);
    let _ = kboot_orm::sqlite_bind_text(st, 4, path);
    let _ = kboot_orm::sqlite_bind_text(st, 5, rev);
    let _ = kboot_orm::sqlite_bind_text(st, 6, state);
    let _ = kboot_orm::sqlite_bind_text(st, 7, acq);
    let _ = kboot_orm::sqlite_bind_int(st, 8, if sz < 0 { 0 } else { sz });
    let _ = kboot_orm::sqlite_bind_int(st, 9, if dl < 0 { 0 } else { dl });
    let _ = kboot_orm::sqlite_bind_text(st, 10, now_s[..]);
    let _ = kboot_orm::sqlite_bind_text(st, 11, now_s[..]);
    let _ = kboot_orm::sqlite_step(st);
}

fn update_dl_row(db: const kboot_orm::Db&, dl_id: const u8[:], state: const u8[:],
                 total_b: i64, done_b: i64, ftotal: i64, fdone: i64,
                 cur_file: const u8[:], sha_json: const u8[:], err_msg: const u8[:]) {
    let now = kboot_ddd::now_ms();
    let st, err = kboot_orm::db_prepare(db, """
        UPDATE kstack_model_downloads SET state=?,total_bytes=?,downloaded_bytes=?,
          files_total=?,files_done=?,current_file=?,sha256_json=?,error_msg=?,updated_ms=?
        WHERE id=?
        """);
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_text(st, 1, state);
    let _ = kboot_orm::sqlite_bind_int(st, 2, total_b);
    let _ = kboot_orm::sqlite_bind_int(st, 3, done_b);
    let _ = kboot_orm::sqlite_bind_int(st, 4, ftotal);
    let _ = kboot_orm::sqlite_bind_int(st, 5, fdone);
    let _ = kboot_orm::sqlite_bind_text(st, 6, cur_file);
    let _ = kboot_orm::sqlite_bind_text(st, 7, sha_json);
    let _ = kboot_orm::sqlite_bind_text(st, 8, err_msg);
    let _ = kboot_orm::sqlite_bind_int(st, 9, now);
    let _ = kboot_orm::sqlite_bind_text(st, 10, dl_id);
    let _ = kboot_orm::sqlite_step(st);
}

fn apply_config_metadata_to_model(db: const kboot_orm::Db&, mid: i64, dir_path: const u8[:], weight_bytes: i64) {
    var arch: u8[>..] = []; var dtype: u8[>..] = []; var ctx: i64 = 0;
    let cfg_p = str(dir_path, "/config.json");
    let has_cfg = parse_config_json_file(cfg_p[..], arch, dtype, ctx);
    let now_s = str(kboot_ddd::now_ms());
    let st, err = kboot_orm::db_prepare(db, """
        UPDATE models SET
          arch=CASE WHEN ?<>'' THEN ? ELSE arch END,
          dtype=CASE WHEN ?<>'' THEN ? ELSE dtype END,
          context_length=CASE WHEN ?>0 THEN ? ELSE context_length END,
          weight_bytes=CASE WHEN ?>0 THEN ? ELSE weight_bytes END,
          updated_at=?
        WHERE id=?
        """);
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let a_s = if has_cfg { arch[..] } else { "" };
    let d_s = if has_cfg { dtype[..] } else { "" };
    let _ = kboot_orm::sqlite_bind_text(st, 1, a_s);
    let _ = kboot_orm::sqlite_bind_text(st, 2, a_s);
    let _ = kboot_orm::sqlite_bind_text(st, 3, d_s);
    let _ = kboot_orm::sqlite_bind_text(st, 4, d_s);
    let _ = kboot_orm::sqlite_bind_int(st, 5, ctx);
    let _ = kboot_orm::sqlite_bind_int(st, 6, ctx);
    let _ = kboot_orm::sqlite_bind_int(st, 7, weight_bytes);
    let _ = kboot_orm::sqlite_bind_int(st, 8, weight_bytes);
    let _ = kboot_orm::sqlite_bind_text(st, 9, now_s[..]);
    let _ = kboot_orm::sqlite_bind_int(st, 10, mid);
    let _ = kboot_orm::sqlite_step(st);
}

fn ensure_default_node_and_storage(db: const kboot_orm::Db&, nid: i64&, sid: i64&) {
    if nid <= 0 { nid = platform_store::scalar_i64(db, "SELECT coalesce(min(id),0) FROM nodes"); }
    if nid <= 0 {
        var nu: u8[>..] = []; let _ = platform_store::rand_id("node", nu);
        let ns, ne = kboot_orm::db_prepare(db, "INSERT INTO nodes(uuid,name,state,arch) VALUES(?,'Local node','online','arm64')");
        if !kboot_ddd::is_err(ne) {
            defer kboot_orm::sqlite_finalize(ns);
            let _ = kboot_orm::sqlite_bind_text(ns, 1, nu[..]);
            let _ = kboot_orm::sqlite_step(ns);
            nid = platform_store::scalar_i64(db, "SELECT last_insert_rowid()");
        }
    }
    if sid <= 0 { sid = platform_store::scalar_i64(db, "SELECT coalesce(min(id),0) FROM storages"); }
    if sid <= 0 {
        let _ = kboot_orm::db_exec(db, "INSERT OR IGNORE INTO storages(name,type,enabled,all_nodes) VALUES('local-default','local',1,1)");
        sid = platform_store::scalar_i64(db, "SELECT coalesce(min(id),0) FROM storages");
    }
}

// Execute a real multi-file model download task from HF / ModelScope / URL / S3.
fn execute_download(db: const kboot_orm::Db&, dl_id: const u8[:], mid: i64, nid: i64, sid: i64,
                    source: const u8[:], source_id: const u8[:], rev: const u8[:], target_dir: const u8[:]) -> bool {
    pull_store::ensure_parent_dirs(str(target_dir, "/x")[..]);
    update_dl_row(db, dl_id, "downloading", 0, 0, 0, 0, "", "{}", "");
    upsert_model_file(db, mid, nid, sid, target_dir, rev, "downloading", source, 0, 0);
    let _ = event_bus::publish(db, "model.download.started", "model", str(mid)[..],
        str("{\"download_id\":\"", dl_id, "\",\"model_id\":", mid, ",\"source\":\"", source, "\"}")[..]);

    var file_urls:  u8[..1023][>..] = [];
    var file_names: u8[..255][>..]  = [];
    var file_shas:  u8[..64][>..]   = [];
    var auth_hdr:   u8[>..]         = [];
    let _ = pull_store::resolve_auth_header(db, source, auth_hdr);
    if auth_hdr.len == 0 { let _ = pull_store::resolve_auth_header(db, source_id, auth_hdr); }
    if auth_hdr.len == 0 && source != "modelscope" {
        var hf_tok: u8[>..] = [];
        if env("HF_TOKEN", hf_tok) && hf_tok.len > 0 {
            format(auth_hdr, "Authorization: Bearer ", trim(hf_tok[..]), "\r\n");
        }
    }

    let eff_rev = if rev.len > 0 { rev } else { "main" };

    if source == "url" || source == "s3" || starts_with(source_id, "http://") || starts_with(source_id, "https://") {
        // Direct HTTP/HTTPS/S3 URL download
        var qpos = find(source_id, "?");
        let upath = if qpos > 0 { source_id[..qpos] } else { source_id };
        var last_sl: i64 = -1;
        for i in upath.len { if upath[i] == '/' { last_sl = i; } }
        let fname = if last_sl >= 0 && last_sl + 1 < upath.len { upath[last_sl + 1..] } else { "model.bin" };
        file_urls.push(kboot_ddd::clip(source_id, 1023));
        file_names.push(kboot_ddd::clip(fname, 255));
        file_shas.push("");
    } else if source == "modelscope" {
        var base: u8[>..] = [];
        if !pull_store::resolve_source_mirror(db, "modelscope", base) {
            base.append("https://modelscope.cn");
        }
        var api_url: u8[>..] = [];
        format(api_url, base[..], "/api/v1/models/", source_id, "/repo/files?Revision=", eff_rev, "&Recursive=True");
        var rh: u8[>..] = []; var rb: u8[>..] = [];
        let sc = pull_store::http_request(db, "GET", api_url[..], auth_hdr[..], "", 15000, rh, rb);
        if sc != 200 || rb.len == 0 {
            let em = str("modelscope file listing failed: status=", sc);
            update_dl_row(db, dl_id, "failed", 0, 0, 0, 0, "", "{}", em[..]);
            upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, "failed", source, 0, 0);
            return false;
        }
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let root, je = json::parse(rb[..], jn, ja);
        if je.len == 0 {
            let data = json::member(root, "Data");
            let files = if data != null { json::member(data, "Files") } else { json::member(root, "files") };
            if files != null {
                var cur = files.first;
                while cur != null {
                    var fp: u8[>..] = []; var sh: u8[>..] = []; var tp: u8[>..] = [];
                    platform_store::jstr(cur, "Path", "", fp);
                    if fp.len == 0 { platform_store::jstr(cur, "path", "", fp); }
                    platform_store::jstr(cur, "Sha256", "", sh);
                    if sh.len == 0 { platform_store::jstr(cur, "sha256", "", sh); }
                    platform_store::jstr(cur, "Type", "blob", tp);
                    if fp.len > 0 && tp[..] != "tree" && storage_path::valid_rel(fp[..]) {
                        var furl: u8[>..] = [];
                        format(furl, base[..], "/api/v1/models/", source_id, "/repo?Revision=", eff_rev, "&FilePath=", fp[..]);
                        file_urls.push(kboot_ddd::clip(furl[..], 1023));
                        file_names.push(kboot_ddd::clip(fp[..], 255));
                        file_shas.push(kboot_ddd::clip(sh[..], 64));
                    }
                    cur .= cur.next;
                }
            }
        }
    } else {
        // HuggingFace Hub (or configured HF mirror via pull/source-rules)
        var base: u8[>..] = [];
        if !pull_store::resolve_source_mirror(db, "huggingface", base) {
            base.append("https://huggingface.co");
        }
        var api_url: u8[>..] = [];
        format(api_url, base[..], "/api/models/", source_id, "/revision/", eff_rev, "?blobs=true");
        var rh: u8[>..] = []; var rb: u8[>..] = [];
        let sc = pull_store::http_request(db, "GET", api_url[..], auth_hdr[..], "", 15000, rh, rb);
        if sc != 200 || rb.len == 0 {
            let em = str("huggingface file listing failed: status=", sc);
            update_dl_row(db, dl_id, "failed", 0, 0, 0, 0, "", "{}", em[..]);
            upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, "failed", source, 0, 0);
            return false;
        }
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let root, je = json::parse(rb[..], jn, ja);
        if je.len == 0 {
            let sibs = json::member(root, "siblings");
            if sibs != null {
                var cur = sibs.first;
                while cur != null {
                    var rf: u8[>..] = []; var sh: u8[>..] = [];
                    platform_store::jstr(cur, "rfilename", "", rf);
                    let lfs = json::member(cur, "lfs");
                    if lfs != null { platform_store::jstr(lfs, "sha256", "", sh); }
                    if sh.len == 0 { platform_store::jstr(cur, "sha256", "", sh); }
                    if rf.len > 0 && storage_path::valid_rel(rf[..]) {
                        var furl: u8[>..] = [];
                        format(furl, base[..], "/", source_id, "/resolve/", eff_rev, "/", rf[..]);
                        file_urls.push(kboot_ddd::clip(furl[..], 1023));
                        file_names.push(kboot_ddd::clip(rf[..], 255));
                        file_shas.push(kboot_ddd::clip(sh[..], 64));
                    }
                    cur .= cur.next;
                }
            }
        }
    }

    if file_urls.len == 0 {
        update_dl_row(db, dl_id, "failed", 0, 0, 0, 0, "", "{}", "no downloadable files discovered");
        upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, "failed", source, 0, 0);
        return false;
    }

    var done_bytes: i64 = 0;
    var total_bytes: i64 = 0;
    var shas_json: u8[>..] = [];
    shas_json.push('{');
    var first_sha = true;

    for i in file_urls.len {
        let fname = file_names[i][..];
        let dest = str(target_dir, "/", fname);
        update_dl_row(db, dl_id, "downloading", total_bytes, done_bytes, file_urls.len, i, fname, "{}", "");

        // Skip already-downloaded & verified file cleanly!
        let einfo, eex = os::lstat(dest[..]);
        if eex && einfo.kind == 1 {
            var ehex: u8[>..] = [];
            if pull_store::sha256_file_hex(dest[..], ehex) {
                let want = file_shas[i][..];
                if want.len == 0 || kboot_http::eq_fold(ehex[..], want) {
                    done_bytes += einfo.size;
                    total_bytes += einfo.size;
                    if !first_sha { shas_json.push(','); }
                    first_sha = false;
                    json::format_string(shas_json, fname); shas_json.push(':'); json::format_string(shas_json, ehex[..]);
                    continue;
                }
            }
        }

        var dres = pull_store::DownloadResult { .. };
        if !pull_store::http_download_file(db, file_urls[i][..], auth_hdr[..], dest[..], file_shas[i][..],
                "model", dl_id, done_bytes, 30000, dres) {
            let fst: const u8[:] = if dres.cancelled { "cancelled" } else { "failed" };
            update_dl_row(db, dl_id, fst, total_bytes + dres.total_bytes, done_bytes + dres.downloaded_bytes,
                          file_urls.len, i, fname, "{}", dres.error_msg[..]);
            upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, fst, source,
                              total_bytes + dres.total_bytes, done_bytes + dres.downloaded_bytes);
            let _ = event_bus::publish(db, str("model.download.", fst)[..], "model", str(mid)[..],
                str("{\"download_id\":\"", dl_id, "\",\"model_id\":", mid, ",\"file\":\"", fname, "\"}")[..]);
            return false;
        }
        done_bytes += dres.downloaded_bytes;
        total_bytes += dres.total_bytes;
        if !first_sha { shas_json.push(','); }
        first_sha = false;
        json::format_string(shas_json, fname); shas_json.push(':'); json::format_string(shas_json, dres.sha256_hex[..]);
        upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, "downloading", source, total_bytes, done_bytes);
        let _ = event_bus::publish(db, "model.download.progress", "model", str(mid)[..],
            str("{\"download_id\":\"", dl_id, "\",\"model_id\":", mid, ",\"files_done\":", i + 1,
                ",\"files_total\":", file_urls.len, ",\"downloaded_bytes\":", done_bytes, "}")[..]);
    }
    shas_json.push('}');
    if total_bytes < done_bytes { total_bytes = done_bytes; }

    update_dl_row(db, dl_id, "ready", total_bytes, done_bytes, file_urls.len, file_urls.len, "", shas_json[..], "");
    upsert_model_file(db, mid, nid, sid, target_dir, eff_rev, "ready", source, total_bytes, done_bytes);
    apply_config_metadata_to_model(db, mid, target_dir, total_bytes);
    platform_store::append_log(db, "info", "models", str("node-", nid)[..], source_id,
        str("downloaded ", source_id, " (", file_urls.len, " files, ", done_bytes, " bytes)")[..]);
    let _ = event_bus::publish(db, "model.download.completed", "model", str(mid)[..],
        str("{\"download_id\":\"", dl_id, "\",\"model_id\":", mid, ",\"bytes\":", done_bytes, ",\"files\":", file_urls.len, "}")[..]);
    return true;
}

fn enqueue_download(db: const kboot_orm::Db&, mid: i64, root: json::Node?, out: u8[>..]&) -> i32 {
    if mid <= 0 { return 400; }
    var src: u8[>..] = []; var src_id: u8[>..] = []; var rev: u8[>..] = [];
    let mq, me = kboot_orm::db_prepare(db, "SELECT source,source_id,revision FROM models WHERE id=? LIMIT 1");
    if kboot_ddd::is_err(me) { return 503; }
    defer kboot_orm::sqlite_finalize(mq);
    if kboot_orm::sqlite_bind_int(mq, 1, mid) != 0 || kboot_orm::sqlite_step(mq) != kboot_orm::SQLITE_ROW {
        return 404;
    }
    kboot_orm::stmt_text(mq, 0, src);
    kboot_orm::stmt_text(mq, 1, src_id);
    kboot_orm::stmt_text(mq, 2, rev);

    var nid = platform_store::ji64(root, "node_id", 0);
    var sid = platform_store::ji64(root, "storage_id", 0);
    ensure_default_node_and_storage(db, nid, sid);

    var mount: u8[>..] = [];
    let _ = storage_mount_of(db, sid, mount);
    var slug: u8[>..] = [];
    sanitize_slug(src_id[..], slug);
    var target_dir: u8[>..] = [];
    format(target_dir, mount[..], "/", slug[..]);

    var dl_id: u8[>..] = [];
    if !platform_store::rand_id("mdl_dl", dl_id) { return 503; }
    let now = kboot_ddd::now_ms();
    let st, err = kboot_orm::db_prepare(db, """
        INSERT INTO kstack_model_downloads(id,model_id,node_id,storage_id,source,source_id,revision,target_dir,state,created_ms,updated_ms)
        VALUES(?,?,?,?,?,?,?,?,'queued',?,?)
        """);
    if kboot_ddd::is_err(err) { return 503; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_text(st, 1, dl_id[..]);
    let _ = kboot_orm::sqlite_bind_int(st, 2, mid);
    let _ = kboot_orm::sqlite_bind_int(st, 3, nid);
    let _ = kboot_orm::sqlite_bind_int(st, 4, sid);
    let _ = kboot_orm::sqlite_bind_text(st, 5, src[..]);
    let _ = kboot_orm::sqlite_bind_text(st, 6, src_id[..]);
    let _ = kboot_orm::sqlite_bind_text(st, 7, rev[..]);
    let _ = kboot_orm::sqlite_bind_text(st, 8, target_dir[..]);
    let _ = kboot_orm::sqlite_bind_int(st, 9, now);
    let _ = kboot_orm::sqlite_bind_int(st, 10, now);
    if kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_DONE { return 503; }
    upsert_model_file(db, mid, nid, sid, target_dir[..], rev[..], "queued", src[..], 0, 0);

    out.append("{\"id\":"); json::format_string(out, dl_id[..]);
    format(out, ",\"model_id\":", mid, ",\"node_id\":", nid, ",\"storage_id\":", sid, ",\"state\":\"queued\",\"target_dir\":");
    json::format_string(out, target_dir[..]); out.push('}');
    return 202;
}

fn cancel_download(db: const kboot_orm::Db&, mid: i64, out: u8[>..]&) -> i32 {
    if mid <= 0 { return 400; }
    let st, err = kboot_orm::db_prepare(db,
        "UPDATE kstack_model_downloads SET cancel_requested=1,state=CASE WHEN state='queued' THEN 'cancelled' ELSE state END,updated_ms=? WHERE model_id=? AND state IN ('queued','downloading')");
    if !kboot_ddd::is_err(err) {
        defer kboot_orm::sqlite_finalize(st);
        let _ = kboot_orm::sqlite_bind_int(st, 1, kboot_ddd::now_ms());
        let _ = kboot_orm::sqlite_bind_int(st, 2, mid);
        let _ = kboot_orm::sqlite_step(st);
    }
    let _ = platform_store::exec_i1(db, "UPDATE model_files SET state='cancelled' WHERE model_id=? AND state IN ('queued','downloading')", mid);
    out.append("{\"cancelled\":true}");
    return 200;
}

fn register_path(db: const kboot_orm::Db&, mid: i64, root: json::Node?, out: u8[>..]&) -> i32 {
    var path: u8[>..] = []; platform_store::jstr(root, "path", "", path);
    if mid <= 0 || path.len == 0 || !is_dir(path[..]) { return 400; }
    var nid = platform_store::ji64(root, "node_id", 0);
    var sid = platform_store::ji64(root, "storage_id", 0);
    ensure_default_node_and_storage(db, nid, sid);
    var total_b: i64 = 0; var fcnt: i64 = 0; var is_gguf = false;
    let _ = scan_dir_stats(path[..], total_b, fcnt, is_gguf);
    upsert_model_file(db, mid, nid, sid, path[..], "local", "ready", "local", total_b, total_b);
    apply_config_metadata_to_model(db, mid, path[..], total_b);
    format(out, "{\"registered\":true,\"model_id\":", mid, ",\"weight_bytes\":", total_b, ",\"file_count\":", fcnt, "}");
    return 200;
}

fn refresh_metadata(db: const kboot_orm::Db&, mid: i64, out: u8[>..]&) -> i32 {
    if mid <= 0 { return 400; }
    // Prefer local ready model_files path on disk
    var fpath: u8[>..] = [];
    let q, qe = kboot_orm::db_prepare(db, "SELECT path FROM model_files WHERE model_id=? AND state='ready' ORDER BY id DESC LIMIT 1");
    if !kboot_ddd::is_err(qe) {
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_int(q, 1, mid) == 0 && kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
            kboot_orm::stmt_text(q, 0, fpath);
        }
    }
    if fpath.len > 0 && is_dir(fpath[..]) {
        var tb: i64 = 0; var fc: i64 = 0; var ig = false;
        let _ = scan_dir_stats(fpath[..], tb, fc, ig);
        apply_config_metadata_to_model(db, mid, fpath[..], tb);
        format(out, "{\"refreshed\":true,\"source\":\"local\",\"weight_bytes\":", tb, "}");
        return 200;
    }
    // Otherwise fetch config.json from HuggingFace / configured mirror
    var src: u8[>..] = []; var src_id: u8[>..] = []; var rev: u8[>..] = [];
    {
        let mq, me = kboot_orm::db_prepare(db, "SELECT source,source_id,revision FROM models WHERE id=? LIMIT 1");
        if kboot_ddd::is_err(me) { return 503; }
        defer kboot_orm::sqlite_finalize(mq);
        if kboot_orm::sqlite_bind_int(mq, 1, mid) != 0 || kboot_orm::sqlite_step(mq) != kboot_orm::SQLITE_ROW { return 404; }
        kboot_orm::stmt_text(mq, 0, src);
        kboot_orm::stmt_text(mq, 1, src_id);
        kboot_orm::stmt_text(mq, 2, rev);
    }
    var base: u8[>..] = [];
    if !pull_store::resolve_source_mirror(db, src[..], base) { base.append("https://huggingface.co"); }
    var auth_h: u8[>..] = []; let _ = pull_store::resolve_auth_header(db, src[..], auth_h);
    let url = str(base[..], "/", src_id[..], "/resolve/", if rev.len > 0 { rev[..] } else { "main" }, "/config.json");
    var rh: u8[>..] = []; var rb: u8[>..] = [];
    let sc = pull_store::http_request(db, "GET", url[..], auth_h[..], "", 10000, rh, rb);
    if sc == 200 && rb.len > 0 && rb[0] == '{' {
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let r, je = json::parse(rb[..], jn, ja);
        if je.len == 0 {
            var arch: u8[>..] = []; var dtype: u8[>..] = [];
            let aarr = json::member(r, "architectures");
            if aarr != null && aarr.first != null {
                let a, ok = json::as_string(aarr.first);
                if ok { arch.append(a); }
            }
            platform_store::jstr(r, "torch_dtype", "", dtype);
            let ctx = platform_store::ji64(r, "max_position_embeddings", 0);
            let st, se = kboot_orm::db_prepare(db, "UPDATE models SET arch=CASE WHEN ?<>'' THEN ? ELSE arch END,dtype=CASE WHEN ?<>'' THEN ? ELSE dtype END,context_length=CASE WHEN ?>0 THEN ? ELSE context_length END WHERE id=?");
            if !kboot_ddd::is_err(se) {
                defer kboot_orm::sqlite_finalize(st);
                let _ = kboot_orm::sqlite_bind_text(st, 1, arch[..]);
                let _ = kboot_orm::sqlite_bind_text(st, 2, arch[..]);
                let _ = kboot_orm::sqlite_bind_text(st, 3, dtype[..]);
                let _ = kboot_orm::sqlite_bind_text(st, 4, dtype[..]);
                let _ = kboot_orm::sqlite_bind_int(st, 5, ctx);
                let _ = kboot_orm::sqlite_bind_int(st, 6, ctx);
                let _ = kboot_orm::sqlite_bind_int(st, 7, mid);
                let _ = kboot_orm::sqlite_step(st);
            }
            out.append("{\"refreshed\":true,\"source\":\"remote\"}");
            return 200;
        }
    }
    format(out, "{\"refreshed\":false,\"status_code\":", if sc > 0 { sc } else { 0 }, "}");
    return 200;
}

// Copy model files between two storages on disk + create real model_files row!
fn copy_model(db: const kboot_orm::Db&, mid: i64, root: json::Node?, out: u8[>..]&) -> i32 {
    let dst_sid = platform_store::ji64(root, "target_storage_id", platform_store::ji64(root, "storage_id", 0));
    var dst_nid = platform_store::ji64(root, "target_node_id", platform_store::ji64(root, "node_id", 0));
    if mid <= 0 || dst_sid <= 0 { return 400; }
    var src_path: u8[>..] = []; var rev: u8[>..] = [];
    let q, qe = kboot_orm::db_prepare(db, "SELECT path,revision,node_id FROM model_files WHERE model_id=? AND state='ready' ORDER BY id DESC LIMIT 1");
    if kboot_ddd::is_err(qe) { return 503; }
    defer kboot_orm::sqlite_finalize(q);
    if kboot_orm::sqlite_bind_int(q, 1, mid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
        return 404;
    }
    kboot_orm::stmt_text(q, 0, src_path);
    kboot_orm::stmt_text(q, 1, rev);
    if dst_nid <= 0 { dst_nid = kboot_orm::sqlite_col_int(q, 2); }
    if !is_dir(src_path[..]) { return 404; }

    var dst_mount: u8[>..] = [];
    if !storage_mount_of(db, dst_sid, dst_mount) { return 400; }
    var last_sl: i64 = -1;
    for i in src_path.len { if src_path[i] == '/' && i + 1 < src_path.len { last_sl = i; } }
    let base = if last_sl >= 0 { src_path[last_sl + 1..] } else { "model" };
    let dst_dir = str(dst_mount[..], "/", base);
    pull_store::ensure_parent_dirs(str(dst_dir[..], "/x")[..]);

    var ents: os::DirEntry[>..] = [];
    if !os::read_dir(src_path[..], ents) { return 500; }
    var copied_bytes: i64 = 0; var copied_files: i64 = 0;
    for i in ents.len {
        let nm = ents[i].name[..];
        if nm.len == 0 || nm[0] == '.' { continue; }
        let sp = str(src_path[..], "/", nm);
        let dp = str(dst_dir[..], "/", nm);
        let info, ok = os::lstat(sp[..]);
        if !ok || info.kind != 1 { continue; }
        // Stream-copy in 512 KiB chunks to avoid OOM on multi-GB weights
        let part_p = str(dp[..], ".part");
        if !write_file(part_p[..], "") { continue; }
        var cbytes: i64 = 0;
        var ok_cp = true;
        let r_ok = with_read_file(sp[..]) { read =>
            var chunk: u8[>..] = [];
            while ok_cp {
                chunk.clear();
                let nr = read(chunk, 524288);
                if nr <= 0 { break; }
                if !append_file(part_p[..], chunk[..]) { ok_cp = false; break; }
                cbytes += nr;
            }
        };
        if r_ok && ok_cp && rename_file(part_p[..], dp[..]) {
            copied_bytes += cbytes;
            copied_files += 1;
        } else {
            let _ = delete_file(part_p[..]);
        }
    }
    upsert_model_file(db, mid, dst_nid, dst_sid, dst_dir[..], rev[..], "ready", "copy", copied_bytes, copied_bytes);
    format(out, "{\"copied\":true,\"files\":", copied_files, ",\"bytes\":", copied_bytes, ",\"path\":");
    json::format_string(out, dst_dir[..]); out.push('}');
    return 200;
}

fn delete_in_storage(db: const kboot_orm::Db&, mid: i64, sid: i64, out: u8[>..]&) -> i32 {
    if mid <= 0 || sid <= 0 { return 400; }
    var fpath: u8[>..] = [];
    let q, qe = kboot_orm::db_prepare(db, "SELECT path FROM model_files WHERE model_id=? AND storage_id=? LIMIT 1");
    if !kboot_ddd::is_err(qe) {
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_int(q, 1, mid) == 0 && kboot_orm::sqlite_bind_int(q, 2, sid) == 0 &&
           kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
            kboot_orm::stmt_text(q, 0, fpath);
        }
    }
    var mount: u8[>..] = [];
    let _ = storage_mount_of(db, sid, mount);
    // Safety confinement check: only delete files inside the storage mount!
    if fpath.len > mount.len && starts_with(fpath[..], mount[..]) && is_dir(fpath[..]) {
        var ents: os::DirEntry[>..] = [];
        if os::read_dir(fpath[..], ents) {
            for i in ents.len {
                let nm = ents[i].name[..];
                if nm.len > 0 && nm != "." && nm != ".." {
                    let _ = delete_file(str(fpath[..], "/", nm)[..]);
                }
            }
        }
        let _ = delete_dir(fpath[..]);
    }
    let st, se = kboot_orm::db_prepare(db, "DELETE FROM model_files WHERE model_id=? AND storage_id=?");
    if !kboot_ddd::is_err(se) {
        defer kboot_orm::sqlite_finalize(st);
        let _ = kboot_orm::sqlite_bind_int(st, 1, mid);
        let _ = kboot_orm::sqlite_bind_int(st, 2, sid);
        let _ = kboot_orm::sqlite_step(st);
    }
    out.append("{\"deleted\":true}");
    return 200;
}

fn sync_to_node(db: const kboot_orm::Db&, mid: i64, nid: i64, out: u8[>..]&) -> i32 {
    if mid <= 0 || nid <= 0 { return 400; }
    // Look up existing ready replica of this model and check whether its storage is shared across nodes.
    var path: u8[>..] = []; var rev: u8[>..] = []; var sid: i64 = 0; var sz: i64 = 0; var src_nid: i64 = 0;
    let q, qe = kboot_orm::db_prepare(db, "SELECT storage_id,path,revision,size_bytes,node_id FROM model_files WHERE model_id=? AND state='ready' ORDER BY id DESC LIMIT 1");
    if !kboot_ddd::is_err(qe) {
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_int(q, 1, mid) == 0 && kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
            sid = kboot_orm::sqlite_col_int(q, 0);
            kboot_orm::stmt_text(q, 1, path);
            kboot_orm::stmt_text(q, 2, rev);
            sz = kboot_orm::sqlite_col_int(q, 3);
            src_nid = kboot_orm::sqlite_col_int(q, 4);
        }
    }
    var is_shared_fs = false;
    if sid > 0 {
        let sq, se = kboot_orm::db_prepare(db, "SELECT type,all_nodes FROM storages WHERE id=? LIMIT 1");
        if !kboot_ddd::is_err(se) {
            defer kboot_orm::sqlite_finalize(sq);
            if kboot_orm::sqlite_bind_int(sq, 1, sid) == 0 && kboot_orm::sqlite_step(sq) == kboot_orm::SQLITE_ROW {
                var stype: u8[>..] = []; kboot_orm::stmt_text(sq, 0, stype);
                let an = kboot_orm::sqlite_col_int(sq, 1) != 0;
                if stype[..] == "nfs" || stype[..] == "shared" || stype[..] == "lustre" || (an && src_nid == nid) {
                    is_shared_fs = true;
                }
            }
        }
    }
    // If target is a remote connected agent on non-shared storage, verify/register or push via agent RPC!
    if path.len > 0 && nid != src_nid && !is_shared_fs && g_mdl_ahub != 0 && agent_hub::is_connected(g_mdl_ahub, nid) {
        var rreq: u8[>..] = [];
        rreq.append("{\"path\":"); json::format_string(rreq, path[..]); rreq.push('}');
        var rres: u8[>..] = [];
        let rpc_sc = agent_hub::call_rpc(g_mdl_ahub, nid, "model.register_path", rreq[..], 15000, rres);
        if rpc_sc == 200 {
            upsert_model_file(db, mid, nid, sid, path[..], rev[..], "ready", "remote_sync", sz, sz);
            let _ = event_bus::publish(db, "model.sync.completed", "model", str(mid)[..],
                str("{\"model_id\":", mid, ",\"node_id\":", nid, ",\"bytes\":", sz, "}")[..]);
            format(out, "{\"synced\":true,\"model_id\":", mid, ",\"node_id\":", nid, ",\"bytes\":", sz, "}");
            return 200;
        }
        // Not present on remote node disk yet -> enqueue real download on that node!
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let body = str("{\"node_id\":", nid, "}");
        let r, _ = json::parse(body[..], jn, ja);
        return enqueue_download(db, mid, r, out);
    }
    if path.len > 0 && is_dir(path[..]) {
        upsert_model_file(db, mid, nid, sid, path[..], rev[..], "ready", "sync", sz, sz);
        let _ = event_bus::publish(db, "model.sync.completed", "model", str(mid)[..],
            str("{\"model_id\":", mid, ",\"node_id\":", nid, ",\"bytes\":", sz, "}")[..]);
        format(out, "{\"synced\":true,\"model_id\":", mid, ",\"node_id\":", nid, ",\"bytes\":", sz, "}");
        return 200;
    }
    var jn: json::Node[>..] = []; var ja: u8[>..] = [];
    let body = str("{\"node_id\":", nid, "}");
    let r, _ = json::parse(body[..], jn, ja);
    return enqueue_download(db, mid, r, out);
}

fn evict_from_node(db: const kboot_orm::Db&, mid: i64, nid: i64, out: u8[>..]&) -> i32 {
    if mid <= 0 || nid <= 0 { return 400; }
    // If target node has a live connected agent, evict the physical model directory on the remote node first.
    if g_mdl_ahub != 0 && agent_hub::is_connected(g_mdl_ahub, nid) {
        var rpath: u8[>..] = [];
        let pq, pe = kboot_orm::db_prepare(db, "SELECT path FROM model_files WHERE model_id=? AND node_id=? LIMIT 1");
        if !kboot_ddd::is_err(pe) {
            defer kboot_orm::sqlite_finalize(pq);
            if kboot_orm::sqlite_bind_int(pq, 1, mid) == 0 && kboot_orm::sqlite_bind_int(pq, 2, nid) == 0 &&
               kboot_orm::sqlite_step(pq) == kboot_orm::SQLITE_ROW {
                kboot_orm::stmt_text(pq, 0, rpath);
            }
        }
        if rpath.len > 0 {
            var ereq: u8[>..] = [];
            ereq.append("{\"path\":"); json::format_string(ereq, rpath[..]); ereq.push('}');
            var eres: u8[>..] = [];
            let _ = agent_hub::call_rpc(g_mdl_ahub, nid, "model.evict", ereq[..], 15000, eres);
        }
    }
    let st, se = kboot_orm::db_prepare(db, "DELETE FROM model_files WHERE model_id=? AND node_id=?");
    if !kboot_ddd::is_err(se) {
        defer kboot_orm::sqlite_finalize(st);
        let _ = kboot_orm::sqlite_bind_int(st, 1, mid);
        let _ = kboot_orm::sqlite_bind_int(st, 2, nid);
        let _ = kboot_orm::sqlite_step(st);
    }
    out.append("{\"evicted\":true}");
    return 200;
}

fn model_presence_map(db: const kboot_orm::Db&, out: u8[>..]&) -> i32 {
    out.append("{\"items\":");
    if !platform_store::query_rows(db, """
        SELECT mf.model_id,mf.node_id,coalesce(n.uuid,'') AS node_uuid,mf.storage_id,mf.path,mf.state,mf.size_bytes,mf.downloaded
        FROM model_files mf LEFT JOIN nodes n ON n.id=mf.node_id ORDER BY mf.model_id,mf.node_id
        """, out) {
        out.append("[]");
    }
    out.append(",\"downloads\":");
    if !platform_store::query_rows(db, """
        SELECT id,model_id,node_id,storage_id,source,state,total_bytes,downloaded_bytes,files_total,files_done,current_file,error_msg,updated_ms
        FROM kstack_model_downloads ORDER BY created_ms DESC LIMIT 50
        """, out) {
        out.append("[]");
    }
    out.push('}');
    return 200;
}

thread_fn model_download_worker(cfg: DlWorkerCfg) {
    if cfg.db_path.len == 0 { return; }
    let db, derr = kboot_orm::db_open_sqlite(cfg.db_path[..]);
    if kboot_ddd::is_err(derr) { return; }
    defer kboot_orm::db_close(db);
    let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");

    while !is_cancelled() {
        var dl_id: u8[>..] = []; var src: u8[>..] = []; var src_id: u8[>..] = [];
        var rev: u8[>..] = []; var tdir: u8[>..] = [];
        var mid: i64 = 0; var nid: i64 = 0; var sid: i64 = 0;
        let q, qe = kboot_orm::db_prepare(db, """
            SELECT id,model_id,node_id,storage_id,source,source_id,revision,target_dir
            FROM kstack_model_downloads WHERE state='queued' AND cancel_requested=0
            ORDER BY created_ms ASC LIMIT 1
            """);
        if !kboot_ddd::is_err(qe) {
            defer kboot_orm::sqlite_finalize(q);
            if kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
                kboot_orm::stmt_text(q, 0, dl_id);
                mid = kboot_orm::sqlite_col_int(q, 1);
                nid = kboot_orm::sqlite_col_int(q, 2);
                sid = kboot_orm::sqlite_col_int(q, 3);
                kboot_orm::stmt_text(q, 4, src);
                kboot_orm::stmt_text(q, 5, src_id);
                kboot_orm::stmt_text(q, 6, rev);
                kboot_orm::stmt_text(q, 7, tdir);
            }
        }
        if dl_id.len > 0 {
            let _ = execute_download(db, dl_id[..], mid, nid, sid, src[..], src_id[..], rev[..], tdir[..]);
            continue;
        }
        sleep_ms(120);
    }
}

fn start_worker(db_path: const u8[:]) {
    if db_path.len == 0 { return; }
    if g_mdl_started == 0 {
        g_mdl_started = ffi::alloc(8);
        if g_mdl_started != 0 { ffi::atomic_store_i64(g_mdl_started, 0); }
    }
    if g_mdl_started != 0 && ffi::atomic_cas_i64(g_mdl_started, 0, 1) {
        let _ = thread_spawn(model_download_worker, DlWorkerCfg { db_path: kboot_ddd::clip(db_path, 511) });
    }
}
