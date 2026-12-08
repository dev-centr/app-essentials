from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import subprocess
import sys
import threading
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

_SECRET_KEY_RE = re.compile(
    r"(secret|token|password|passwd|api[_-]?key|auth|bearer|cookie|session|private[_-]?key|credential|dsn|connection[_-]?string)",
    re.IGNORECASE,
)
_GH_TOK_RE = re.compile(r"\bgh[pousr]_[A-Za-z0-9_]{12,}\b")
_PAT_RE = re.compile(r"\bgithub_pat_[A-Za-z0-9_]{16,}\b")
_SK_RE = re.compile(r"\bsk-[A-Za-z0-9_-]{16,}\b")
_BEARER_RE = re.compile(r"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b", re.IGNORECASE)
_URL_CRED_RE = re.compile(r"([a-zA-Z][a-zA-Z0-9+.-]*://)([^:@/\s]+):([^@/\s]+)@")


def redact_text(text: str) -> str:
    out = _GH_TOK_RE.sub("[REDACTED_GH_TOKEN]", text)
    out = _PAT_RE.sub("[REDACTED_GH_PAT]", out)
    out = _SK_RE.sub("[REDACTED_API_KEY]", out)
    out = _BEARER_RE.sub(r"\1 [REDACTED]", out)
    out = _URL_CRED_RE.sub(r"\1[REDACTED]:[REDACTED]@", out)
    return out


def redact_key_value(key: str, value: str) -> str:
    return "[REDACTED]" if _SECRET_KEY_RE.search(key) else redact_text(value)


def compare_semver(a_raw: str, b_raw: str) -> int:
    def parse(raw: str):
        s = raw.strip().lstrip("vV").split("+", 1)[0]
        core, _, pre = s.partition("-")
        parts = core.split(".")
        if len(parts) != 3:
            return None
        try:
            return tuple(int(p) for p in parts), pre
        except ValueError:
            return None

    pa, pb = parse(a_raw), parse(b_raw)
    if pa is None or pb is None:
        return -1 if a_raw < b_raw else (1 if a_raw > b_raw else 0)
    if pa[0] != pb[0]:
        return -1 if pa[0] < pb[0] else 1
    if not pa[1] and pb[1]:
        return 1
    if pa[1] and not pb[1]:
        return -1
    return -1 if pa[1] < pb[1] else (1 if pa[1] > pb[1] else 0)


def read_update_policy(app_id: str) -> str:
    prefix = re.sub(r"[^a-zA-Z0-9]+", "_", app_id).strip("_").upper()
    for key in (f"{prefix}_UPDATE_POLICY", "DEVCENTR_UPDATE_POLICY"):
        val = os.environ.get(key, "").strip().lower()
        if val in ("disabled", "off", "none"):
            return "disabled"
        if val in ("notify_only", "notify", "manual"):
            return "notify_only"
    return "auto"


def detect_install_channel(exe_path: str | None = None) -> str:
    ov = os.environ.get("DEVCENTR_INSTALL_CHANNEL", "").strip().lower()
    if ov:
        return ov
    resolved = (exe_path or sys.executable or "").lower().replace("\\", "/")
    if "/windowsapps/" in resolved:
        return "msstore"
    if "/winget/packages/" in resolved or "/microsoft/winget/" in resolved:
        return "winget"
    if "/scoop/apps/" in resolved:
        return "scoop"
    if "/opt/homebrew/" in resolved or "/usr/local/cellar/" in resolved:
        return "homebrew"
    if resolved.endswith("/python.exe") or resolved.endswith("/python"):
        return "dev"
    return "direct"


@dataclass
class AppEssentialsConfig:
    app_id: str
    app_name: str
    version: str
    repo_slug: str
    build_id: str = ""
    commit_sha: str = ""
    feed_url: str = ""
    toolkit: str = "Python / PyQt5"
    logs_dir: str | None = None
    config_dir: str | None = None
    data_dir: str | None = None
    executable_path: str | None = None
    daemon_status_provider: Callable[[], str] | None = None
    extra_fields_provider: Callable[[], dict[str, str]] | None = None
    on_before_apply: Callable[[], None] | None = None
    on_request_quit: Callable[[], None] | None = None


