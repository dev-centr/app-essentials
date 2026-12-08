package appessentials

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type InstallChannel string

const (
	ChannelDirect         InstallChannel = "direct"
	ChannelWinget         InstallChannel = "winget"
	ChannelMSStore        InstallChannel = "msstore"
	ChannelHomebrew       InstallChannel = "homebrew"
	ChannelPackageManager InstallChannel = "package_manager"
	ChannelScoop          InstallChannel = "scoop"
	ChannelDev            InstallChannel = "dev"
)

type UpdateStatus string

const (
	StatusIdle              UpdateStatus = "idle"
	StatusChecking          UpdateStatus = "checking"
	StatusUpToDate          UpdateStatus = "up_to_date"
	StatusUpdateAvailable   UpdateStatus = "update_available"
	StatusManagedExternally UpdateStatus = "managed_externally"
	StatusDisabledByPolicy  UpdateStatus = "disabled_by_policy"
	StatusDownloading       UpdateStatus = "downloading"
	StatusReadyToApply      UpdateStatus = "ready_to_apply"
	StatusError             UpdateStatus = "error"
)

type UpdateArtifact struct {
	OS     string `json:"os"`
	Arch   string `json:"arch"`
	Kind   string `json:"kind"`
	Name   string `json:"name"`
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
}

type UpdateFeed struct {
	Version         string           `json:"version"`
	ReleaseNotesUrl string           `json:"releaseNotesUrl"`
	Artifacts       []UpdateArtifact `json:"artifacts"`
}

type Config struct {
	AppID                string
	AppName              string
	Version              string
	BuildID              string
	CommitSHA            string
	RepoSlug             string
	FeedURL              string
	Toolkit              string
	WingetID             string
	LogsDir              string
	ConfigDir            string
	DataDir              string
	ExecutablePath       string
	DaemonStatusProvider func() string
	ExtraFieldsProvider  func() map[string]string
	OnBeforeApply        func()
	OnRequestQuit        func()
}

type Snapshot struct {
	AppID               string         `json:"appId"`
	AppName             string         `json:"appName"`
	CurrentVersion      string         `json:"currentVersion"`
	BuildID             string         `json:"buildId"`
	Triplet             string         `json:"triplet"`
	Toolkit             string         `json:"toolkit"`
	InstallChannel      InstallChannel `json:"installChannel"`
	UpdatePolicy        string         `json:"updatePolicy"`
	UpdateStatus        UpdateStatus   `json:"updateStatus"`
	StatusMessage       string         `json:"statusMessage"`
	LatestVersion       string         `json:"latestVersion"`
	ReleaseNotesUrl     string         `json:"releaseNotesUrl"`
	ManagedCommand      string         `json:"managedCommand"`
	CanApply            bool           `json:"canApply"`
	AutoCheckEnabled    bool           `json:"autoCheckEnabled"`
	VerboseLogging      bool           `json:"verboseLogging"`
	LogFilePath         string         `json:"logFilePath"`
	LogsDir             string         `json:"logsDir"`
	ConfigDir           string         `json:"configDir"`
	DataDir             string         `json:"dataDir"`
	DebugReportMarkdown string         `json:"debugReportMarkdown"`
	RecentLogTail       []string       `json:"recentLogTail"`
}

