use crate::diagnostics::{
    copy_to_clipboard, export_debug_dump, format_debug_report_markdown, open_path_externally,
    os_summary, DebugContext,
};
use crate::logging::{AppLogger, LogLevel};
use crate::updater::{
    download_and_verify_artifact, fetch_feed_with_fallback, launch_quit_first_installer,
    managed_upgrade_command, select_best_artifact, UpdateArtifact, UpdateStatus,
};
use crate::versioning::{
    current_triplet, default_app_dirs, detect_install_channel, is_newer_version,
    read_update_policy, utc_iso_now, InstallChannel, UpdatePolicy,
};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

pub type DaemonStatusFn = Arc<dyn Fn() -> String + Send + Sync>;
pub type ExtraDebugFieldsFn = Arc<dyn Fn() -> BTreeMap<String, String> + Send + Sync>;
pub type HookFn = Arc<dyn Fn() + Send + Sync>;

#[derive(Clone)]
pub struct AppEssentialsConfig {
    pub app_id: String,
    pub app_name: String,
    pub version: String,
    pub build_id: Option<String>,
    pub commit_sha: Option<String>,
    pub repo_slug: String,
    pub feed_url: Option<String>,
    pub toolkit: String,
    pub winget_id: Option<String>,
    pub ms_store_url: Option<String>,
    pub homebrew_cask: Option<String>,
    pub logs_dir: Option<PathBuf>,
    pub config_dir: Option<PathBuf>,
    pub data_dir: Option<PathBuf>,
    pub executable_path: Option<PathBuf>,
    pub daemon_status_provider: Option<DaemonStatusFn>,
    pub extra_fields_provider: Option<ExtraDebugFieldsFn>,
    pub on_before_apply_update: Option<HookFn>,
    pub on_request_quit: Option<HookFn>,
    pub quiet_installer_args: Vec<String>,
    pub relaunch_after_install: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdatesDiagnosticsSnapshot {
    pub app_id: String,
    pub app_name: String,
    pub current_version: String,
    pub build_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub commit_sha: Option<String>,
    pub triplet: String,
    pub toolkit: String,
    pub install_channel: String,
    pub update_policy: String,
    pub update_status: String,
    pub status_message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub latest_version: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_checked_at: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub release_notes_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub managed_command: Option<String>,
    pub can_apply: bool,
    pub auto_check_enabled: bool,
    pub verbose_logging: bool,
    pub log_file_path: String,
    pub logs_dir: String,
    pub config_dir: String,
    pub data_dir: String,
    pub executable_path: String,
    pub os_version: String,
    pub daemon_status: String,
    pub debug_report_markdown: String,
    pub recent_log_tail: Vec<String>,
}

struct MutableState {
    auto_check_enabled: bool,
    update_status: UpdateStatus,
    status_message: String,
    latest_version: Option<String>,
    last_checked_at: Option<String>,
    release_notes_url: Option<String>,
    pending_artifact: Option<UpdateArtifact>,
}

pub struct AppEssentialsManager {
    pub config: AppEssentialsConfig,
    pub logger: AppLogger,
    pub install_channel: InstallChannel,
    pub os_name: &'static str,
    pub arch_name: &'static str,
    pub triplet: String,
    pub logs_dir: PathBuf,
    pub config_dir: PathBuf,
    pub data_dir: PathBuf,
    pub executable_path: PathBuf,
    state: Mutex<MutableState>,
}

impl AppEssentialsManager {
    pub fn new(config: AppEssentialsConfig) -> Self {
        let exe = config
            .executable_path
            .clone()
            .or_else(|| std::env::current_exe().ok())
            .unwrap_or_default();
        let (os_name, arch_name, triplet) = current_triplet();
        let install_channel = detect_install_channel(Some(&exe));
        let defaults = default_app_dirs(&config.app_id, &config.app_name);
        let logs_dir = config.logs_dir.clone().unwrap_or(defaults.logs_dir);
        let config_dir = config.config_dir.clone().unwrap_or(defaults.config_dir);
        let data_dir = config.data_dir.clone().unwrap_or(defaults.data_dir);
        let clean_ver = config.version.trim_start_matches('v').to_string();
        let build_id = config.build_id.clone().unwrap_or_else(|| clean_ver.clone());

        let logger = AppLogger::new(
            &config.app_id,
            &config.app_name,
            &clean_ver,
            &build_id,
            &triplet,
            install_channel.as_str(),
            logs_dir.clone(),
            false,
        );

        let policy = read_update_policy(&config.app_id, None);
        let (update_status, status_message) = if policy == UpdatePolicy::Disabled {
            (
                UpdateStatus::DisabledByPolicy,
                "Automatic updates disabled by environment/enterprise policy.".to_string(),
            )
        } else if install_channel != InstallChannel::Direct {
            (
                UpdateStatus::ManagedExternally,
                format!(
                    "Managed by {}. Check will still report newer releases.",
                    install_channel.as_str()
                ),
            )
        } else {
            (
                UpdateStatus::Idle,
                "Click Check for updates to query the release feed.".to_string(),
            )
        };

        Self {
            config,
            logger,
            install_channel,
            os_name,
            arch_name,
            triplet,
            logs_dir,
            config_dir,
            data_dir,
            executable_path: exe,
            state: Mutex::new(MutableState {
                auto_check_enabled: true,
                update_status,
                status_message,
                latest_version: None,
                last_checked_at: None,
                release_notes_url: None,
                pending_artifact: None,
            }),
        }
    }

