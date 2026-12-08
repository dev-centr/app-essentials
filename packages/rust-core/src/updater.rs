use crate::versioning::InstallChannel;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateArtifact {
    pub os: String,
    pub arch: String,
    pub kind: String,
    pub name: String,
    pub url: String,
    pub sha256: String,
    #[serde(default)]
    pub size: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateFeed {
    #[serde(default)]
    pub schema: Option<String>,
    #[serde(default)]
    pub app: Option<String>,
    #[serde(default)]
    pub channel: Option<String>,
    pub version: String,
    #[serde(default)]
    pub build_id: Option<String>,
    #[serde(default)]
    pub published_at: Option<String>,
    #[serde(default)]
    pub release_notes_url: Option<String>,
    #[serde(default)]
    pub notes: Option<String>,
    pub artifacts: Vec<UpdateArtifact>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UpdateStatus {
    Idle,
    Checking,
    UpToDate,
    UpdateAvailable,
    ManagedExternally,
    DisabledByPolicy,
    Downloading,
    ReadyToApply,
    Error,
}

impl UpdateStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Checking => "checking",
            Self::UpToDate => "up_to_date",
            Self::UpdateAvailable => "update_available",
            Self::ManagedExternally => "managed_externally",
            Self::DisabledByPolicy => "disabled_by_policy",
            Self::Downloading => "downloading",
            Self::ReadyToApply => "ready_to_apply",
            Self::Error => "error",
        }
    }
}

pub fn parse_sha256_sums(content: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for raw in content.lines() {
        let line = raw.trim();
        if line.len() < 66 {
            continue;
        }
        let hash = &line[..64];
        if !hash.chars().all(|c| c.is_ascii_hexdigit()) {
            continue;
        }
        let name = line[64..].trim().trim_start_matches('*').trim();
        if !name.is_empty() {
            map.insert(name.to_string(), hash.to_ascii_lowercase());
        }
    }
    map
}

