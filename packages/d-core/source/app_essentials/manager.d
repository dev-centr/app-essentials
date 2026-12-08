/// High-level AppEssentials controller and standardized UI snapshot model.
module app_essentials.manager;

import app_essentials.diagnostics : copyTextToClipboard, DebugContext, exportDebugDump,
    formatDebugReportMarkdown, openPathExternal, osSummary;
import app_essentials.logging : AppLogger, LogLevel;
import app_essentials.updater : downloadAndVerifyArtifact, fetchUpdateFeedWithFallback,
    launchQuitFirstInstaller, managedUpgradeCommand, selectBestArtifact, UpdateArtifact,
    UpdateFeed, UpdateStatus;
import app_essentials.versioning : BuildInfo, currentTriplet, defaultAppDirs,
    detectInstallChannel, InstallChannel, isNewerVersion, readUpdatePolicy, UpdatePolicy;
import std.datetime.systime : Clock;
import std.file : thisExePath;
import std.path : buildPath;

struct UpdatesDiagnosticsSnapshot
{
    string appId;
    string appName;
    string currentVersion;
    string buildId;
    string commitSha;
    string triplet;
    string toolkit;
    string installChannel;
    string updatePolicy;
    string updateStatus;
    string statusMessage;
    string latestVersion;
    string lastCheckedAt;
    string releaseNotesUrl;
    string managedCommand;
    bool canApply;
    bool busy;
    bool autoCheckEnabled = true;
    bool verboseLogging;
    string logFilePath;
    string logsDir;
    string configDir;
    string dataDir;
    string executablePath;
    string osVersion;
    string daemonStatus = "standalone";
    string debugReportMarkdown;
    string[] recentLogTail;
}

final class AppEssentials
{
    const BuildInfo info;
    AppLogger logger;
    const InstallChannel channel;
    const string osName;
    const string archName;
    const string triplet;
    const string logsDir;
    const string configDir;
    const string dataDir;
    const string executablePath;

    string delegate() daemonStatusProvider;
    string[string] delegate() extraDebugFieldsProvider;
    void delegate() onBeforeApplyUpdate;
    void delegate() onRequestQuit;
    void delegate() onStateChanged;

    private bool autoCheckEnabled = true;
    private UpdateStatus status = UpdateStatus.idle;
    private string statusMessage = "Click Check for updates to query the release feed.";
    private string latestVersion;
    private string lastCheckedAt;
    private string releaseNotesUrl;
    private bool busy;
    private bool hasPendingArtifact;
    private UpdateArtifact pendingArtifact;
    private string lastCopiedNotice;

    this(BuildInfo info, bool startVerbose = false) @trusted
    {
        this.info = info;
        string exe = info.executablePath;
        if (!exe.length)
        {
            try
                exe = thisExePath();
            catch (Exception)
                exe = "";
        }
        this.executablePath = exe;
        string os, arch, trip;
        currentTriplet(os, arch, trip);
        this.osName = os;
        this.archName = arch;
        this.triplet = trip;
        this.channel = detectInstallChannel(exe);

        auto defaults = defaultAppDirs(info.appId, info.appName);
        this.logsDir = info.logsDir.length ? info.logsDir : defaults.logsDir;
        this.configDir = info.configDir.length ? info.configDir : defaults.configDir;
        this.dataDir = info.dataDir.length ? info.dataDir : defaults.dataDir;

        auto cleanVer = info.appVersion.length && info.appVersion[0] == 'v'
            ? info.appVersion[1 .. $] : info.appVersion;
        auto effBuild = info.buildId.length ? info.buildId : cleanVer;

        this.logger = new AppLogger(info.appId, info.appName, cleanVer, effBuild,
            this.triplet, cast(string) this.channel, this.logsDir,
            5 * 1024 * 1024, 4, 40, startVerbose);

        auto policy = readUpdatePolicy(info.appId);
        if (policy == UpdatePolicy.disabled)
        {
            status = UpdateStatus.disabledByPolicy;
            statusMessage = "Automatic updates disabled by environment/enterprise policy.";
        }
        else if (channel != InstallChannel.direct)
        {
            status = UpdateStatus.managedExternally;
            statusMessage = "Managed by " ~ cast(string) channel ~ ". Check still reports newer releases.";
        }
    }

