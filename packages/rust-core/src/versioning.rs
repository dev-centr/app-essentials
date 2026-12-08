use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InstallChannel {
    Direct,
    Winget,
    Msstore,
    Homebrew,
    PackageManager,
    Scoop,
    Cargo,
    Npm,
    Dev,
}

impl InstallChannel {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Direct => "direct",
            Self::Winget => "winget",
            Self::Msstore => "msstore",
            Self::Homebrew => "homebrew",
            Self::PackageManager => "package_manager",
            Self::Scoop => "scoop",
            Self::Cargo => "cargo",
            Self::Npm => "npm",
            Self::Dev => "dev",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UpdatePolicy {
    Auto,
    NotifyOnly,
    Disabled,
}

impl UpdatePolicy {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::NotifyOnly => "notify_only",
            Self::Disabled => "disabled",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSemver {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub prerelease: String,
}

pub fn parse_semver(raw: &str) -> Option<ParsedSemver> {
    let s = raw.trim().trim_start_matches(['v', 'V']);
    let no_build = s.split('+').next()?;
    let (core, pre) = match no_build.split_once('-') {
        Some((c, p)) => (c, p.to_string()),
        None => (no_build, String::new()),
    };
    let mut parts = core.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next()?.parse().ok()?;
    let patch = parts.next()?.parse().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some(ParsedSemver {
        major,
        minor,
        patch,
        prerelease: pre,
    })
}

pub fn compare_semver(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    match (parse_semver(a), parse_semver(b)) {
        (Some(pa), Some(pb)) => pa
            .major
            .cmp(&pb.major)
            .then(pa.minor.cmp(&pb.minor))
            .then(pa.patch.cmp(&pb.patch))
            .then_with(|| match (pa.prerelease.is_empty(), pb.prerelease.is_empty()) {
                (true, true) => Ordering::Equal,
                (true, false) => Ordering::Greater,
                (false, true) => Ordering::Less,
                (false, false) => pa.prerelease.cmp(&pb.prerelease),
            }),
        _ => a.cmp(b),
    }
}

pub fn is_newer_version(candidate: &str, current: &str) -> bool {
    compare_semver(candidate, current) == std::cmp::Ordering::Greater
}

pub fn normalize_env_prefix(app_id: &str) -> String {
    let mut out = String::new();
    for ch in app_id.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_uppercase());
        } else if !out.is_empty() && !out.ends_with('_') {
            out.push('_');
        }
    }
    out.trim_matches('_').to_string()
}

pub fn read_update_policy(app_id: &str, config_policy: Option<&str>) -> UpdatePolicy {
    let prefix = normalize_env_prefix(app_id);
    let disable_flag = std::env::var(format!("{prefix}_DISABLE_AUTO_UPDATE")).ok();
    let candidates = [
        std::env::var(format!("{prefix}_UPDATE_POLICY")).ok(),
        disable_flag
            .as_deref()
            .filter(|v| *v == "1" || v.eq_ignore_ascii_case("true"))
            .map(|_| "disabled".to_string()),
        std::env::var("DEVCENTR_UPDATE_POLICY").ok(),
        config_policy.map(|s| s.to_string()),
    ];
    for c in candidates.into_iter().flatten() {
        match c.trim().to_ascii_lowercase().as_str() {
            "disabled" | "off" | "none" => return UpdatePolicy::Disabled,
            "notify_only" | "notify" | "manual" => return UpdatePolicy::NotifyOnly,
            "auto" | "enabled" => return UpdatePolicy::Auto,
            _ => {}
        }
    }
    UpdatePolicy::Auto
}

pub fn current_triplet() -> (&'static str, &'static str, String) {
    let os = if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    };
    let arch = if cfg!(target_arch = "aarch64") {
        "arm64"
    } else if cfg!(target_arch = "x86") {
        "x86"
    } else {
        "x64"
    };
    (os, arch, format!("{os}-{arch}"))
}

