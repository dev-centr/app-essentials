use crate::redaction::{redact_key_value, redact_text};
use crate::versioning::utc_iso_now;
use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

pub struct DebugContext {
    pub app_id: String,
    pub app_name: String,
    pub version: String,
    pub build_id: String,
    pub commit_sha: Option<String>,
    pub triplet: String,
    pub toolkit: String,
    pub install_channel: String,
    pub update_policy: String,
    pub executable_path: String,
    pub config_dir: String,
    pub data_dir: String,
    pub logs_dir: String,
    pub log_file_path: String,
    pub daemon_status: String,
    pub extra_fields: BTreeMap<String, String>,
    pub recent_log_tail: Vec<String>,
}

pub fn os_summary() -> String {
    format!("{} ({})", std::env::consts::OS, std::env::consts::ARCH)
}

pub fn format_debug_report_markdown(ctx: &DebugContext) -> String {
    let clean_ver = ctx.version.trim_start_matches('v');
    let mut out = String::new();
    out.push_str(&format!("# {} Diagnostics\n\n", ctx.app_name));
    out.push_str(&format!("- **App**: {} (`{}`)\n", ctx.app_name, ctx.app_id));
    out.push_str(&format!("- **Version**: v{clean_ver} (`{}`)\n", ctx.build_id));
    if let Some(sha) = &ctx.commit_sha {
        if !sha.is_empty() {
            out.push_str(&format!("- **Commit**: `{sha}`\n"));
        }
    }
    out.push_str(&format!("- **Platform**: {} / `{}`\n", os_summary(), ctx.triplet));
    out.push_str(&format!("- **Toolkit**: {}\n", ctx.toolkit));
    out.push_str(&format!(
        "- **Install Channel**: `{}` (policy: `{}`)\n",
        ctx.install_channel, ctx.update_policy
    ));
    out.push_str(&format!("- **Executable**: `{}`\n", redact_text(&ctx.executable_path)));
    out.push_str(&format!("- **Config Dir**: `{}`\n", redact_text(&ctx.config_dir)));
    out.push_str(&format!("- **Data Dir**: `{}`\n", redact_text(&ctx.data_dir)));
    out.push_str(&format!("- **Log File**: `{}`\n", redact_text(&ctx.log_file_path)));
    out.push_str(&format!("- **Companion Daemon**: {}\n", redact_text(&ctx.daemon_status)));

    for (k, v) in &ctx.extra_fields {
        out.push_str(&format!("- **{k}**: {}\n", redact_key_value(k, v)));
    }

    if !ctx.recent_log_tail.is_empty() {
        out.push_str("\n## Recent Log Tail\n\n```text\n");
        for l in &ctx.recent_log_tail {
            out.push_str(&redact_text(l));
            out.push('\n');
        }
        out.push_str("```\n");
    }
    out
}

pub fn export_debug_dump(
    logs_dir: &Path,
    app_id: &str,
    report_markdown: &str,
    destination: Option<&Path>,
) -> std::io::Result<PathBuf> {
    let stamp = utc_iso_now().replace([':', '.'], "-");
    let target = match destination {
        Some(p) => p.to_path_buf(),
        None => logs_dir
            .join("dumps")
            .join(format!("{app_id}-debug-{stamp}.txt")),
    };
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(&target, redact_text(report_markdown))?;
    Ok(target)
}

pub fn copy_to_clipboard(text: &str) -> bool {
    #[cfg(target_os = "windows")]
    {
        // Use PowerShell Set-Clipboard quietly with CREATE_NO_WINDOW
        let mut cmd = Command::new("powershell.exe");
        cmd.args([
            "-NoProfile",
            "-NonInteractive",
            "-WindowStyle",
            "Hidden",
            "-Command",
            "$inputText = [Console]::In.ReadToEnd(); Set-Clipboard -Value $inputText",
        ])
        .creation_flags(0x0800_0000)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
        if let Ok(mut child) = cmd.spawn() {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(text.as_bytes());
            }
            return child.wait().map(|s| s.success()).unwrap_or(false);
        }
        false
    }
    #[cfg(target_os = "macos")]
    {
        if let Ok(mut child) = Command::new("pbcopy")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
        {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(text.as_bytes());
            }
            return child.wait().map(|s| s.success()).unwrap_or(false);
        }
        false
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        for (prog, args) in [
            ("wl-copy", &[][..]),
            ("xclip", &["-selection", "clipboard"][..]),
            ("xsel", &["--clipboard", "--input"][..]),
        ] {
            if let Ok(mut child) = Command::new(prog)
                .args(args)
                .stdin(Stdio::piped())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
            {
                if let Some(mut stdin) = child.stdin.take() {
                    let _ = stdin.write_all(text.as_bytes());
                }
                if child.wait().map(|s| s.success()).unwrap_or(false) {
                    return true;
                }
            }
        }
        false
    }
}

pub fn open_path_externally(path: &Path) -> bool {
    #[cfg(target_os = "windows")]
    {
        let mut cmd = Command::new("explorer.exe");
        cmd.arg(path)
            .creation_flags(0x0800_0000)
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        cmd.spawn().is_ok()
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .arg(path)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .is_ok()
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        Command::new("xdg-open")
            .arg(path)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .is_ok()
    }
}