pub fn parse_update_feed_value(val: &serde_json::Value) -> Option<(UpdateFeed, Option<String>)> {
    let obj = val.as_object()?;

    if let Some(ver) = obj.get("version").and_then(|v| v.as_str()) {
        let clean_ver = ver.trim_start_matches(['v', 'V']).to_string();
        let mut artifacts = Vec::new();
        if let Some(art_val) = obj.get("artifacts") {
            if let Some(arr) = art_val.as_array() {
                for item in arr {
                    if let Ok(a) = serde_json::from_value::<UpdateArtifact>(item.clone()) {
                        artifacts.push(a);
                    }
                }
            } else if let Some(map) = art_val.as_object() {
                for (plat_key, kinds_val) in map {
                    let mut parts = plat_key.splitn(2, '-');
                    let os_part = parts.next().unwrap_or("windows");
                    let arch_part = parts.next().unwrap_or("x64");
                    if let Some(kinds) = kinds_val.as_object() {
                        for (kind_key, item_val) in kinds {
                            if let Some(item) = item_val.as_object() {
                                let url = item.get("url").and_then(|v| v.as_str()).unwrap_or("");
                                let sha = item.get("sha256").and_then(|v| v.as_str()).unwrap_or("");
                                if url.is_empty() || sha.is_empty() {
                                    continue;
                                }
                                let fallback_name = url.rsplit('/').next().unwrap_or("installer");
                                let name = item
                                    .get("name")
                                    .and_then(|v| v.as_str())
                                    .unwrap_or(fallback_name);
                                artifacts.push(UpdateArtifact {
                                    os: os_part.to_string(),
                                    arch: arch_part.to_string(),
                                    kind: if kind_key == "setup" {
                                        if os_part == "windows" {
                                            "nsis".to_string()
                                        } else {
                                            "installer".to_string()
                                        }
                                    } else {
                                        kind_key.clone()
                                    },
                                    name: name.to_string(),
                                    url: url.to_string(),
                                    sha256: sha.to_ascii_lowercase(),
                                    size: item.get("size").and_then(|v| v.as_u64()),
                                });
                            }
                        }
                    }
                }
            }
        }
        return Some((
            UpdateFeed {
                schema: obj.get("schema").and_then(|v| v.as_str()).map(str::to_string),
                app: obj.get("app").and_then(|v| v.as_str()).map(str::to_string),
                channel: Some(
                    obj.get("channel")
                        .and_then(|v| v.as_str())
                        .unwrap_or("stable")
                        .to_string(),
                ),
                version: clean_ver,
                build_id: obj.get("buildId").and_then(|v| v.as_str()).map(str::to_string),
                published_at: obj
                    .get("publishedAt")
                    .and_then(|v| v.as_str())
                    .map(str::to_string),
                release_notes_url: obj
                    .get("releaseNotesUrl")
                    .and_then(|v| v.as_str())
                    .map(str::to_string),
                notes: obj.get("notes").and_then(|v| v.as_str()).map(str::to_string),
                artifacts,
            },
            None,
        ));
    }

    if let Some(tag) = obj.get("tag_name").and_then(|v| v.as_str()) {
        let version = tag.trim_start_matches(['v', 'V']).to_string();
        let mut sums_url = None;
        let mut artifacts = Vec::new();
        if let Some(assets) = obj.get("assets").and_then(|v| v.as_array()) {
            for asset in assets {
                let name = asset.get("name").and_then(|v| v.as_str()).unwrap_or("");
                let url = asset
                    .get("browser_download_url")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                let lower = name.to_ascii_lowercase();
                if lower == "sha256sums" || lower == "sha256sums.txt" {
                    sums_url = Some(url.to_string());
                    continue;
                }
                if name.is_empty() || url.is_empty() || lower == "latest.json" {
                    continue;
                }
                let os = if lower.contains("win") || lower.ends_with(".exe") || lower.ends_with(".msi")
                {
                    "windows"
                } else if lower.contains("mac") || lower.contains("darwin") || lower.ends_with(".dmg")
                {
                    "macos"
                } else {
                    "linux"
                };
                let arch = if lower.contains("arm64") || lower.contains("aarch64") {
                    "arm64"
                } else if lower.contains("x86") || lower.contains("i686") {
                    "x86"
                } else {
                    "x64"
                };
                let kind = if lower.ends_with(".msi") {
                    "msi"
                } else if lower.contains("setup") && lower.ends_with(".exe") {
                    "nsis"
                } else if lower.ends_with(".dmg") {
                    "dmg"
                } else if lower.ends_with(".appimage") {
                    "appimage"
                } else if lower.ends_with(".zip") {
                    "zip"
                } else {
                    "portable"
                };
                artifacts.push(UpdateArtifact {
                    os: os.to_string(),
                    arch: arch.to_string(),
                    kind: kind.to_string(),
                    name: name.to_string(),
                    url: url.to_string(),
                    sha256: String::new(),
                    size: asset.get("size").and_then(|v| v.as_u64()),
                });
            }
        }
        return Some((
            UpdateFeed {
                schema: None,
                app: None,
                channel: Some("stable".to_string()),
                version,
                build_id: None,
                published_at: obj
                    .get("published_at")
                    .and_then(|v| v.as_str())
                    .map(str::to_string),
                release_notes_url: obj
                    .get("html_url")
                    .and_then(|v| v.as_str())
                    .map(str::to_string),
                notes: None,
                artifacts,
            },
            sums_url,
        ));
    }

    None
}

fn kind_rank(os: &str, kind: &str) -> u8 {
    let k = kind.to_ascii_lowercase();
    match os {
        "windows" => match k.as_str() {
            "nsis" => 0,
            "msi" => 1,
            "portable" => 2,
            "zip" => 3,
            _ => 10,
        },
        "macos" => match k.as_str() {
            "dmg" => 0,
            "pkg" => 1,
            "zip" => 2,
            _ => 10,
        },
        _ => match k.as_str() {
            "appimage" => 0,
            "deb" => 1,
            "tar.gz" => 2,
            "zip" => 3,
            _ => 10,
        },
    }
}

pub fn select_best_artifact<'a>(
    artifacts: &'a [UpdateArtifact],
    target_os: &str,
    target_arch: &str,
) -> Option<&'a UpdateArtifact> {
    artifacts
        .iter()
        .filter(|a| {
            a.os.eq_ignore_ascii_case(target_os)
                && (a.arch.eq_ignore_ascii_case(target_arch) || a.arch == "universal")
        })
        .min_by_key(|a| kind_rank(target_os, &a.kind))
}