    UpdatesDiagnosticsSnapshot snapshot() @trusted
    {
        auto cleanVer = info.appVersion.length && info.appVersion[0] == 'v'
            ? info.appVersion[1 .. $] : info.appVersion;
        auto effBuild = info.buildId.length ? info.buildId : cleanVer;
        auto policy = readUpdatePolicy(info.appId);
        auto daemon = daemonStatusProvider !is null ? daemonStatusProvider() : "standalone";
        auto extra = extraDebugFieldsProvider !is null ? extraDebugFieldsProvider() : null;
        auto tail = logger.readTail(25);
        auto managedCmd = managedUpgradeCommand(channel, info.repoSlug, info.wingetId,
            info.msStoreUrl, info.homebrewCask);

        DebugContext ctx;
        ctx.appId = info.appId;
        ctx.appName = info.appName;
        ctx.appVersion = cleanVer;
        ctx.buildId = effBuild;
        ctx.commitSha = info.commitSha;
        ctx.triplet = triplet;
        ctx.toolkit = info.toolkit;
        ctx.installChannel = cast(string) channel;
        ctx.updatePolicy = cast(string) policy;
        ctx.executablePath = executablePath;
        ctx.configDir = configDir;
        ctx.dataDir = dataDir;
        ctx.logsDir = logsDir;
        ctx.logFilePath = logger.logFilePath;
        ctx.daemonStatus = daemon;
        ctx.extraFields = extra;
        ctx.recentLogTail = tail;

        UpdatesDiagnosticsSnapshot snap;
        snap.appId = info.appId;
        snap.appName = info.appName;
        snap.currentVersion = cleanVer;
        snap.buildId = effBuild;
        snap.commitSha = info.commitSha;
        snap.triplet = triplet;
        snap.toolkit = info.toolkit;
        snap.installChannel = cast(string) channel;
        snap.updatePolicy = cast(string) policy;
        snap.updateStatus = cast(string) status;
        snap.statusMessage = statusMessage;
        snap.latestVersion = latestVersion;
        snap.lastCheckedAt = lastCheckedAt;
        snap.releaseNotesUrl = releaseNotesUrl;
        snap.managedCommand = managedCmd;
        snap.canApply = policy == UpdatePolicy.auto_
            && channel == InstallChannel.direct
            && hasPendingArtifact
            && pendingArtifact.sha256.length == 64
            && (status == UpdateStatus.updateAvailable || status == UpdateStatus.readyToApply);
        snap.busy = busy;
        snap.autoCheckEnabled = autoCheckEnabled;
        snap.verboseLogging = logger.isVerbose();
        snap.logFilePath = logger.logFilePath;
        snap.logsDir = logsDir;
        snap.configDir = configDir;
        snap.dataDir = dataDir;
        snap.executablePath = executablePath;
        snap.osVersion = osSummary();
        snap.daemonStatus = daemon;
        snap.debugReportMarkdown = formatDebugReportMarkdown(ctx);
        snap.recentLogTail = tail;
        return snap;
    }

    UpdatesDiagnosticsSnapshot checkForUpdates() @trusted
    {
        auto policy = readUpdatePolicy(info.appId);
        if (policy == UpdatePolicy.disabled)
        {
            status = UpdateStatus.disabledByPolicy;
            statusMessage = "Update checks are disabled by policy.";
            notifyChanged();
            return snapshot();
        }

        busy = true;
        status = UpdateStatus.checking;
        statusMessage = "Checking for updates...";
        logger.info("Checking updates from " ~ (info.feedUrl.length ? info.feedUrl : info.repoSlug));
        notifyChanged();

        scope (exit)
            busy = false;

        UpdateFeed feed;
        string errMsg;
        if (!fetchUpdateFeedWithFallback(info.repoSlug, info.feedUrl, feed, errMsg))
        {
            status = UpdateStatus.error;
            statusMessage = errMsg;
            logger.warn(errMsg);
            notifyChanged();
            return snapshot();
        }

        try
            lastCheckedAt = Clock.currTime().toISOExtString();
        catch (Exception)
            lastCheckedAt = "";

        latestVersion = feed.version_;
        releaseNotesUrl = feed.releaseNotesUrl.length
            ? feed.releaseNotesUrl
            : (info.repoSlug.length ? ("https://github.com/" ~ info.repoSlug ~ "/releases/tag/v" ~ feed.version_) : "");

        hasPendingArtifact = selectBestArtifact(feed.artifacts, osName, archName, pendingArtifact);

        if (!isNewerVersion(feed.version_, info.appVersion))
        {
            status = UpdateStatus.upToDate;
            statusMessage = "Up to date (v" ~ (info.appVersion.length && info.appVersion[0] == 'v'
                ? info.appVersion[1 .. $] : info.appVersion) ~ ").";
            logger.info(statusMessage);
            notifyChanged();
            return snapshot();
        }

        if (channel != InstallChannel.direct)
        {
            auto cmd = managedUpgradeCommand(channel, info.repoSlug, info.wingetId,
                info.msStoreUrl, info.homebrewCask);
            status = UpdateStatus.managedExternally;
            statusMessage = "Version v" ~ feed.version_ ~ " is available. Upgrade via "
                ~ (cmd.length ? cmd : cast(string) channel) ~ ".";
            logger.info(statusMessage);
            notifyChanged();
            return snapshot();
        }

        status = UpdateStatus.updateAvailable;
        statusMessage = (hasPendingArtifact && pendingArtifact.sha256.length == 64)
            ? ("Version v" ~ feed.version_ ~ " is available (" ~ pendingArtifact.name ~ ").")
            : ("Version v" ~ feed.version_ ~ " is available on GitHub Releases.");
        logger.info(statusMessage);
        notifyChanged();
        return snapshot();
    }