    pub fn get_snapshot(&self) -> UpdatesDiagnosticsSnapshot {
        let policy = read_update_policy(&self.config.app_id, None);
        let clean_ver = self.config.version.trim_start_matches('v').to_string();
        let build_id = self
            .config
            .build_id
            .clone()
            .unwrap_or_else(|| clean_ver.clone());
        let daemon_status = self
            .config
            .daemon_status_provider
            .as_ref()
            .map(|f| f())
            .unwrap_or_else(|| "standalone".to_string());
        let extra_fields = self
            .config
            .extra_fields_provider
            .as_ref()
            .map(|f| f())
            .unwrap_or_default();
        let recent_log_tail = self.logger.read_tail(25);
        let managed_command = managed_upgrade_command(
            self.install_channel,
            &self.config.repo_slug,
            self.config.winget_id.as_deref(),
            self.config.ms_store_url.as_deref(),
            self.config.homebrew_cask.as_deref(),
        );

        let st = self.state.lock().unwrap();
        let can_apply = policy == UpdatePolicy::Auto
            && self.install_channel == InstallChannel::Direct
            && st
                .pending_artifact
                .as_ref()
                .map(|a| a.sha256.len() == 64)
                .unwrap_or(false)
            && matches!(
                st.update_status,
                UpdateStatus::UpdateAvailable | UpdateStatus::ReadyToApply
            );

        let report = format_debug_report_markdown(&DebugContext {
            app_id: self.config.app_id.clone(),
            app_name: self.config.app_name.clone(),
            version: clean_ver.clone(),
            build_id: build_id.clone(),
            commit_sha: self.config.commit_sha.clone(),
            triplet: self.triplet.clone(),
            toolkit: self.config.toolkit.clone(),
            install_channel: self.install_channel.as_str().to_string(),
            update_policy: policy.as_str().to_string(),
            executable_path: self.executable_path.to_string_lossy().to_string(),
            config_dir: self.config_dir.to_string_lossy().to_string(),
            data_dir: self.data_dir.to_string_lossy().to_string(),
            logs_dir: self.logs_dir.to_string_lossy().to_string(),
            log_file_path: self.logger.log_file_path.to_string_lossy().to_string(),
            daemon_status: daemon_status.clone(),
            extra_fields,
            recent_log_tail: recent_log_tail.clone(),
        });

        UpdatesDiagnosticsSnapshot {
            app_id: self.config.app_id.clone(),
            app_name: self.config.app_name.clone(),
            current_version: clean_ver,
            build_id,
            commit_sha: self.config.commit_sha.clone(),
            triplet: self.triplet.clone(),
            toolkit: self.config.toolkit.clone(),
            install_channel: self.install_channel.as_str().to_string(),
            update_policy: policy.as_str().to_string(),
            update_status: st.update_status.as_str().to_string(),
            status_message: st.status_message.clone(),
            latest_version: st.latest_version.clone(),
            last_checked_at: st.last_checked_at.clone(),
            release_notes_url: st.release_notes_url.clone(),
            managed_command,
            can_apply,
            auto_check_enabled: st.auto_check_enabled,
            verbose_logging: self.logger.is_verbose(),
            log_file_path: self.logger.log_file_path.to_string_lossy().to_string(),
            logs_dir: self.logs_dir.to_string_lossy().to_string(),
            config_dir: self.config_dir.to_string_lossy().to_string(),
            data_dir: self.data_dir.to_string_lossy().to_string(),
            executable_path: self.executable_path.to_string_lossy().to_string(),
            os_version: os_summary(),
            daemon_status,
            debug_report_markdown: report,
            recent_log_tail,
        }
    }