pub fn managed_upgrade_command(
    channel: InstallChannel,
    repo_slug: &str,
    winget_id: Option<&str>,
    ms_store_url: Option<&str>,
    homebrew_cask: Option<&str>,
) -> Option<String> {
    let pkg_name = repo_slug.rsplit('/').next().unwrap_or(repo_slug);
    match channel {
        InstallChannel::Winget => Some(match winget_id {
            Some(id) if !id.is_empty() => format!("winget upgrade --id {id}"),
            _ => "winget upgrade".to_string(),
        }),
        InstallChannel::Msstore => Some(
            ms_store_url
                .filter(|s| !s.is_empty())
                .unwrap_or("Update via Microsoft Store Library")
                .to_string(),
        ),
        InstallChannel::Homebrew => Some(match homebrew_cask {
            Some(c) if !c.is_empty() => format!("brew upgrade --cask {c}"),
            _ => "brew upgrade".to_string(),
        }),
        InstallChannel::PackageManager => Some("Update via your system package manager".to_string()),
        InstallChannel::Scoop => Some(format!("scoop update {pkg_name}")),
        InstallChannel::Cargo => Some(format!("cargo install --locked {pkg_name}")),
        InstallChannel::Npm => Some(format!("pnpm up -g {pkg_name}")),
        InstallChannel::Direct | InstallChannel::Dev => None,
    }
}

pub fn fetch_feed_with_fallback(
    repo_slug: &str,
    explicit_feed_url: Option<&str>,
) -> Result<UpdateFeed, String> {
    let mut urls = Vec::new();
    if let Some(u) = explicit_feed_url {
        if !u.is_empty() {
            urls.push(u.to_string());
        }
    }
    if !repo_slug.is_empty() {
        urls.push(format!(
            "https://github.com/{repo_slug}/releases/latest/download/latest.json"
        ));
        urls.push(format!(
            "https://api.github.com/repos/{repo_slug}/releases/latest"
        ));
    }

    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(12))
        .build();

    for url in urls {
        let Ok(resp) = agent
            .get(&url)
            .set("Accept", "application/json")
            .set("User-Agent", "devcentr-app-essentials/0.1.0")
            .call()
        else {
            continue;
        };
        let Ok(val) = resp.into_json::<serde_json::Value>() else {
            continue;
        };
        let Some((mut feed, sums_url)) = parse_update_feed_value(&val) else {
            continue;
        };
        if let Some(s_url) = sums_url {
            if let Ok(sum_resp) = agent
                .get(&s_url)
                .set("User-Agent", "devcentr-app-essentials/0.1.0")
                .call()
            {
                if let Ok(text) = sum_resp.into_string() {
                    let sums = parse_sha256_sums(&text);
                    for a in &mut feed.artifacts {
                        if a.sha256.is_empty() {
                            if let Some(h) = sums.get(&a.name) {
                                a.sha256 = h.clone();
                            }
                        }
                    }
                }
            }
        }
        return Ok(feed);
    }

    Err("Could not reach release update feed.".to_string())
}

pub fn verify_file_sha256(path: &Path, expected_hex: &str) -> Result<bool, String> {
    if expected_hex.len() != 64 {
        return Ok(false);
    }
    let mut f = File::open(path).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 32 * 1024];
    loop {
        let n = f.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest = hasher.finalize();
    let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    Ok(hex == expected_hex.to_ascii_lowercase())
}

pub fn download_and_verify_artifact(
    artifact: &UpdateArtifact,
    staging_dir: &Path,
) -> Result<PathBuf, String> {
    if artifact.sha256.len() != 64 {
        return Err("Refusing update without valid SHA-256 verification hash".to_string());
    }
    fs::create_dir_all(staging_dir).map_err(|e| e.to_string())?;
    let dest = staging_dir.join(&artifact.name);
    let part = staging_dir.join(format!("{}.part", artifact.name));

    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(120))
        .build();
    let resp = agent
        .get(&artifact.url)
        .set("User-Agent", "devcentr-app-essentials/0.1.0")
        .call()
        .map_err(|e| format!("Download failed: {e}"))?;

    let mut reader = resp.into_reader();
    let mut out = File::create(&part).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 32 * 1024];
    loop {
        let n = reader.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        out.write_all(&buf[..n]).map_err(|e| e.to_string())?;
        hasher.update(&buf[..n]);
    }
    out.flush().map_err(|e| e.to_string())?;
    drop(out);

    let actual: String = hasher.finalize().iter().map(|b| format!("{b:02x}")).collect();
    if actual != artifact.sha256.to_ascii_lowercase() {
        let _ = fs::remove_file(&part);
        return Err(format!(
            "SHA-256 mismatch for {}: expected {}, got {}",
            artifact.name, artifact.sha256, actual
        ));
    }
    if dest.exists() {
        let _ = fs::remove_file(&dest);
    }
    fs::rename(&part, &dest).map_err(|e| e.to_string())?;
    Ok(dest)
}