    UpdatesDiagnosticsSnapshot installUpdate() @trusted
    {
        if (!hasPendingArtifact || channel != InstallChannel.direct)
        {
            status = UpdateStatus.error;
            statusMessage = "No verified direct-install update artifact is available.";
            notifyChanged();
            return snapshot();
        }

        busy = true;
        scope (exit)
            busy = false;
        auto stagingDir = buildPath(dataDir, "updates", latestVersion.length ? latestVersion : "latest");
        try
        {
            status = UpdateStatus.downloading;
            statusMessage = "Downloading " ~ pendingArtifact.name ~ "...";
            notifyChanged();
            auto stagedPath = downloadAndVerifyArtifact(pendingArtifact, stagingDir);
            status = UpdateStatus.readyToApply;
            statusMessage = "Verified SHA-256 and staged " ~ pendingArtifact.name ~ ". Restarting to apply...";
            logger.info(statusMessage);
            notifyChanged();

            if (onBeforeApplyUpdate !is null)
                onBeforeApplyUpdate();
            launchQuitFirstInstaller(stagedPath, executablePath, stagingDir,
                info.relaunchAfterInstall, info.quietInstallerArgs);
            if (onRequestQuit !is null)
                onRequestQuit();
        }
        catch (Exception e)
        {
            status = UpdateStatus.error;
            statusMessage = "Update failed: " ~ e.msg;
            logger.error(statusMessage);
            notifyChanged();
        }
        return snapshot();
    }

    void setAutoCheck(bool enabled) @safe
    {
        autoCheckEnabled = enabled;
        logger.info(enabled ? "Automatic startup update check enabled" : "Automatic startup update check disabled");
        notifyChanged();
    }

    void setVerboseLogging(bool enabled) @trusted
    {
        logger.setVerbose(enabled);
        notifyChanged();
    }

    bool copyDebugInfo() @trusted
    {
        auto ok = copyTextToClipboard(snapshot().debugReportMarkdown);
        lastCopiedNotice = ok ? "Copied debug information" : "Clipboard copy failed";
        return ok;
    }

    string exportDebugDumpFile(string dest = null) @trusted
    {
        auto path = exportDebugDump(logsDir, info.appId, snapshot().debugReportMarkdown, dest);
        logger.info("Exported redacted debug dump to " ~ path);
        return path;
    }

    bool openLogFile() @trusted
    {
        return openPathExternal(logger.logFilePath);
    }

    bool openLogsFolder() @trusted
    {
        return openPathExternal(logsDir);
    }

    private void notifyChanged() @trusted
    {
        if (onStateChanged !is null)
            onStateChanged();
    }
}

unittest
{
    import std.file : exists, rmdirRecurse, tempDir;
    auto root = buildPath(tempDir(), "app_essentials_mgr_test");
    if (exists(root))
        rmdirRecurse(root);
    scope (exit)
        if (exists(root))
            rmdirRecurse(root);

    BuildInfo info;
    info.appId = "demo";
    info.appName = "Demo";
    info.appVersion = "0.1.0";
    info.repoSlug = "dev-centr/demo";
    info.logsDir = buildPath(root, "logs");
    info.configDir = buildPath(root, "config");
    info.dataDir = buildPath(root, "data");

    auto mgr = new AppEssentials(info);
    auto snap = mgr.snapshot();
    assert(snap.currentVersion == "0.1.0");
    assert(snap.logsDir == info.logsDir);
    auto dump = mgr.exportDebugDumpFile();
    assert(exists(dump));
}