pub fn detect_install_channel(exe_path: Option<&Path>) -> InstallChannel {
    if let Ok(ov) = std::env::var("DEVCENTR_INSTALL_CHANNEL") {
        match ov.trim().to_ascii_lowercase().as_str() {
            "direct" => return InstallChannel::Direct,
            "winget" => return InstallChannel::Winget,
            "msstore" => return InstallChannel::Msstore,
            "homebrew" => return InstallChannel::Homebrew,
            "package_manager" => return InstallChannel::PackageManager,
            "scoop" => return InstallChannel::Scoop,
            "cargo" => return InstallChannel::Cargo,
            "npm" => return InstallChannel::Npm,
            "dev" => return InstallChannel::Dev,
            _ => {}
        }
    }

    let resolved = exe_path
        .map(PathBuf::from)
        .or_else(|| std::env::current_exe().ok())
        .unwrap_or_default();
    let lower = resolved.to_string_lossy().to_ascii_lowercase().replace('\\', "/");

    if lower.contains("/windowsapps/") {
        InstallChannel::Msstore
    } else if lower.contains("/winget/packages/") || lower.contains("/microsoft/winget/") {
        InstallChannel::Winget
    } else if lower.contains("/scoop/apps/") {
        InstallChannel::Scoop
    } else if lower.contains("/opt/homebrew/")
        || lower.contains("/usr/local/cellar/")
        || lower.contains("/home/linuxbrew/")
    {
        InstallChannel::Homebrew
    } else if lower.contains("/.cargo/bin/") {
        InstallChannel::Cargo
    } else if lower.contains("/node_modules/") {
        InstallChannel::Npm
    } else if lower.starts_with("/usr/bin/")
        || lower.contains("/.nix-profile/")
        || lower.starts_with("/nix/store/")
        || lower.contains("/snap/")
        || lower.contains("/flatpak/")
    {
        InstallChannel::PackageManager
    } else if lower.contains("/target/debug/")
        || lower.contains("/target/release/")
        || lower.contains("/target/x86_64-")
    {
        InstallChannel::Dev
    } else {
        InstallChannel::Direct
    }
}

pub struct AppDirs {
    pub logs_dir: PathBuf,
    pub config_dir: PathBuf,
    pub data_dir: PathBuf,
}

pub fn default_app_dirs(app_id: &str, app_name: &str) -> AppDirs {
    let dir_name = if app_name.is_empty() { app_id } else { app_name };
    if cfg!(target_os = "windows") {
        let home = std::env::var_os("USERPROFILE")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(r"C:\Users\Default"));
        let local = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join("AppData").join("Local"));
        let roaming = std::env::var_os("APPDATA")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join("AppData").join("Roaming"));
        AppDirs {
            logs_dir: local.join(dir_name).join("logs"),
            config_dir: roaming.join(dir_name),
            data_dir: local.join(dir_name),
        }
    } else if cfg!(target_os = "macos") {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/tmp"));
        let support = home.join("Library").join("Application Support").join(dir_name);
        AppDirs {
            logs_dir: home.join("Library").join("Logs").join(dir_name),
            config_dir: support.clone(),
            data_dir: support,
        }
    } else {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/tmp"));
        let state = std::env::var_os("XDG_STATE_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".local").join("state"));
        let config = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".config"));
        let data = std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".local").join("share"));
        AppDirs {
            logs_dir: state.join(app_id).join("logs"),
            config_dir: config.join(app_id),
            data_dir: data.join(app_id),
        }
    }
}

pub fn utc_iso_now() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let days = (secs / 86400) as i64;
    let sod = secs % 86400;
    let h = sod / 3600;
    let m = (sod % 3600) / 60;
    let s = sod % 60;
    // Civil date from days since 1970-01-01 (Howard Hinnant algorithm)
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let mo = mp + if mp < 10 { 3 } else { -9 };
    let yr = y + if mo <= 2 { 1 } else { 0 };
    format!("{yr:04}-{mo:02}-{d:02}T{h:02}:{m:02}:{s:02}Z")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn semver_ordering() {
        assert!(is_newer_version("v0.2.0", "0.1.9"));
        assert!(is_newer_version("1.0.0", "1.0.0-rc.1"));
        assert!(!is_newer_version("0.1.0", "v0.1.0"));
    }

    #[test]
    fn channel_detection() {
        assert_eq!(
            detect_install_channel(Some(Path::new(r"C:\Program Files\WindowsApps\App\app.exe"))),
            InstallChannel::Msstore
        );
        assert_eq!(
            detect_install_channel(Some(Path::new(r"Z:\code\foo\target\debug\foo.exe"))),
            InstallChannel::Dev
        );
        assert_eq!(
            detect_install_channel(Some(Path::new(r"C:\Program Files\Rundock\rundock.exe"))),
            InstallChannel::Direct
        );
    }
}