    pub fn check_for_updates(&self) -> UpdatesDiagnosticsSnapshot {
        let policy = read_update_policy(&self.config.app_id, None);
        if policy == UpdatePolicy::Disabled {
            let mut st = self.state.lock().unwrap();
            st.update_status = UpdateStatus::DisabledByPolicy;
            st.status_message = "Update checks are disabled by policy.".to_string();
            drop(st);
            return self.get_snapshot();
        }

        {
            let mut st = self.state.lock().unwrap();
            st.update_status = UpdateStatus::Checking;
            st.status_message = "Checking for updates…".to_string();
        }
        self.logger.info(&format!(
            "Checking updates from {}",
            self.config
                .feed_url
                .as_deref()
                .unwrap_or(&self.config.repo_slug)
        ));

        match fetch_feed_with_fallback(&self.config.repo_slug, self.config.feed_url.as_deref()) {
            Err(err) => {
                let mut st = self.state.lock().unwrap();
                st.last_checked_at = Some(utc_iso_now());
                st.update_status = UpdateStatus::Error;
                st.status_message = err.clone();
                drop(st);
                self.logger.warn(&err);
            }
            Ok(feed) => {
                let artifact =
                    select_best_artifact(&feed.artifacts, self.os_name, self.arch_name).cloned();
                let notes_url = feed.release_notes_url.clone().or_else(|| {
                    (!self.config.repo_slug.is_empty()).then(|| {
                        format!(
                            "https://github.com/{}/releases/tag/v{}",
                            self.config.repo_slug, feed.version
                        )
                    })
                });
                let mut st = self.state.lock().unwrap();
                st.last_checked_at = Some(utc_iso_now());
                st.latest_version = Some(feed.version.clone());
                st.release_notes_url = notes_url;
                st.pending_artifact = artifact.clone();

                if !is_newer_version(&feed.version, &self.config.version) {
                    st.update_status = UpdateStatus::UpToDate;
                    st.status_message = format!(
                        "Up to date (v{}).",
                        self.config.version.trim_start_matches('v')
                    );
                } else if self.install_channel != InstallChannel::Direct {
                    let cmd = managed_upgrade_command(
                        self.install_channel,
                        &self.config.repo_slug,
                        self.config.winget_id.as_deref(),
                        self.config.ms_store_url.as_deref(),
                        self.config.homebrew_cask.as_deref(),
                    )
                    .unwrap_or_else(|| self.install_channel.as_str().to_string());
                    st.update_status = UpdateStatus::ManagedExternally;
                    st.status_message = format!(
                        "Version v{} is available. Upgrade via {cmd}.",
                        feed.version
                    );
                } else {
                    st.update_status = UpdateStatus::UpdateAvailable;
                    st.status_message = match &artifact {
                        Some(a) if a.sha256.len() == 64 => {
                            format!("Version v{} is available ({}).", feed.version, a.name)
                        }
                        _ => format!(
                            "Version v{} is available on GitHub Releases (no verified direct installer for {}).",
                            feed.version, self.triplet
                        ),
                    };
                }
                let msg = st.status_message.clone();
                drop(st);
                self.logger.info(&msg);
            }
        }
        self.get_snapshot()
    }

    pub fn install_update(&self) -> UpdatesDiagnosticsSnapshot {
        let (artifact, latest) = {
            let st = self.state.lock().unwrap();
            (st.pending_artifact.clone(), st.latest_version.clone())
        };
        let Some(art) = artifact else {
            let mut st = self.state.lock().unwrap();
            st.update_status = UpdateStatus::Error;
            st.status_message = "No verified direct-install update artifact is available.".to_string();
            drop(st);
            return self.get_snapshot();
        };
        if self.install_channel != InstallChannel::Direct {
            let mut st = self.state.lock().unwrap();
            st.update_status = UpdateStatus::ManagedExternally;
            st.status_message = "Direct installer swap is disabled for externally managed builds.".to_string();
            drop(st);
            return self.get_snapshot();
        }

        let staging_dir = self
            .data_dir
            .join("updates")
            .join(latest.as_deref().unwrap_or("latest"));

        {
            let mut st = self.state.lock().unwrap();
            st.update_status = UpdateStatus::Downloading;
            st.status_message = format!("Downloading {}…", art.name);
        }

        match download_and_verify_artifact(&art, &staging_dir) {
            Err(e) => {
                let mut st = self.state.lock().unwrap();
                st.update_status = UpdateStatus::Error;
                st.status_message = format!("Update failed: {e}");
                drop(st);
                self.logger.error(&format!("Update download/verify failed: {e}"));
            }
            Ok(staged_path) => {
                if let Some(hook) = &self.config.on_before_apply_update {
                    hook();
                }
                if let Err(e) = launch_quit_first_installer(
                    &staged_path,
                    &self.executable_path,
                    &staging_dir,
                    self.config.relaunch_after_install,
                    &self.config.quiet_installer_args,
                ) {
                    let mut st = self.state.lock().unwrap();
                    st.update_status = UpdateStatus::Error;
                    st.status_message = format!("Failed to launch updater: {e}");
                    drop(st);
                    self.logger.error(&format!("Failed to launch updater: {e}"));
                    return self.get_snapshot();
                }
                {
                    let mut st = self.state.lock().unwrap();
                    st.update_status = UpdateStatus::ReadyToApply;
                    st.status_message = format!(
                        "Verified SHA-256 and staged {}. Restarting to apply…",
                        art.name
                    );
                }
                self.logger.info(&format!("Launched quit-first installer for {}", art.name));
                if let Some(quit_fn) = &self.config.on_request_quit {
                    quit_fn();
                }
            }
        }
        self.get_snapshot()
    }

