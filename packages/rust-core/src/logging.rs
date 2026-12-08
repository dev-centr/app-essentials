use crate::redaction::redact_text;
use crate::versioning::utc_iso_now;
use std::collections::VecDeque;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::sync::Mutex;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogLevel {
    Debug,
    Info,
    Warn,
    Error,
}

impl LogLevel {
    fn as_str(&self) -> &'static str {
        match self {
            Self::Debug => "DEBUG",
            Self::Info => "INFO",
            Self::Warn => "WARN",
            Self::Error => "ERROR",
        }
    }
}

struct LoggerInner {
    verbose: bool,
    breadcrumbs: VecDeque<String>,
}

pub struct AppLogger {
    pub logs_dir: PathBuf,
    pub log_file_path: PathBuf,
    max_bytes: u64,
    max_backups: usize,
    max_breadcrumbs: usize,
    inner: Mutex<LoggerInner>,
}

impl AppLogger {
    pub fn new(
        app_id: &str,
        app_name: &str,
        version: &str,
        build_id: &str,
        triplet: &str,
        install_channel: &str,
        logs_dir: PathBuf,
        verbose: bool,
    ) -> Self {
        let _ = fs::create_dir_all(&logs_dir);
        let log_file_path = logs_dir.join(format!("{app_id}.log"));
        let logger = Self {
            logs_dir,
            log_file_path,
            max_bytes: 5 * 1024 * 1024,
            max_backups: 4,
            max_breadcrumbs: 40,
            inner: Mutex::new(LoggerInner {
                verbose,
                breadcrumbs: VecDeque::with_capacity(40),
            }),
        };
        let clean_ver = version.trim_start_matches('v');
        logger.info(&format!(
            "=== {app_name} v{clean_ver} (build={build_id}, target={triplet}, channel={install_channel}) ==="
        ));
        logger
    }

    pub fn is_verbose(&self) -> bool {
        self.inner.lock().map(|g| g.verbose).unwrap_or(false)
    }

    pub fn set_verbose(&self, enabled: bool) {
        if let Ok(mut g) = self.inner.lock() {
            g.verbose = enabled;
        }
        self.info(if enabled {
            "Verbose debug logging enabled"
        } else {
            "Verbose debug logging disabled"
        });
    }

    pub fn debug(&self, msg: &str) {
        self.log(LogLevel::Debug, msg);
    }

    pub fn info(&self, msg: &str) {
        self.log(LogLevel::Info, msg);
    }

    pub fn warn(&self, msg: &str) {
        self.log(LogLevel::Warn, msg);
    }

    pub fn error(&self, msg: &str) {
        self.log(LogLevel::Error, msg);
    }

    pub fn log(&self, level: LogLevel, msg: &str) {
        let Ok(mut guard) = self.inner.lock() else {
            return;
        };
        if level == LogLevel::Debug && !guard.verbose {
            return;
        }
        let stamp = utc_iso_now();
        let safe = redact_text(msg).replace('\r', "").replace('\n', " | ");
        let line = format!("{stamp} [{}] {safe}", level.as_str());
        if guard.breadcrumbs.len() >= self.max_breadcrumbs {
            guard.breadcrumbs.pop_front();
        }
        guard.breadcrumbs.push_back(line.clone());

        let _ = self.rotate_if_needed();
        if let Ok(mut f) = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.log_file_path)
        {
            let _ = writeln!(f, "{line}");
        }
    }

    pub fn read_tail(&self, max_lines: usize) -> Vec<String> {
        if let Ok(text) = fs::read_to_string(&self.log_file_path) {
            let mut lines: Vec<String> = text
                .lines()
                .filter(|l| !l.trim().is_empty())
                .map(redact_text)
                .collect();
            if lines.len() > max_lines {
                lines.drain(0..lines.len() - max_lines);
            }
            return lines;
        }
        self.inner
            .lock()
            .map(|g| {
                let len = g.breadcrumbs.len();
                let skip = len.saturating_sub(max_lines);
                g.breadcrumbs.iter().skip(skip).cloned().collect()
            })
            .unwrap_or_default()
    }

    fn rotate_if_needed(&self) -> std::io::Result<()> {
        let Ok(meta) = fs::metadata(&self.log_file_path) else {
            return Ok(());
        };
        if meta.len() < self.max_bytes {
            return Ok(());
        }
        let oldest = PathBuf::from(format!("{}.{}", self.log_file_path.display(), self.max_backups));
        if oldest.exists() {
            let _ = fs::remove_file(&oldest);
        }
        for i in (1..self.max_backups).rev() {
            let src = PathBuf::from(format!("{}.{}", self.log_file_path.display(), i));
            let dst = PathBuf::from(format!("{}.{}", self.log_file_path.display(), i + 1));
            if src.exists() {
                let _ = fs::rename(src, dst);
            }
        }
        let first = PathBuf::from(format!("{}.1", self.log_file_path.display()));
        fs::rename(&self.log_file_path, first)
    }
}
