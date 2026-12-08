using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace DevCentr.AppEssentials;

public sealed record AppEssentialsOptions
{
    public required string AppId { get; init; }
    public required string AppName { get; init; }
    public required string Version { get; init; }
    public string? BuildId { get; init; }
    public string? CommitSha { get; init; }
    public required string RepoSlug { get; init; }
    public string? FeedUrl { get; init; }
    public string Toolkit { get; init; } = ".NET 9";
    public string? WingetId { get; init; }
    public string? LogsDir { get; init; }
    public string? ConfigDir { get; init; }
    public string? DataDir { get; init; }
    public string? ExecutablePath { get; init; }
    public Func<string>? DaemonStatusProvider { get; init; }
    public Func<IReadOnlyDictionary<string, string>>? ExtraFieldsProvider { get; init; }
    public Func<Task>? OnBeforeApplyUpdate { get; init; }
    public Action? OnRequestQuit { get; init; }
    public bool RelaunchAfterInstall { get; init; } = true;
}

public sealed record UpdateArtifact(
    [property: JsonPropertyName("os")] string Os,
    [property: JsonPropertyName("arch")] string Arch,
    [property: JsonPropertyName("kind")] string Kind,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("url")] string Url,
    [property: JsonPropertyName("sha256")] string Sha256
);

public sealed record UpdatesDiagnosticsSnapshot(
    string AppId,
    string AppName,
    string CurrentVersion,
    string BuildId,
    string? CommitSha,
    string Triplet,
    string Toolkit,
    string InstallChannel,
    string UpdatePolicy,
    string UpdateStatus,
    string StatusMessage,
    string? LatestVersion,
    string? ReleaseNotesUrl,
    string? ManagedCommand,
    bool CanApply,
    bool Busy,
    bool AutoCheckEnabled,
    bool VerboseLogging,
    string LogFilePath,
    string LogsDir,
    string ConfigDir,
    string DataDir,
    string ExecutablePath,
    string OsVersion,
    string DaemonStatus,
    string DebugReportMarkdown,
    IReadOnlyList<string> RecentLogTail
);

public static partial class Redactor
{
    [GeneratedRegex(@"(secret|token|password|passwd|api[_-]?key|auth|bearer|cookie|session|private[_-]?key|credential|dsn|connection[_-]?string)", RegexOptions.IgnoreCase)]
    private static partial Regex SecretKeyRegex();

    [GeneratedRegex(@"\bgh[pousr]_[A-Za-z0-9_]{12,}\b")]
    private static partial Regex GhTokenRegex();

    [GeneratedRegex(@"\bgithub_pat_[A-Za-z0-9_]{16,}\b")]
    private static partial Regex GhPatRegex();

    [GeneratedRegex(@"\bsk-[A-Za-z0-9_-]{16,}\b")]
    private static partial Regex SkRegex();

    [GeneratedRegex(@"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b", RegexOptions.IgnoreCase)]
    private static partial Regex BearerRegex();

    [GeneratedRegex(@"([a-zA-Z][a-zA-Z0-9+.-]*://)([^:@/\s]+):([^@/\s]+)@")]
    private static partial Regex UrlCredRegex();

    public static string RedactText(string input)
    {
        if (string.IsNullOrEmpty(input)) return input;
        var outStr = GhTokenRegex().Replace(input, "[REDACTED_GH_TOKEN]");
        outStr = GhPatRegex().Replace(outStr, "[REDACTED_GH_PAT]");
        outStr = SkRegex().Replace(outStr, "[REDACTED_API_KEY]");
        outStr = BearerRegex().Replace(outStr, "$1 [REDACTED]");
        outStr = UrlCredRegex().Replace(outStr, "$1[REDACTED]:[REDACTED]@");
        return outStr;
    }

    public static string RedactKeyValue(string key, string value)
    {
        return SecretKeyRegex().IsMatch(key) ? "[REDACTED]" : RedactText(value);
    }
}