@dataclass
class UpdatesDiagnosticsSnapshot:
    app_id: str
    app_name: str
    current_version: str
    build_id: str
    triplet: str
    toolkit: str
    install_channel: str
    update_policy: str
    update_status: str
    status_message: str
    latest_version: str | None
    release_notes_url: str | None
    can_apply: bool
    auto_check_enabled: bool
    verbose_logging: bool
    log_file_path: str
    logs_dir: str
    config_dir: str
    data_dir: str
    executable_path: str
    os_version: str
    daemon_status: str
    debug_report_markdown: str
    recent_log_tail: list[str] = field(default_factory=list)


def _hidden_popen_kwargs() -> dict:
    if os.name == "nt":
        return {"creationflags": 0x08000000 | 0x00000200}
    return {}


class AppEssentialsController:
    def __init__(self, config: AppEssentialsConfig, start_verbose: bool = False) -> None:
        self.config = config
        self._lock = threading.Lock()
        self._verbose = start_verbose
        self._auto_check = True
        self._breadcrumbs: list[str] = []
        self._pending_artifact: dict | None = None
        self._latest_version: str | None = None
        self._notes_url: str | None = None

        sys_os = "windows" if os.name == "nt" else ("macos" if sys.platform == "darwin" else "linux")
        mach = platform.machine().lower()
        arch = "arm64" if ("arm64" in mach or "aarch64" in mach) else "x64"
        self.triplet = f"{sys_os}-{arch}"
        self.exe_path = config.executable_path or sys.executable
        self.install_channel = detect_install_channel(self.exe_path)

        home = Path.home()
        dir_name = config.app_name or config.app_id
        if os.name == "nt":
            local = Path(os.environ.get("LOCALAPPDATA", home / "AppData" / "Local"))
            roaming = Path(os.environ.get("APPDATA", home / "AppData" / "Roaming"))
            self.logs_dir = Path(config.logs_dir or (local / dir_name / "logs"))
            self.config_dir = Path(config.config_dir or (roaming / dir_name))
            self.data_dir = Path(config.data_dir or (local / dir_name))
        else:
            self.logs_dir = Path(config.logs_dir or (home / ".local" / "state" / config.app_id / "logs"))
            self.config_dir = Path(config.config_dir or (home / ".config" / config.app_id))
            self.data_dir = Path(config.data_dir or (home / ".local" / "share" / config.app_id))
        self.log_file_path = self.logs_dir / f"{config.app_id}.log"
        self.logs_dir.mkdir(parents=True, exist_ok=True)

        policy = read_update_policy(config.app_id)
        if policy == "disabled":
            self._status = "disabled_by_policy"
            self._status_message = "Automatic updates disabled by policy."
        elif self.install_channel != "direct":
            self._status = "managed_externally"
            self._status_message = f"Managed by {self.install_channel}. Check still reports newer releases."
        else:
            self._status = "idle"
            self._status_message = "Click Check for updates to query the release feed."

        clean_ver = config.version.lstrip("v")
        build = config.build_id or clean_ver
        self.log("INFO", f"=== {dir_name} v{clean_ver} (build={build}, target={self.triplet}, channel={self.install_channel}) ===")

    def log(self, level: str, message: str) -> None:
        with self._lock:
            if level.upper() == "DEBUG" and not self._verbose:
                return
            stamp = datetime.now(timezone.utc).isoformat()
            safe = redact_text(message).replace("\r\n", " | ").replace("\n", " | ")
            line = f"{stamp} [{level.upper()}] {safe}"
            self._breadcrumbs.append(line)
            if len(self._breadcrumbs) > 40:
                self._breadcrumbs = self._breadcrumbs[-40:]
            try:
                if self.log_file_path.exists() and self.log_file_path.stat().st_size >= 5 * 1024 * 1024:
                    oldest = Path(f"{self.log_file_path}.4")
                    if oldest.exists():
                        oldest.unlink()
                    for i in range(3, 0, -1):
                        src = Path(f"{self.log_file_path}.{i}")
                        if src.exists():
                            src.replace(Path(f"{self.log_file_path}.{i + 1}"))
                    self.log_file_path.replace(Path(f"{self.log_file_path}.1"))
                with self.log_file_path.open("a", encoding="utf-8") as fh:
                    fh.write(line + "\n")
            except OSError:
                pass

    def read_tail(self, max_lines: int = 25) -> list[str]:
        try:
            if self.log_file_path.exists():
                lines = [redact_text(l) for l in self.log_file_path.read_text(encoding="utf-8", errors="replace").splitlines() if l.strip()]
                return lines[-max_lines:]
        except OSError:
            pass
        return list(self._breadcrumbs[-max_lines:])

    def snapshot(self) -> UpdatesDiagnosticsSnapshot:
        policy = read_update_policy(self.config.app_id)
        clean_ver = self.config.version.lstrip("v")
        build = self.config.build_id or clean_ver
        daemon = self.config.daemon_status_provider() if self.config.daemon_status_provider else "standalone"
        tail = self.read_tail(25)
        os_ver = f"{platform.system()} {platform.release()} ({platform.machine()})"

        lines = [
            f"# {self.config.app_name} Diagnostics",
            "",
            f"- **App**: {self.config.app_name} (`{self.config.app_id}`)",
            f"- **Version**: v{clean_ver} (`{build}`)",
            f"- **Platform**: {os_ver} / `{self.triplet}`",
            f"- **Toolkit**: {self.config.toolkit}",
            f"- **Install Channel**: `{self.install_channel}` (policy: `{policy}`)",
            f"- **Executable**: `{redact_text(self.exe_path)}`",
            f"- **Config Dir**: `{redact_text(str(self.config_dir))}`",
            f"- **Data Dir**: `{redact_text(str(self.data_dir))}`",
            f"- **Log File**: `{redact_text(str(self.log_file_path))}`",
            f"- **Companion Daemon**: {redact_text(daemon)}",
        ]
        if self.config.extra_fields_provider:
            for k, v in sorted(self.config.extra_fields_provider().items()):
                lines.append(f"- **{k}**: {redact_key_value(k, v)}")
        if tail:
            lines.extend(["", "## Recent Log Tail", "", "```text", *tail, "```"])

        can_apply = (
            policy == "auto"
            and self.install_channel == "direct"
            and bool(self._pending_artifact and len(self._pending_artifact.get("sha256", "")) == 64)
            and self._status in ("update_available", "ready_to_apply")
        )

        return UpdatesDiagnosticsSnapshot(
            app_id=self.config.app_id,
            app_name=self.config.app_name,
            current_version=clean_ver,
            build_id=build,
            triplet=self.triplet,
            toolkit=self.config.toolkit,
            install_channel=self.install_channel,
            update_policy=policy,
            update_status=self._status,
            status_message=self._status_message,
            latest_version=self._latest_version,
            release_notes_url=self._notes_url,
            can_apply=can_apply,
            auto_check_enabled=self._auto_check,
            verbose_logging=self._verbose,
            log_file_path=str(self.log_file_path),
            logs_dir=str(self.logs_dir),
            config_dir=str(self.config_dir),
            data_dir=str(self.data_dir),
            executable_path=self.exe_path,
            os_version=os_ver,
            daemon_status=daemon,
            debug_report_markdown="\n".join(lines) + "\n",
            recent_log_tail=tail,
        )

    def check_for_updates(self) -> UpdatesDiagnosticsSnapshot:
        if read_update_policy(self.config.app_id) == "disabled":
            self._status = "disabled_by_policy"
            self._status_message = "Update checks are disabled by policy."
            return self.snapshot()

        urls = [
            u
            for u in (
                self.config.feed_url,
                f"https://github.com/{self.config.repo_slug}/releases/latest/download/latest.json" if self.config.repo_slug else "",
                f"https://api.github.com/repos/{self.config.repo_slug}/releases/latest" if self.config.repo_slug else "",
            )
            if u
        ]
        for url in urls:
            try:
                req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "devcentr-app-essentials/0.1.0"})
                with urllib.request.urlopen(req, timeout=12) as resp:
                    payload = json.loads(resp.read().decode("utf-8"))
                ver = (payload.get("version") or payload.get("tag_name") or "").lstrip("v")
                if not ver:
                    continue
                self._latest_version = ver
                self._notes_url = payload.get("releaseNotesUrl") or payload.get("html_url")
                arts = payload.get("artifacts") if isinstance(payload.get("artifacts"), list) else []
                os_part, arch_part = self.triplet.split("-", 1)
                self._pending_artifact = next(
                    (a for a in arts if a.get("os") == os_part and a.get("arch") in (arch_part, "universal")),
                    None,
                )
                if compare_semver(ver, self.config.version) <= 0:
                    self._status = "up_to_date"
                    self._status_message = f"Up to date (v{self.config.version.lstrip('v')})."
                elif self.install_channel != "direct":
                    self._status = "managed_externally"
                    self._status_message = f"Version v{ver} is available via {self.install_channel}."
                else:
                    self._status = "update_available"
                    self._status_message = f"Version v{ver} is available on GitHub Releases."
                self.log("INFO", self._status_message)
                return self.snapshot()
            except Exception:
                continue

        self._status = "error"
        self._status_message = "Could not reach release update feed."
        self.log("WARN", self._status_message)
        return self.snapshot()

    def set_auto_check(self, enabled: bool) -> UpdatesDiagnosticsSnapshot:
        self._auto_check = enabled
        return self.snapshot()

    def set_verbose_logging(self, enabled: bool) -> UpdatesDiagnosticsSnapshot:
        self._verbose = enabled
        self.log("INFO", "Verbose debug logging enabled" if enabled else "Verbose debug logging disabled")
        return self.snapshot()

    def export_debug_dump(self, destination_path: str | None = None) -> str:
        stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H-%M-%SZ")
        target = Path(destination_path) if destination_path else (self.logs_dir / "dumps" / f"{self.config.app_id}-debug-{stamp}.txt")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(self.snapshot().debug_report_markdown, encoding="utf-8")
        self.log("INFO", f"Exported redacted debug dump to {target}")
        return str(target)

    def copy_debug_info(self) -> tuple[bool, str]:
        report = self.snapshot().debug_report_markdown
        try:
            if os.name == "nt":
                res = subprocess.run(
                    ["powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", "$t=[Console]::In.ReadToEnd(); Set-Clipboard -Value $t"],
                    input=report.encode("utf-8"),
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    **_hidden_popen_kwargs(),
                )
                return res.returncode == 0, report
            elif sys.platform == "darwin":
                res = subprocess.run(["pbcopy"], input=report.encode("utf-8"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                return res.returncode == 0, report
            else:
                for cmd in (["wl-copy"], ["xclip", "-selection", "clipboard"]):
                    try:
                        res = subprocess.run(cmd, input=report.encode("utf-8"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                        if res.returncode == 0:
                            return True, report
                    except FileNotFoundError:
                        continue
        except Exception:
            pass
        return False, report

    def open_log_file(self) -> bool:
        return self._open_path(str(self.log_file_path))

    def open_logs_folder(self) -> bool:
        return self._open_path(str(self.logs_dir))

    @staticmethod
    def _open_path(path: str) -> bool:
        try:
            if os.name == "nt":
                subprocess.Popen(["explorer.exe", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **_hidden_popen_kwargs())
                return True
            cmd = "open" if sys.platform == "darwin" else "xdg-open"
            subprocess.Popen([cmd, path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return True
        except Exception:
            return False

    def install_update(self) -> bool:
        if not self._pending_artifact or len(self._pending_artifact.get("sha256", "")) != 64:
            return False
        art = self._pending_artifact
        staging = self.data_dir / "updates" / (self._latest_version or "latest")
        staging.mkdir(parents=True, exist_ok=True)
        dest = staging / art["name"]
        part = staging / f"{art['name']}.part"
        req = urllib.request.Request(art["url"], headers={"User-Agent": "devcentr-app-essentials/0.1.0"})
        h = hashlib.sha256()
        with urllib.request.urlopen(req, timeout=120) as resp, part.open("wb") as out:
            while chunk := resp.read(32768):
                out.write(chunk)
                h.update(chunk)
        if h.hexdigest().lower() != art["sha256"].lower():
            part.unlink(missing_ok=True)
            raise ValueError("SHA-256 verification failed")
        part.replace(dest)
        if self.config.on_before_apply:
            self.config.on_before_apply()
        if os.name == "nt":
            ps = staging / "apply-once.ps1"
            ps.write_text(
                f"$pidToWait = {os.getpid()}\nfor ($i=0;$i -lt 120;$i++){{ if(-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)){{break}}; Start-Sleep -Milliseconds 250 }}\nStart-Process -FilePath '{str(dest).replace(chr(39), chr(39)*2)}' -ArgumentList @('/S') -Wait -WindowStyle Hidden\nRemove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n",
                encoding="utf-8",
            )
            subprocess.Popen(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", str(ps)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                **_hidden_popen_kwargs(),
            )
        if self.config.on_request_quit:
            self.config.on_request_quit()
        return True