var (
	secretKeyRe = regexp.MustCompile(`(?i)(secret|token|password|passwd|api[_-]?key|auth|bearer|cookie|session|private[_-]?key|credential|dsn|connection[_-]?string)`)
	ghTokRe     = regexp.MustCompile(`\bgh[pousr]_[A-Za-z0-9_]{12,}\b`)
	patRe       = regexp.MustCompile(`\bgithub_pat_[A-Za-z0-9_]{16,}\b`)
	skRe        = regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{16,}\b`)
	bearerRe    = regexp.MustCompile(`(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b`)
	urlCredRe   = regexp.MustCompile(`([a-zA-Z][a-zA-Z0-9+.-]*://)([^:@/\s]+):([^@/\s]+)@`)
)

func RedactText(input string) string {
	out := ghTokRe.ReplaceAllString(input, "[REDACTED_GH_TOKEN]")
	out = patRe.ReplaceAllString(out, "[REDACTED_GH_PAT]")
	out = skRe.ReplaceAllString(out, "[REDACTED_API_KEY]")
	out = bearerRe.ReplaceAllString(out, "$1 [REDACTED]")
	out = urlCredRe.ReplaceAllString(out, "$1[REDACTED]:[REDACTED]@")
	return out
}

func RedactKeyValue(k, v string) string {
	if secretKeyRe.MatchString(k) {
		return "[REDACTED]"
	}
	return RedactText(v)
}

func CompareSemver(a, b string) int {
	parse := func(s string) ([3]int, string, bool) {
		s = strings.TrimPrefix(strings.TrimSpace(s), "v")
		s = strings.SplitN(s, "+", 2)[0]
		parts := strings.SplitN(s, "-", 2)
		pre := ""
		if len(parts) == 2 {
			pre = parts[1]
		}
		segs := strings.Split(parts[0], ".")
		if len(segs) != 3 {
			return [3]int{}, "", false
		}
		var out [3]int
		for i := 0; i < 3; i++ {
			n, err := strconv.Atoi(segs[i])
			if err != nil {
				return [3]int{}, "", false
			}
			out[i] = n
		}
		return out, pre, true
	}
	pa, prea, oka := parse(a)
	pb, preb, okb := parse(b)
	if !oka || !okb {
		return strings.Compare(a, b)
	}
	for i := 0; i < 3; i++ {
		if pa[i] < pb[i] {
			return -1
		}
		if pa[i] > pb[i] {
			return 1
		}
	}
	if prea == "" && preb != "" {
		return 1
	}
	if prea != "" && preb == "" {
		return -1
	}
	return strings.Compare(prea, preb)
}

func DetectInstallChannel(exePath string) InstallChannel {
	if ov := strings.TrimSpace(strings.ToLower(os.Getenv("DEVCENTR_INSTALL_CHANNEL"))); ov != "" {
		switch InstallChannel(ov) {
		case ChannelDirect, ChannelWinget, ChannelMSStore, ChannelHomebrew, ChannelPackageManager, ChannelScoop, ChannelDev:
			return InstallChannel(ov)
		}
	}
	lower := strings.ToLower(strings.ReplaceAll(exePath, "\\", "/"))
	switch {
	case strings.Contains(lower, "/windowsapps/"):
		return ChannelMSStore
	case strings.Contains(lower, "/winget/packages/") || strings.Contains(lower, "/microsoft/winget/"):
		return ChannelWinget
	case strings.Contains(lower, "/scoop/apps/"):
		return ChannelScoop
	case strings.Contains(lower, "/opt/homebrew/") || strings.Contains(lower, "/usr/local/cellar/"):
		return ChannelHomebrew
	case strings.HasPrefix(lower, "/usr/bin/") || strings.Contains(lower, "/snap/") || strings.Contains(lower, "/flatpak/"):
		return ChannelPackageManager
	case strings.Contains(lower, "/go-build") || strings.Contains(lower, ".test.exe"):
		return ChannelDev
	default:
		return ChannelDirect
	}
}

func ReadUpdatePolicy(appID string) string {
	prefix := strings.ToUpper(regexp.MustCompile(`[^a-zA-Z0-9]+`).ReplaceAllString(appID, "_"))
	for _, key := range []string{prefix + "_UPDATE_POLICY", "DEVCENTR_UPDATE_POLICY"} {
		val := strings.TrimSpace(strings.ToLower(os.Getenv(key)))
		if val == "disabled" || val == "off" {
			return "disabled"
		}
		if val == "notify_only" || val == "manual" {
			return "notify_only"
		}
	}
	return "auto"
}

type Manager struct {
	cfg             Config
	channel         InstallChannel
	osName          string
	archName        string
	triplet         string
	logsDir         string
	configDir       string
	dataDir         string
	logFilePath     string
	exePath         string
	mu              sync.Mutex
	verbose         bool
	autoCheck       bool
	status          UpdateStatus
	statusMsg       string
	latestVersion   string
	notesURL        string
	pendingArtifact *UpdateArtifact
	breadcrumbs     []string
}

func NewManager(cfg Config) *Manager {
	exe := cfg.ExecutablePath
	if exe == "" {
		if p, err := os.Executable(); err == nil {
			exe = p
		}
	}
	osName := runtime.GOOS
	archName := runtime.GOARCH
	if archName == "amd64" {
		archName = "x64"
	} else if archName == "386" {
		archName = "x86"
	}
	triplet := osName + "-" + archName

	home, _ := os.UserHomeDir()
	dirName := cfg.AppName
	if dirName == "" {
		dirName = cfg.AppID
	}
	logsDir := cfg.LogsDir
	configDir := cfg.ConfigDir
	dataDir := cfg.DataDir
	if osName == "windows" {
		local := os.Getenv("LOCALAPPDATA")
		if local == "" {
			local = filepath.Join(home, "AppData", "Local")
		}
		roam := os.Getenv("APPDATA")
		if roam == "" {
			roam = filepath.Join(home, "AppData", "Roaming")
		}
		if logsDir == "" {
			logsDir = filepath.Join(local, dirName, "logs")
		}
		if configDir == "" {
			configDir = filepath.Join(roam, dirName)
		}
		if dataDir == "" {
			dataDir = filepath.Join(local, dirName)
		}
	} else {
		if logsDir == "" {
			logsDir = filepath.Join(home, ".local", "state", cfg.AppID, "logs")
		}
		if configDir == "" {
			configDir = filepath.Join(home, ".config", cfg.AppID)
		}
		if dataDir == "" {
			dataDir = filepath.Join(home, ".local", "share", cfg.AppID)
		}
	}

	_ = os.MkdirAll(logsDir, 0o755)
	ch := DetectInstallChannel(exe)
	status := StatusIdle
	msg := "Click Check for updates to query the release feed."
	policy := ReadUpdatePolicy(cfg.AppID)
	if policy == "disabled" {
		status = StatusDisabledByPolicy
		msg = "Automatic updates disabled by policy."
	} else if ch != ChannelDirect {
		status = StatusManagedExternally
		msg = fmt.Sprintf("Managed by %s. Check will still report newer releases.", ch)
	}

	m := &Manager{
		cfg:         cfg,
		channel:     ch,
		osName:      osName,
		archName:    archName,
		triplet:     triplet,
		logsDir:     logsDir,
		configDir:   configDir,
		dataDir:     dataDir,
		logFilePath: filepath.Join(logsDir, cfg.AppID+".log"),
		exePath:     exe,
		autoCheck:   true,
		status:      status,
		statusMsg:   msg,
	}
	cleanVer := strings.TrimPrefix(cfg.Version, "v")
	build := cfg.BuildID
	if build == "" {
		build = cleanVer
	}
	m.LogInfo(fmt.Sprintf("=== %s v%s (build=%s, target=%s, channel=%s) ===", dirName, cleanVer, build, triplet, ch))
	return m
}

func (m *Manager) LogInfo(msg string)  { m.logLine("INFO", msg) }
func (m *Manager) LogWarn(msg string)  { m.logLine("WARN", msg) }
func (m *Manager) LogError(msg string) { m.logLine("ERROR", msg) }
func (m *Manager) LogDebug(msg string) {
	m.mu.Lock()
	v := m.verbose
	m.mu.Unlock()
	if v {
		m.logLine("DEBUG", msg)
	}
}

func (m *Manager) logLine(level, msg string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	line := fmt.Sprintf("%s [%s] %s", time.Now().UTC().Format(time.RFC3339), level, RedactText(strings.ReplaceAll(msg, "\n", " | ")))
	m.breadcrumbs = append(m.breadcrumbs, line)
	if len(m.breadcrumbs) > 40 {
		m.breadcrumbs = m.breadcrumbs[len(m.breadcrumbs)-40:]
	}
	if st, err := os.Stat(m.logFilePath); err == nil && st.Size() >= 5*1024*1024 {
		_ = os.Remove(m.logFilePath + ".4")
		for i := 3; i >= 1; i-- {
			_ = os.Rename(fmt.Sprintf("%s.%d", m.logFilePath, i), fmt.Sprintf("%s.%d", m.logFilePath, i+1))
		}
		_ = os.Rename(m.logFilePath, m.logFilePath+".1")
	}
	f, err := os.OpenFile(m.logFilePath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err == nil {
		_, _ = f.WriteString(line + "\n")
		_ = f.Close()
	}
}

func (m *Manager) SetVerboseLogging(enabled bool) Snapshot {
	m.mu.Lock()
	m.verbose = enabled
	m.mu.Unlock()
	if enabled {
		m.LogInfo("Verbose debug logging enabled")
	} else {
		m.LogInfo("Verbose debug logging disabled")
	}
	return m.Snapshot()
}

func (m *Manager) SetAutoCheck(enabled bool) Snapshot {
	m.mu.Lock()
	m.autoCheck = enabled
	m.mu.Unlock()
	return m.Snapshot()
}

func (m *Manager) ReadTail(maxLines int) []string {
	b, err := os.ReadFile(m.logFilePath)
	if err != nil {
		m.mu.Lock()
		defer m.mu.Unlock()
		return append([]string{}, m.breadcrumbs...)
	}
	raw := strings.Split(strings.ReplaceAll(string(b), "\r\n", "\n"), "\n")
	var out []string
	for _, l := range raw {
		if strings.TrimSpace(l) != "" {
			out = append(out, RedactText(l))
		}
	}
	if len(out) > maxLines {
		out = out[len(out)-maxLines:]
	}
	return out
}

func (m *Manager) Snapshot() Snapshot {
	policy := ReadUpdatePolicy(m.cfg.AppID)
	cleanVer := strings.TrimPrefix(m.cfg.Version, "v")
	build := m.cfg.BuildID
	if build == "" {
		build = cleanVer
	}
	daemon := "standalone"
	if m.cfg.DaemonStatusProvider != nil {
		daemon = m.cfg.DaemonStatusProvider()
	}
	tail := m.ReadTail(25)

	var sb strings.Builder
	sb.WriteString(fmt.Sprintf("# %s Diagnostics\n\n", m.cfg.AppName))
	sb.WriteString(fmt.Sprintf("- **App**: %s (`%s`)\n", m.cfg.AppName, m.cfg.AppID))
	sb.WriteString(fmt.Sprintf("- **Version**: v%s (`%s`)\n", cleanVer, build))
	sb.WriteString(fmt.Sprintf("- **Platform**: %s/%s (`%s`)\n", runtime.GOOS, runtime.GOARCH, m.triplet))
	sb.WriteString(fmt.Sprintf("- **Toolkit**: %s\n", m.cfg.Toolkit))
	sb.WriteString(fmt.Sprintf("- **Install Channel**: `%s` (policy: `%s`)\n", m.channel, policy))
	sb.WriteString(fmt.Sprintf("- **Executable**: `%s`\n", RedactText(m.exePath)))
	sb.WriteString(fmt.Sprintf("- **Config Dir**: `%s`\n", RedactText(m.configDir)))
	sb.WriteString(fmt.Sprintf("- **Data Dir**: `%s`\n", RedactText(m.dataDir)))
	sb.WriteString(fmt.Sprintf("- **Log File**: `%s`\n", RedactText(m.logFilePath)))
	sb.WriteString(fmt.Sprintf("- **Companion Daemon**: %s\n", RedactText(daemon)))
	if m.cfg.ExtraFieldsProvider != nil {
		extra := m.cfg.ExtraFieldsProvider()
		keys := make([]string, 0, len(extra))
		for k := range extra {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			sb.WriteString(fmt.Sprintf("- **%s**: %s\n", k, RedactKeyValue(k, extra[k])))
		}
	}
	if len(tail) > 0 {
		sb.WriteString("\n## Recent Log Tail\n\n```text\n")
		for _, l := range tail {
			sb.WriteString(l + "\n")
		}
		sb.WriteString("```\n")
	}

	m.mu.Lock()
	defer m.mu.Unlock()
	canApply := policy == "auto" && m.channel == ChannelDirect && m.pendingArtifact != nil && len(m.pendingArtifact.SHA256) == 64 &&
		(m.status == StatusUpdateAvailable || m.status == StatusReadyToApply)
	managedCmd := ""
	if m.channel == ChannelWinget {
		managedCmd = "winget upgrade --id " + m.cfg.WingetID
	} else if m.channel != ChannelDirect && m.channel != ChannelDev {
		managedCmd = "Update via " + string(m.channel)
	}

	return Snapshot{
		AppID:               m.cfg.AppID,
		AppName:             m.cfg.AppName,
		CurrentVersion:      cleanVer,
		BuildID:             build,
		Triplet:             m.triplet,
		Toolkit:             m.cfg.Toolkit,
		InstallChannel:      m.channel,
		UpdatePolicy:        policy,
		UpdateStatus:        m.status,
		StatusMessage:       m.statusMsg,
		LatestVersion:       m.latestVersion,
		ReleaseNotesUrl:     m.notesURL,
		ManagedCommand:      managedCmd,
		CanApply:            canApply,
		AutoCheckEnabled:    m.autoCheck,
		VerboseLogging:      m.verbose,
		LogFilePath:         m.logFilePath,
		LogsDir:             m.logsDir,
		ConfigDir:           m.configDir,
		DataDir:             m.dataDir,
		DebugReportMarkdown: sb.String(),
		RecentLogTail:       tail,
	}
}

func (m *Manager) CheckForUpdates() Snapshot {
	if ReadUpdatePolicy(m.cfg.AppID) == "disabled" {
		m.mu.Lock()
		m.status = StatusDisabledByPolicy
		m.statusMsg = "Update checks are disabled by policy."
		m.mu.Unlock()
		return m.Snapshot()
	}

	client := &http.Client{Timeout: 12 * time.Second}
	var urls []string
	if m.cfg.FeedURL != "" {
		urls = append(urls, m.cfg.FeedURL)
	}
	if m.cfg.RepoSlug != "" {
		urls = append(urls,
			"https://github.com/"+m.cfg.RepoSlug+"/releases/latest/download/latest.json",
			"https://api.github.com/repos/"+m.cfg.RepoSlug+"/releases/latest",
		)
	}

	for _, u := range urls {
		req, _ := http.NewRequest("GET", u, nil)
		req.Header.Set("Accept", "application/json")
		req.Header.Set("User-Agent", "devcentr-app-essentials/0.1.0")
		resp, err := client.Do(req)
		if err != nil || resp.StatusCode < 200 || resp.StatusCode >= 300 {
			if resp != nil {
				_ = resp.Body.Close()
			}
			continue
		}
		body, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()

		var feed UpdateFeed
		if json.Unmarshal(body, &feed) == nil && feed.Version != "" {
			return m.applyFeedResult(feed)
		}
		var gh struct {
			TagName string `json:"tag_name"`
			HtmlURL string `json:"html_url"`
			Assets  []struct {
				Name string `json:"name"`
				URL  string `json:"browser_download_url"`
			} `json:"assets"`
		}
		if json.Unmarshal(body, &gh) == nil && gh.TagName != "" {
			var arts []UpdateArtifact
			for _, a := range gh.Assets {
				if strings.HasSuffix(strings.ToLower(a.Name), ".exe") || strings.HasSuffix(strings.ToLower(a.Name), ".zip") || strings.HasSuffix(strings.ToLower(a.Name), ".msi") {
					arts = append(arts, UpdateArtifact{OS: "windows", Arch: "x64", Kind: "portable", Name: a.Name, URL: a.URL})
				}
			}
			return m.applyFeedResult(UpdateFeed{Version: strings.TrimPrefix(gh.TagName, "v"), ReleaseNotesUrl: gh.HtmlURL, Artifacts: arts})
		}
	}

	m.mu.Lock()
	m.status = StatusError
	m.statusMsg = "Could not reach release update feed."
	m.mu.Unlock()
	m.LogWarn("Could not reach release update feed.")
	return m.Snapshot()
}

func (m *Manager) applyFeedResult(feed UpdateFeed) Snapshot {
	ver := strings.TrimPrefix(feed.Version, "v")
	m.mu.Lock()
	m.latestVersion = ver
	m.notesURL = feed.ReleaseNotesUrl
	m.pendingArtifact = nil
	for i := range feed.Artifacts {
		a := &feed.Artifacts[i]
		if strings.EqualFold(a.OS, m.osName) && (strings.EqualFold(a.Arch, m.archName) || a.Arch == "universal") {
			m.pendingArtifact = a
			break
		}
	}
	if CompareSemver(ver, m.cfg.Version) <= 0 {
		m.status = StatusUpToDate
		m.statusMsg = fmt.Sprintf("Up to date (v%s).", strings.TrimPrefix(m.cfg.Version, "v"))
	} else if m.channel != ChannelDirect {
		m.status = StatusManagedExternally
		m.statusMsg = fmt.Sprintf("Version v%s is available via %s.", ver, m.channel)
	} else {
		m.status = StatusUpdateAvailable
		if m.pendingArtifact != nil && len(m.pendingArtifact.SHA256) == 64 {
			m.statusMsg = fmt.Sprintf("Version v%s is available (%s).", ver, m.pendingArtifact.Name)
		} else {
			m.statusMsg = fmt.Sprintf("Version v%s is available on GitHub Releases.", ver)
		}
	}
	msg := m.statusMsg
	m.mu.Unlock()
	m.LogInfo(msg)
	return m.Snapshot()
}

func (m *Manager) InstallUpdate() error {
	m.mu.Lock()
	art := m.pendingArtifact
	ver := m.latestVersion
	m.mu.Unlock()
	if art == nil || len(art.SHA256) != 64 {
		return errors.New("no verified direct update artifact staged")
	}
	stagingDir := filepath.Join(m.dataDir, "updates", ver)
	if err := os.MkdirAll(stagingDir, 0o755); err != nil {
		return err
	}
	dest := filepath.Join(stagingDir, art.Name)
	resp, err := http.Get(art.URL)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("download status %d", resp.StatusCode)
	}
	part := dest + ".part"
	f, err := os.Create(part)
	if err != nil {
		return err
	}
	h := sha256.New()
	if _, err := io.Copy(io.MultiWriter(f, h), resp.Body); err != nil {
		_ = f.Close()
		_ = os.Remove(part)
		return err
	}
	_ = f.Close()
	actual := hex.EncodeToString(h.Sum(nil))
	if !strings.EqualFold(actual, art.SHA256) {
		_ = os.Remove(part)
		return errors.New("sha256 mismatch")
	}
	_ = os.Remove(dest)
	if err := os.Rename(part, dest); err != nil {
		return err
	}
	if m.cfg.OnBeforeApply != nil {
		m.cfg.OnBeforeApply()
	}
	if err := launchInstallerHidden(dest, m.exePath, stagingDir); err != nil {
		return err
	}
	if m.cfg.OnRequestQuit != nil {
		m.cfg.OnRequestQuit()
	}
	return nil
}

func (m *Manager) ExportDebugDump() (string, error) {
	snap := m.Snapshot()
	stamp := strings.NewReplacer(":", "-", ".", "-").Replace(time.Now().UTC().Format(time.RFC3339))
	out := filepath.Join(m.logsDir, "dumps", fmt.Sprintf("%s-debug-%s.txt", m.cfg.AppID, stamp))
	if err := os.MkdirAll(filepath.Dir(out), 0o755); err != nil {
		return "", err
	}
	if err := os.WriteFile(out, []byte(snap.DebugReportMarkdown), 0o644); err != nil {
		return "", err
	}
	m.LogInfo("Exported redacted debug dump to " + out)
	return out, nil
}

func (m *Manager) CopyDebugInfo() bool {
	return copyClipboardHidden(m.Snapshot().DebugReportMarkdown)
}

func (m *Manager) OpenLogFile() bool   { return openPathHidden(m.logFilePath) }
func (m *Manager) OpenLogsFolder() bool { return openPathHidden(m.logsDir) }

func runSilentExec(cmd *exec.Cmd) error {
	setHiddenCmdAttrs(cmd)
	return cmd.Run()
}
