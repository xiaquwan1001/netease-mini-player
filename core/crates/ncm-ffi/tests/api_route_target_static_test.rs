//! C1 静态防回归: 整个 `core/crates/ncm-ffi/src/` (`api.rs` + `api/*.rs` + 其它子模块) 里
//! 「单个 provider 方法调用 + DTO 映射」必须走 `routed_call` / `ffi_forward!`, 不许再用
//! `route_target` 绕过「插件侧失败回落内置」语义。
//!
//! `api.rs:466-473` 钉死两档语义:
//! - `route_target`: 只取目标, 用于"取到 provider 之后还要做别的事"(多步拼装/逐条调用);
//! - `routed_call`: 一次路由调用, 单个 provider 方法调用一律用它。
//!
//! 本测试用源码白名单把残留点钉死: 新增 `route_target(` 或多步调用被误改成单方法调用都会红。

use std::collections::BTreeSet;
use std::path::PathBuf;

/// 允许保留 `route_target` 的函数白名单 `(file, fn)`: 都是多步拼装/带额外判断的地方。
const ALLOWED: &[(&str, &str)] = &[
    // 有序查询 → likelist 回落 → 分块取详情 (C2 的多步拼装保有原语义)
    ("library.rs", "liked_songs"),
    // 登录时优先服务端记录, 失败/空结果回落本地历史;
    // 插件侧失败同样落本地历史而非内置 provider, 属刻意保留的语义不对称
    ("search.rs", "recent_songs"),
];

fn src_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("src")
}

/// 递归收集 `src/` 下所有 `.rs` 文件(含 `api.rs` 与 `api/*.rs`)。
fn rs_files(dir: &std::path::Path, out: &mut Vec<PathBuf>) {
    let entries =
        std::fs::read_dir(dir).unwrap_or_else(|e| panic!("读 {} 失败: {e}", dir.display()));
    for entry in entries.filter_map(|e| e.ok()) {
        let path = entry.path();
        if path.is_dir() {
            rs_files(&path, out);
        } else if path.extension().is_some_and(|ext| ext == "rs") {
            out.push(path);
        }
    }
}

/// 从一行里识别函数名(`pub [async] fn name(...)`), 作为 `route_target(` 的归属上下文。
fn fn_name(line: &str) -> Option<String> {
    let mut rest = line;
    for prefix in ["pub(crate) ", "pub ", "async ", "const ", "unsafe "] {
        if let Some(stripped) = rest.strip_prefix(prefix) {
            rest = stripped;
        }
    }
    let rest = rest.strip_prefix("fn ")?;
    let name: String = rest
        .chars()
        .take_while(|c| c.is_alphanumeric() || *c == '_')
        .collect();
    (!name.is_empty()).then_some(name)
}

#[test]
fn route_target_only_remains_at_multistep_assembly_sites() {
    let mut found: BTreeSet<(String, String, usize)> = BTreeSet::new();
    let mut files: Vec<PathBuf> = Vec::new();
    rs_files(&src_dir(), &mut files);
    files.sort();
    assert!(
        files
            .iter()
            .any(|p| p.file_name().is_some_and(|n| n == "api.rs")),
        "扫描范围应包含 src/api.rs, 实测: {files:?}"
    );

    for path in files {
        let name = path
            .file_name()
            .expect("file name")
            .to_string_lossy()
            .into_owned();
        if name.contains("test") {
            // 测试文件(route_tests.rs 等)本身会讨论 route_target/route_target_of
            continue;
        }
        let src = std::fs::read_to_string(&path).expect("读 api 源文件");
        let mut current_fn = String::new();
        for (idx, raw) in src.lines().enumerate() {
            let line = raw.trim_start();
            if line.starts_with("//") {
                continue;
            }
            if let Some(fname) = fn_name(line) {
                if fname == "route_target" {
                    // 跳过 `fn route_target(...)` 自身定义行, 只数调用点
                    continue;
                }
                current_fn = fname;
            }
            // `route_target_of(` 不匹配 `route_target(`; 只数真正的 `route_target(` 调用
            if line.contains("route_target(") {
                found.insert((name.clone(), current_fn.clone(), idx + 1));
            }
        }
    }

    let actual: BTreeSet<(String, String)> = found
        .iter()
        .map(|(file, func, _)| (file.clone(), func.clone()))
        .collect();
    let allowed: BTreeSet<(String, String)> = ALLOWED
        .iter()
        .map(|(file, func)| (file.to_string(), func.to_string()))
        .collect();

    assert_eq!(
        actual, allowed,
        "route_target( 只允许留在多步拼装点; 单 provider 方法调用请改 routed_call/ffi_forward!. 实测命中: {found:?}"
    );
    assert_eq!(
        found.len(),
        ALLOWED.len(),
        "同一函数内也不该重复出现 route_target(. 实测命中: {found:?}"
    );
}
