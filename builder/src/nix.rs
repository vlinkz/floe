use std::collections::BTreeMap;
use std::path::Path;
use std::process::{Command, Stdio};

use anyhow::{Context, Result, anyhow, bail};
use serde::Deserialize;

#[derive(Debug, Clone)]
pub struct FlakeMetadata {
    pub url: String,
    pub rev: String,
}

pub fn flake_metadata(flake_url: &str) -> Result<FlakeMetadata> {
    let stdout = run_capture(
        &["flake", "metadata", "--json", flake_url],
        &format!("nix flake metadata {flake_url}"),
    )?;

    #[derive(Deserialize)]
    struct Raw {
        url: String,
        locked: Option<RawLocked>,
    }
    #[derive(Deserialize)]
    struct RawLocked {
        rev: Option<String>,
        #[serde(rename = "narHash")]
        nar_hash: Option<String>,
    }

    let raw: Raw = serde_json::from_slice(&stdout)
        .with_context(|| format!("parsing `nix flake metadata --json {flake_url}` output"))?;
    let rev = raw
        .locked
        .and_then(|l| l.rev.or(l.nar_hash))
        .unwrap_or_default();
    Ok(FlakeMetadata { url: raw.url, rev })
}

#[derive(Debug, Clone)]
pub struct BuiltOutput {
    pub drv_path: String,
    pub output_name: String,
    pub store_path: String,
}

pub fn build(installable: &str, main_program: &str) -> Result<BuiltOutput> {
    build_args(
        &["build", "--no-link", "--json", installable],
        installable,
        main_program,
    )
}

pub fn build_expr(label: &str, expr: &str, main_program: &str) -> Result<BuiltOutput> {
    build_args(
        &["build", "--no-link", "--json", "--expr", expr],
        label,
        main_program,
    )
}

fn build_args(args: &[&str], label: &str, main_program: &str) -> Result<BuiltOutput> {
    let stdout = run_capture(args, &format!("nix build for {label}"))?;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct BuildResult {
        drv_path: String,
        outputs: BTreeMap<String, String>,
    }

    let results: Vec<BuildResult> = serde_json::from_slice(&stdout)
        .with_context(|| format!("parsing `nix build --json` output for {label}"))?;
    let [result] = <[BuildResult; 1]>::try_from(results).map_err(|results| {
        anyhow!(
            "`nix build` for {label} returned {} results (expected one)",
            results.len()
        )
    })?;
    let (output_name, store_path) = select_output(result.outputs, main_program)
        .with_context(|| format!("selecting an output of {label}"))?;
    Ok(BuiltOutput {
        drv_path: result.drv_path,
        output_name,
        store_path,
    })
}

/// Pick the only output, or the one that contains `bin/<main_program>`.
fn select_output(
    mut outputs: BTreeMap<String, String>,
    main_program: &str,
) -> Result<(String, String)> {
    if outputs.len() > 1 {
        outputs.retain(|_, path| Path::new(path).join("bin").join(main_program).is_file());
    }
    let count = outputs.len();
    match (outputs.pop_first(), count) {
        (Some(output), 1) => Ok(output),
        _ => bail!("{count} outputs contain bin/{main_program} (expected one)"),
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PathInfo {
    pub nar_hash: String,
    pub closure_size: u64,
}

pub fn path_info(store_path: &str) -> Result<PathInfo> {
    let stdout = run_capture(
        &["path-info", "--json", "--closure-size", store_path],
        &format!("nix path-info {store_path}"),
    )?;
    let value: serde_json::Value = serde_json::from_slice(&stdout)
        .with_context(|| format!("parsing `nix path-info --json {store_path}` output"))?;

    let entry = match value {
        serde_json::Value::Array(mut arr) => arr.drain(..).next(),
        serde_json::Value::Object(map) => map.into_iter().next().map(|(_, v)| v),
        _ => None,
    }
    .ok_or_else(|| anyhow!("`nix path-info` returned an unexpected JSON shape"))?;
    serde_json::from_value(entry).context("decoding `nix path-info` entry")
}

pub fn eval_bool_expr(expr: &str) -> Option<bool> {
    eval_json(&["eval", "--json", "--expr", expr])
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct PkgMetadata {
    #[serde(default)]
    pub unfree: bool,
    #[serde(default)]
    pub version: Option<String>,
}

pub const PKG_METADATA_FN: &str = "p: { \
    unfree = p.meta.unfree or false; \
    version = let v = p.version or (builtins.parseDrvName (p.name or \"\")).version; \
              in if v == \"\" then null else v; \
}";

pub const PKG_METADATA_BODY: &str = "{ \
    unfree = p.meta.unfree or false; \
    version = let v = p.version or (builtins.parseDrvName (p.name or \"\")).version; \
              in if v == \"\" then null else v; \
}";

pub fn eval_json<T: for<'de> Deserialize<'de>>(args: &[&str]) -> Option<T> {
    let output = Command::new("nix")
        .args(args)
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    serde_json::from_slice(&output.stdout).ok()
}

/// Run `nix <args>` and return captured stdout on success.
fn run_capture(args: &[&str], label: &str) -> Result<Vec<u8>> {
    let output = Command::new("nix")
        .args(args)
        .stderr(Stdio::inherit())
        .output()
        .with_context(|| format!("spawning `{label}`"))?;
    if !output.status.success() {
        bail!("`{label}` failed: {}", output.status);
    }
    Ok(output.stdout)
}