public sealed class AppEssentialsController
{
    private readonly AppEssentialsOptions _opts;
    private readonly object _logLock = new();
    private readonly Queue<string> _breadcrumbs = new();
    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(15) };
    private bool _verbose;
    private bool _autoCheck = true;
    private bool _busy;
    private string _status = "idle";
    private string _statusMessage = "Click Check for updates to query the release feed.";
    private string? _latestVersion;
    private string? _releaseNotesUrl;
    private UpdateArtifact? _pendingArtifact;

    public string LogsDir { get; }
    public string ConfigDir { get; }
    public string DataDir { get; }
    public string LogFilePath { get; }
    public string ExecutablePath { get; }
    public string InstallChannel { get; }
    public string Triplet { get; }

    public event Action? StateChanged;

    public AppEssentialsController(AppEssentialsOptions options, bool startVerbose = false)
    {
        _opts = options;
        _verbose = startVerbose;
        _http.DefaultRequestHeaders.UserAgent.ParseAdd("devcentr-app-essentials/0.1.0");
        ExecutablePath = options.ExecutablePath ?? Environment.ProcessPath ?? string.Empty;
        var os = OperatingSystem.IsWindows() ? "windows" : (OperatingSystem.IsMacOS() ? "macos" : "linux");
        var arch = RuntimeInformation.ProcessArchitecture switch
        {
            Architecture.Arm64 => "arm64",
            Architecture.X86 => "x86",
            _ => "x64",
        };
        Triplet = $"{os}-{arch}";
        InstallChannel = DetectInstallChannel(ExecutablePath);

        var dirName = string.IsNullOrWhiteSpace(options.AppName) ? options.AppId : options.AppName;
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var roaming = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        LogsDir = options.LogsDir ?? Path.Combine(local, dirName, "logs");
        ConfigDir = options.ConfigDir ?? Path.Combine(roaming, dirName);
        DataDir = options.DataDir ?? Path.Combine(local, dirName);
        LogFilePath = Path.Combine(LogsDir, $"{options.AppId}.log");

        Directory.CreateDirectory(LogsDir);
        var cleanVer = options.Version.TrimStart('v');
        var build = string.IsNullOrWhiteSpace(options.BuildId) ? cleanVer : options.BuildId;
        Log("INFO", $"=== {options.AppName} v{cleanVer} (build={build}, target={Triplet}, channel={InstallChannel}) ===");

        var policy = ReadUpdatePolicy(options.AppId);
        if (policy == "disabled")
        {
            _status = "disabled_by_policy";
            _statusMessage = "Automatic updates disabled by policy.";
        }
        else if (InstallChannel != "direct")
        {
            _status = "managed_externally";
            _statusMessage = $"Managed by {InstallChannel}. Check will still report newer releases.";
        }
    }

    public static string DetectInstallChannel(string exePath)
    {
        var ov = Environment.GetEnvironmentVariable("DEVCENTR_INSTALL_CHANNEL")?.Trim().ToLowerInvariant();
        if (!string.IsNullOrEmpty(ov)) return ov;
        var lower = exePath.ToLowerInvariant().Replace('\\', '/');
        if (lower.Contains("/windowsapps/")) return "msstore";
        if (lower.Contains("/winget/packages/") || lower.Contains("/microsoft/winget/")) return "winget";
        if (lower.Contains("/scoop/apps/")) return "scoop";
        if (lower.Contains("/bin/debug/") || lower.Contains("/bin/release/")) return "dev";
        return "direct";
    }

    public static string ReadUpdatePolicy(string appId)
    {
        var prefix = Regex.Replace(appId, "[^a-zA-Z0-9]+", "_").ToUpperInvariant();
        foreach (var name in new[] { $"{prefix}_UPDATE_POLICY", "DEVCENTR_UPDATE_POLICY" })
        {
            var val = Environment.GetEnvironmentVariable(name)?.Trim().ToLowerInvariant();
            if (val is "disabled" or "off" or "none") return "disabled";
            if (val is "notify_only" or "manual") return "notify_only";
        }
        return "auto";
    }

    public void Log(string level, string message)
    {
        lock (_logLock)
        {
            if (level.Equals("DEBUG", StringComparison.OrdinalIgnoreCase) && !_verbose) return;
            var safe = Redactor.RedactText(message).Replace("\r\n", " | ").Replace('\n', ' ');
            var line = $"{DateTime.UtcNow:O} [{level.ToUpperInvariant()}] {safe}";
            if (_breadcrumbs.Count >= 40) _breadcrumbs.Dequeue();
            _breadcrumbs.Enqueue(line);
            try
            {
                if (File.Exists(LogFilePath) && new FileInfo(LogFilePath).Length >= 5 * 1024 * 1024)
                {
                    var oldest = $"{LogFilePath}.4";
                    if (File.Exists(oldest)) File.Delete(oldest);
                    for (var i = 3; i >= 1; i--)
                    {
                        var src = $"{LogFilePath}.{i}";
                        var dst = $"{LogFilePath}.{i + 1}";
                        if (File.Exists(src)) File.Move(src, dst, true);
                    }
                    File.Move(LogFilePath, $"{LogFilePath}.1", true);
                }
                File.AppendAllText(LogFilePath, line + Environment.NewLine, Encoding.UTF8);
            }
            catch { }
        }
    }

    public IReadOnlyList<string> ReadLogTail(int maxLines = 25)
    {
        lock (_logLock)
        {
            try
            {
                if (File.Exists(LogFilePath))
                {
                    var lines = File.ReadAllLines(LogFilePath)
                        .Where(l => !string.IsNullOrWhiteSpace(l))
                        .Select(Redactor.RedactText)
                        .ToList();
                    if (lines.Count > maxLines) lines.RemoveRange(0, lines.Count - maxLines);
                    return lines;
                }
            }
            catch { }
            return _breadcrumbs.ToArray();
        }
    }

    public UpdatesDiagnosticsSnapshot Snapshot()
    {
        var policy = ReadUpdatePolicy(_opts.AppId);
        var cleanVer = _opts.Version.TrimStart('v');
        var build = string.IsNullOrWhiteSpace(_opts.BuildId) ? cleanVer : _opts.BuildId!;
        var daemon = _opts.DaemonStatusProvider?.Invoke() ?? "standalone";
        var extra = _opts.ExtraFieldsProvider?.Invoke();
        var tail = ReadLogTail(25);
        string? managedCmd = InstallChannel switch
        {
            "winget" => string.IsNullOrEmpty(_opts.WingetId) ? "winget upgrade" : $"winget upgrade --id {_opts.WingetId}",
            "direct" or "dev" => null,
            _ => $"Update via {InstallChannel}",
        };

        var sb = new StringBuilder();
        sb.AppendLine($"# {_opts.AppName} Diagnostics").AppendLine();
        sb.AppendLine($"- **App**: {_opts.AppName} (`{_opts.AppId}`)");
        sb.AppendLine($"- **Version**: v{cleanVer} (`{build}`)");
        sb.AppendLine($"- **Platform**: {RuntimeInformation.OSDescription} / `{Triplet}`");
        sb.AppendLine($"- **Toolkit**: {_opts.Toolkit}");
        sb.AppendLine($"- **Install Channel**: `{InstallChannel}` (policy: `{policy}`)");
        sb.AppendLine($"- **Executable**: `{Redactor.RedactText(ExecutablePath)}`");
        sb.AppendLine($"- **Config Dir**: `{Redactor.RedactText(ConfigDir)}`");
        sb.AppendLine($"- **Data Dir**: `{Redactor.RedactText(DataDir)}`");
        sb.AppendLine($"- **Log File**: `{Redactor.RedactText(LogFilePath)}`");
        sb.AppendLine($"- **Companion Daemon**: {Redactor.RedactText(daemon)}");
        if (extra is not null)
        {
            foreach (var kv in extra.OrderBy(k => k.Key, StringComparer.Ordinal))
                sb.AppendLine($"- **{kv.Key}**: {Redactor.RedactKeyValue(kv.Key, kv.Value)}");
        }
        if (tail.Count > 0)
        {
            sb.AppendLine().AppendLine("## Recent Log Tail").AppendLine().AppendLine("```text");
            foreach (var l in tail) sb.AppendLine(l);
            sb.AppendLine("```");
        }

        var canApply = policy == "auto" && InstallChannel == "direct" && _pendingArtifact?.Sha256.Length == 64 &&
                       _status is "update_available" or "ready_to_apply";

        return new UpdatesDiagnosticsSnapshot(
            _opts.AppId, _opts.AppName, cleanVer, build, _opts.CommitSha, Triplet, _opts.Toolkit,
            InstallChannel, policy, _status, _statusMessage, _latestVersion, _releaseNotesUrl,
            managedCmd, canApply, _busy, _autoCheck, _verbose, LogFilePath, LogsDir, ConfigDir, DataDir,
            ExecutablePath, RuntimeInformation.OSDescription, daemon, sb.ToString(), tail
        );
    }

    public async Task<UpdatesDiagnosticsSnapshot> CheckForUpdatesAsync()
    {
        if (ReadUpdatePolicy(_opts.AppId) == "disabled")
        {
            _status = "disabled_by_policy";
            _statusMessage = "Update checks are disabled by policy.";
            StateChanged?.Invoke();
            return Snapshot();
        }
        _busy = true;
        _status = "checking";
        _statusMessage = "Checking for updates…";
        StateChanged?.Invoke();
        try
        {
            var urls = new List<string>();
            if (!string.IsNullOrEmpty(_opts.FeedUrl)) urls.Add(_opts.FeedUrl);
            if (!string.IsNullOrEmpty(_opts.RepoSlug))
            {
                urls.Add($"https://github.com/{_opts.RepoSlug}/releases/latest/download/latest.json");
                urls.Add($"https://api.github.com/repos/{_opts.RepoSlug}/releases/latest");
            }
            foreach (var url in urls)
            {
                try
                {
                    using var resp = await _http.GetAsync(url);
                    if (!resp.IsSuccessStatusCode) continue;
                    using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync());
                    var root = doc.RootElement;
                    string? ver = null;
                    string? notes = null;
                    var artifacts = new List<UpdateArtifact>();
                    if (root.TryGetProperty("version", out var vEl) && vEl.ValueKind == JsonValueKind.String)
                    {
                        ver = vEl.GetString()?.TrimStart('v');
                        if (root.TryGetProperty("releaseNotesUrl", out var nEl)) notes = nEl.GetString();
                        if (root.TryGetProperty("artifacts", out var aEl) && aEl.ValueKind == JsonValueKind.Array)
                        {
                            foreach (var item in aEl.EnumerateArray())
                            {
                                var a = JsonSerializer.Deserialize<UpdateArtifact>(item.GetRawText());
                                if (a is not null) artifacts.Add(a);
                            }
                        }
                    }
                    else if (root.TryGetProperty("tag_name", out var tEl) && tEl.ValueKind == JsonValueKind.String)
                    {
                        ver = tEl.GetString()?.TrimStart('v');
                        if (root.TryGetProperty("html_url", out var hEl)) notes = hEl.GetString();
                    }
                    if (!string.IsNullOrEmpty(ver))
                    {
                        _latestVersion = ver;
                        _releaseNotesUrl = notes ?? $"https://github.com/{_opts.RepoSlug}/releases/tag/v{ver}";
                        _pendingArtifact = artifacts.FirstOrDefault(a =>
                            Triplet.StartsWith(a.Os, StringComparison.OrdinalIgnoreCase) &&
                            (Triplet.EndsWith(a.Arch, StringComparison.OrdinalIgnoreCase) || a.Arch == "universal"));
                        if (!Version.TryParse(ver.Split('-')[0], out var cand) ||
                            !Version.TryParse(_opts.Version.TrimStart('v').Split('-')[0], out var cur) ||
                            cand <= cur)
                        {
                            _status = "up_to_date";
                            _statusMessage = $"Up to date (v{_opts.Version.TrimStart('v')}).";
                        }
                        else if (InstallChannel != "direct")
                        {
                            _status = "managed_externally";
                            _statusMessage = $"Version v{ver} is available via {InstallChannel}.";
                        }
                        else
                        {
                            _status = "update_available";
                            _statusMessage = _pendingArtifact is not null
                                ? $"Version v{ver} is available ({_pendingArtifact.Name})."
                                : $"Version v{ver} is available on GitHub Releases.";
                        }
                        Log("INFO", _statusMessage);
                        return Snapshot();
                    }
                }
                catch { }
            }
            _status = "error";
            _statusMessage = "Could not reach release update feed.";
            Log("WARN", _statusMessage);
        }
        finally
        {
            _busy = false;
            StateChanged?.Invoke();
        }
        return Snapshot();
    }

    public async Task<UpdatesDiagnosticsSnapshot> InstallUpdateAsync()
    {
        if (_pendingArtifact is null || _pendingArtifact.Sha256.Length != 64 || InstallChannel != "direct")
        {
            _status = "error";
            _statusMessage = "No verified direct-install update artifact staged.";
            StateChanged?.Invoke();
            return Snapshot();
        }
        _busy = true;
        _status = "downloading";
        _statusMessage = $"Downloading {_pendingArtifact.Name}…";
        StateChanged?.Invoke();
        try
        {
            var stagingDir = Path.Combine(DataDir, "updates", _latestVersion ?? "latest");
            Directory.CreateDirectory(stagingDir);
            var dest = Path.Combine(stagingDir, _pendingArtifact.Name);
            var part = dest + ".part";
            var bytes = await _http.GetByteArrayAsync(_pendingArtifact.Url);
            var hash = Convert.ToHexStringLower(SHA256.HashData(bytes));
            if (!hash.Equals(_pendingArtifact.Sha256, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("SHA-256 checksum mismatch.");
            await File.WriteAllBytesAsync(part, bytes);
            File.Move(part, dest, true);

            if (_opts.OnBeforeApplyUpdate is not null) await _opts.OnBeforeApplyUpdate();
            LaunchQuitFirstInstaller(dest, stagingDir);
            _status = "ready_to_apply";
            _statusMessage = $"Verified SHA-256 and staged {_pendingArtifact.Name}. Restarting…";
            Log("INFO", _statusMessage);
            _opts.OnRequestQuit?.Invoke();
        }
        catch (Exception ex)
        {
            _status = "error";
            _statusMessage = $"Update failed: {ex.Message}";
            Log("ERROR", _statusMessage);
        }
        finally
        {
            _busy = false;
            StateChanged?.Invoke();
        }
        return Snapshot();
    }

    private void LaunchQuitFirstInstaller(string stagedPath, string stagingDir)
    {
        var pid = Environment.ProcessId;
        var ext = Path.GetExtension(stagedPath).ToLowerInvariant();
        if (OperatingSystem.IsWindows())
        {
            var psPath = Path.Combine(stagingDir, "apply-once.ps1");
            static string Q(string s) => "'" + s.Replace("'", "''") + "'";
            var sb = new StringBuilder();
            sb.AppendLine($"$pidToWait = {pid}");
            sb.AppendLine("for ($i=0; $i -lt 120; $i++) { if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }; Start-Sleep -Milliseconds 250 }");
            if (ext == ".zip")
                sb.AppendLine($"$dest = Split-Path -Parent {Q(ExecutablePath)}\nExpand-Archive -LiteralPath {Q(stagedPath)} -DestinationPath $dest -Force");
            else if (ext == ".msi")
                sb.AppendLine($"Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', {Q(stagedPath)}, '/passive', '/norestart') -Wait -WindowStyle Hidden");
            else
                sb.AppendLine($"Start-Process -FilePath {Q(stagedPath)} -ArgumentList @('/S') -Wait -WindowStyle Hidden");
            if (_opts.RelaunchAfterInstall)
                sb.AppendLine($"if (Test-Path -LiteralPath {Q(ExecutablePath)}) {{ Start-Process -FilePath {Q(ExecutablePath)} }}");
            sb.AppendLine("Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue");
            File.WriteAllText(psPath, sb.ToString(), Encoding.UTF8);

            Process.Start(new ProcessStartInfo("powershell.exe")
            {
                Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{psPath}\"",
                UseShellExecute = false,
                CreateNoWindow = true,
            });
        }
    }

    public UpdatesDiagnosticsSnapshot SetAutoCheck(bool enabled)
    {
        _autoCheck = enabled;
        StateChanged?.Invoke();
        return Snapshot();
    }

    public UpdatesDiagnosticsSnapshot SetVerboseLogging(bool enabled)
    {
        _verbose = enabled;
        Log("INFO", enabled ? "Verbose debug logging enabled" : "Verbose debug logging disabled");
        StateChanged?.Invoke();
        return Snapshot();
    }

    public string ExportDebugDump(string? destinationPath = null)
    {
        var snap = Snapshot();
        var stamp = DateTime.UtcNow.ToString("yyyy-MM-ddTHH-mm-ssZ");
        var outPath = destinationPath ?? Path.Combine(LogsDir, "dumps", $"{_opts.AppId}-debug-{stamp}.txt");
        Directory.CreateDirectory(Path.GetDirectoryName(outPath)!);
        File.WriteAllText(outPath, snap.DebugReportMarkdown, Encoding.UTF8);
        Log("INFO", $"Exported redacted debug dump to {outPath}");
        return outPath;
    }

    public bool OpenLogFile() => OpenExternally(LogFilePath);
    public bool OpenLogsFolder() => OpenExternally(LogsDir);

    private static bool OpenExternally(string path)
    {
        try
        {
            if (OperatingSystem.IsWindows())
            {
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{path}\"")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                });
                return true;
            }
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return true;
        }
        catch
        {
            return false;
        }
    }
}