    pub fn set_auto_check(&self, enabled: bool) -> UpdatesDiagnosticsSnapshot {
        if let Ok(mut st) = self.state.lock() {
            st.auto_check_enabled = enabled;
        }
        self.logger.info(if enabled {
            "Automatic startup update check enabled"
        } else {
            "Automatic startup update check disabled"
        });
        self.get_snapshot()
    }

    pub fn set_verbose_logging(&self, enabled: bool) -> UpdatesDiagnosticsSnapshot {
        self.logger.set_verbose(enabled);
        self.get_snapshot()
    }

    pub fn copy_debug_info(&self) -> (bool, String) {
        let report = self.get_snapshot().debug_report_markdown;
        let copied = copy_to_clipboard(&report);
        (copied, report)
    }

    pub fn export_debug_dump_file(&self, destination: Option<&str>) -> Result<String, String> {
        let report = self.get_snapshot().debug_report_markdown;
        let dest_path = destination.map(PathBuf::from);
        let out = export_debug_dump(
            &self.logs_dir,
            &self.config.app_id,
            &report,
            dest_path.as_deref(),
        )
        .map_err(|e| e.to_string())?;
        let s = out.to_string_lossy().to_string();
        self.logger.info(&format!("Exported redacted debug dump to {s}"));
        Ok(s)
    }

    pub fn open_log_file(&self) -> (bool, String) {
        let opened = open_path_externally(&self.logger.log_file_path);
        (opened, self.logger.log_file_path.to_string_lossy().to_string())
    }

    pub fn open_logs_folder(&self) -> (bool, String) {
        let opened = open_path_externally(&self.logs_dir);
        (opened, self.logs_dir.to_string_lossy().to_string())
    }

    pub fn read_log_tail(&self, max_lines: Option<usize>) -> Vec<String> {
        self.logger.read_tail(max_lines.unwrap_or(30))
    }

    pub fn log_client_event(&self, level: &str, message: &str) {
        let lvl = match level.to_ascii_lowercase().as_str() {
            "debug" => LogLevel::Debug,
            "warn" => LogLevel::Warn,
            "error" => LogLevel::Error,
            _ => LogLevel::Info,
        };
        self.logger.log(lvl, message);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn manager_creates_logs_and_redacted_dump() {
        let tmp = std::env::temp_dir().join("app_essentials_rust_mgr_test");
        let _ = std::fs::remove_dir_all(&tmp);
        let mut fields = BTreeMap::new();
        fields.insert("SECRET_TOKEN".to_string(), "ghp_1234567890abcdef".to_string());
        let fields_arc = Arc::new(fields);
        let mgr = AppEssentialsManager::new(AppEssentialsConfig {
            app_id: "demo-rust".to_string(),
            app_name: "DemoRust".to_string(),
            version: "0.1.0".to_string(),
            build_id: Some("0.1.0+deadbeef".to_string()),
            commit_sha: Some("deadbeef".to_string()),
            repo_slug: "dev-centr/demo".to_string(),
            feed_url: None,
            toolkit: "Tauri v2".to_string(),
            winget_id: None,
            ms_store_url: None,
            homebrew_cask: None,
            logs_dir: Some(tmp.join("logs")),
            config_dir: Some(tmp.join("config")),
            data_dir: Some(tmp.join("data")),
            executable_path: Some(PathBuf::from(r"C:\Program Files\Demo\Demo.exe")),
            daemon_status_provider: None,
            extra_fields_provider: Some(Arc::new(move || (*fields_arc).clone())),
            on_before_apply_update: None,
            on_request_quit: None,
            quiet_installer_args: vec![],
            relaunch_after_install: true,
        });
        let snap = mgr.get_snapshot();
        assert_eq!(snap.install_channel, "direct");
        assert!(snap.debug_report_markdown.contains("**SECRET_TOKEN**: [REDACTED]"));
        assert!(!snap.debug_report_markdown.contains("ghp_1234567890abcdef"));
        let dumped = mgr.export_debug_dump_file(None).unwrap();
        assert!(Path::new(&dumped).exists());
        let _ = std::fs::remove_dir_all(&tmp);
    }
}