#[cfg(target_os = "windows")]
fn ps_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "''"))
}

pub fn launch_quit_first_installer(
    staged_path: &Path,
    target_exe: &Path,
    staging_dir: &Path,
    relaunch_after_install: bool,
    extra_args: &[String],
) -> Result<(), String> {
    fs::create_dir_all(staging_dir).map_err(|e| e.to_string())?;
    let pid = std::process::id();
    let ext = staged_path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();

    #[cfg(target_os = "windows")]
    {
        let script_path = staging_dir.join("apply-once.ps1");
        let staged_s = staged_path.to_string_lossy();
        let target_s = target_exe.to_string_lossy();
        let mut body = String::new();
        body.push_str("$ErrorActionPreference = 'Stop'\n");
        body.push_str(&format!("$pidToWait = {pid}\n"));
        body.push_str("for ($i = 0; $i -lt 120; $i++) {\n");
        body.push_str("  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }\n");
        body.push_str("  Start-Sleep -Milliseconds 250\n");
        body.push_str("}\n");
        if ext == "zip" {
            body.push_str(&format!("$dest = Split-Path -Parent {}\n", ps_quote(&target_s)));
            body.push_str(&format!(
                "Expand-Archive -LiteralPath {} -DestinationPath $dest -Force\n",
                ps_quote(&staged_s)
            ));
        } else if ext == "msi" {
            body.push_str(&format!(
                "Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', {}, '/passive', '/norestart') -Wait -WindowStyle Hidden\n",
                ps_quote(&staged_s)
            ));
        } else {
            let args_expr = if extra_args.is_empty() {
                "'/S'".to_string()
            } else {
                extra_args
                    .iter()
                    .map(|a| ps_quote(a))
                    .collect::<Vec<_>>()
                    .join(", ")
            };
            body.push_str(&format!(
                "Start-Process -FilePath {} -ArgumentList @({args_expr}) -Wait -WindowStyle Hidden\n",
                ps_quote(&staged_s)
            ));
        }
        if relaunch_after_install {
            body.push_str(&format!(
                "if (Test-Path -LiteralPath {}) {{ Start-Process -FilePath {} }}\n",
                ps_quote(&target_s),
                ps_quote(&target_s)
            ));
        }
        body.push_str("Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n");
        fs::write(&script_path, body).map_err(|e| e.to_string())?;

        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x0100_0000;

        let mut cmd = Command::new("powershell.exe");
        cmd.args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-WindowStyle",
            "Hidden",
            "-File",
        ])
        .arg(&script_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB);

        if cmd.spawn().is_err() {
            Command::new("powershell.exe")
                .args([
                    "-NoProfile",
                    "-NonInteractive",
                    "-ExecutionPolicy",
                    "Bypass",
                    "-WindowStyle",
                    "Hidden",
                    "-File",
                ])
                .arg(&script_path)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP)
                .spawn()
                .map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    #[cfg(not(target_os = "windows"))]
    {
        let script_path = staging_dir.join("apply-once.sh");
        let staged_s = staged_path.to_string_lossy();
        let target_s = target_exe.to_string_lossy();
        let mut body = format!(
            "#!/bin/sh\nPID_TO_WAIT={pid}\ni=0\nwhile kill -0 \"$PID_TO_WAIT\" 2>/dev/null && [ $i -lt 120 ]; do sleep 0.25; i=$((i+1)); done\n"
        );
        if ext == "appimage" || ext.is_empty() {
            body.push_str(&format!(
                "chmod +x \"{staged_s}\" && mv -f \"{staged_s}\" \"{target_s}\"\n"
            ));
            if relaunch_after_install {
                body.push_str(&format!("\"{target_s}\" >/dev/null 2>&1 &\n"));
            }
        } else if cfg!(target_os = "macos") {
            body.push_str(&format!("open \"{staged_s}\"\n"));
        } else {
            body.push_str(&format!("xdg-open \"{staged_s}\" >/dev/null 2>&1 &\n"));
        }
        body.push_str("rm -f \"$0\"\n");
        fs::write(&script_path, body).map_err(|e| e.to_string())?;
        Command::new("/bin/sh")
            .arg(&script_path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}
