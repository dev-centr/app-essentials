/// SemVer parsing, build metadata, install-channel detection, and update policy resolution.
module app_essentials.versioning;

import std.algorithm : canFind;
import std.conv : to;
import std.file : thisExePath;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : indexOf, split, strip, toLower, toUpper;

enum InstallChannel : string
{
    direct = "direct",
    winget = "winget",
    msstore = "msstore",
    homebrew = "homebrew",
    packageManager = "package_manager",
    scoop = "scoop",
    cargo = "cargo",
    npm = "npm",
    dev = "dev",
}

enum UpdatePolicy : string
{
    auto_ = "auto",
    notifyOnly = "notify_only",
    disabled = "disabled",
}

struct Semver
{
    uint major;
    uint minor;
    uint patch;
    string prerelease;
    bool valid;
}

Semver parseSemver(string raw) @safe pure
{
    auto s = raw.strip();
    if (s.length && (s[0] == 'v' || s[0] == 'V'))
        s = s[1 .. $];
    auto plusIdx = s.indexOf('+');
    if (plusIdx >= 0)
        s = s[0 .. plusIdx];
    string pre;
    auto dashIdx = s.indexOf('-');
    if (dashIdx >= 0)
    {
        pre = s[dashIdx + 1 .. $];
        s = s[0 .. dashIdx];
    }
    auto parts = s.split('.');
    if (parts.length != 3)
        return Semver.init;
    try
    {
        return Semver(parts[0].to!uint, parts[1].to!uint, parts[2].to!uint, pre, true);
    }
    catch (Exception)
    {
        return Semver.init;
    }
}

int compareSemver(string aRaw, string bRaw) @safe pure
{
    auto a = parseSemver(aRaw);
    auto b = parseSemver(bRaw);
    if (!a.valid || !b.valid)
        return aRaw < bRaw ? -1 : (aRaw > bRaw ? 1 : 0);
    if (a.major != b.major)
        return a.major < b.major ? -1 : 1;
    if (a.minor != b.minor)
        return a.minor < b.minor ? -1 : 1;
    if (a.patch != b.patch)
        return a.patch < b.patch ? -1 : 1;
    if (!a.prerelease.length && !b.prerelease.length)
        return 0;
    if (!a.prerelease.length)
        return 1;
    if (!b.prerelease.length)
        return -1;
    return a.prerelease < b.prerelease ? -1 : (a.prerelease > b.prerelease ? 1 : 0);
}

bool isNewerVersion(string candidate, string current) @safe pure
{
    return compareSemver(candidate, current) > 0;
}

string normalizeEnvPrefix(string appId) @safe pure
{
    string outStr;
    foreach (c; appId)
    {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
            outStr ~= c;
        else if (outStr.length && outStr[$ - 1] != '_')
            outStr ~= '_';
    }
    return outStr.strip("_").toUpper();
}

UpdatePolicy readUpdatePolicy(string appId, string configPolicy = null) @safe
{
    auto prefix = normalizeEnvPrefix(appId);
    string[] candidates = [
        environment.get(prefix ~ "_UPDATE_POLICY", ""),
        (environment.get(prefix ~ "_DISABLE_AUTO_UPDATE", "") == "1"
            || environment.get(prefix ~ "_DISABLE_AUTO_UPDATE", "").toLower() == "true")
            ? "disabled" : "",
        environment.get("DEVCENTR_UPDATE_POLICY", ""),
        configPolicy,
    ];
    foreach (raw; candidates)
    {
        auto norm = raw.strip().toLower();
        if (!norm.length)
            continue;
        if (norm == "disabled" || norm == "off" || norm == "none")
            return UpdatePolicy.disabled;
        if (norm == "notify_only" || norm == "notify" || norm == "manual")
            return UpdatePolicy.notifyOnly;
        if (norm == "auto" || norm == "enabled")
            return UpdatePolicy.auto_;
    }
    return UpdatePolicy.auto_;
}

void currentTriplet(out string osName, out string archName, out string triplet) @safe pure nothrow
{
    version (Windows)
        osName = "windows";
    else version (OSX)
        osName = "macos";
    else
        osName = "linux";

    version (AArch64)
        archName = "arm64";
    else version (X86_64)
        archName = "x64";
    else version (X86)
        archName = "x86";
    else
        archName = "x64";

    triplet = osName ~ "-" ~ archName;
}

InstallChannel detectInstallChannel(string exePathOverride = null) @safe
{
    auto envOverride = environment.get("DEVCENTR_INSTALL_CHANNEL", "").strip().toLower();
    if (envOverride.length)
    {
        switch (envOverride)
        {
        case "direct":
            return InstallChannel.direct;
        case "winget":
            return InstallChannel.winget;
        case "msstore":
            return InstallChannel.msstore;
        case "homebrew":
            return InstallChannel.homebrew;
        case "package_manager":
            return InstallChannel.packageManager;
        case "scoop":
            return InstallChannel.scoop;
        case "cargo":
            return InstallChannel.cargo;
        case "npm":
            return InstallChannel.npm;
        case "dev":
            return InstallChannel.dev;
        default:
            break;
        }
    }

    string exe = exePathOverride.length ? exePathOverride : "";
    if (!exe.length)
    {
        try
            exe = thisExePath();
        catch (Exception)
            exe = "";
    }
    string lower;
    foreach (c; exe.toLower())
        lower ~= (c == '\\') ? '/' : c;

    if (lower.canFind("/windowsapps/"))
        return InstallChannel.msstore;
    if (lower.canFind("/winget/packages/") || lower.canFind("/microsoft/winget/"))
        return InstallChannel.winget;
    if (lower.canFind("/scoop/apps/"))
        return InstallChannel.scoop;
    if (lower.canFind("/opt/homebrew/") || lower.canFind("/usr/local/cellar/") || lower.canFind("/home/linuxbrew/"))
        return InstallChannel.homebrew;
    if (lower.canFind("/.cargo/bin/"))
        return InstallChannel.cargo;
    if (lower.canFind("/node_modules/"))
        return InstallChannel.npm;
    if (lower.canFind("/usr/bin/") || lower.canFind("/.nix-profile/") || lower.canFind("/nix/store/")
        || lower.canFind("/snap/") || lower.canFind("/flatpak/"))
        return InstallChannel.packageManager;
    if (lower.canFind("/target/debug/") || lower.canFind("/target/release/")
        || lower.canFind("/.dub/") || lower.canFind("dub-test-"))
        return InstallChannel.dev;
    return InstallChannel.direct;
}

struct AppDirs
{
    string logsDir;
    string configDir;
    string dataDir;
}

AppDirs defaultAppDirs(string appId, string appName) @safe
{
    auto name = appName.length ? appName : appId;
    version (Windows)
    {
        auto home = environment.get("USERPROFILE", "C:\\Users\\Default");
        auto localAppData = environment.get("LOCALAPPDATA", buildPath(home, "AppData", "Local"));
        auto roamingAppData = environment.get("APPDATA", buildPath(home, "AppData", "Roaming"));
        return AppDirs(
            buildPath(localAppData, name, "logs"),
            buildPath(roamingAppData, name),
            buildPath(localAppData, name)
        );
    }
    else version (OSX)
    {
        auto home = environment.get("HOME", "/tmp");
        return AppDirs(
            buildPath(home, "Library", "Logs", name),
            buildPath(home, "Library", "Application Support", name),
            buildPath(home, "Library", "Application Support", name)
        );
    }
    else
    {
        auto home = environment.get("HOME", "/tmp");
        auto stateHome = environment.get("XDG_STATE_HOME", buildPath(home, ".local", "state"));
        auto configHome = environment.get("XDG_CONFIG_HOME", buildPath(home, ".config"));
        auto dataHome = environment.get("XDG_DATA_HOME", buildPath(home, ".local", "share"));
        return AppDirs(
            buildPath(stateHome, appId, "logs"),
            buildPath(configHome, appId),
            buildPath(dataHome, appId)
        );
    }
}

struct BuildInfo
{
    string appId;
    string appName;
    string appVersion;
    string buildId;
    string commitSha;
    string channel = "stable";
    string toolkit = "D";
    string repoSlug;
    string feedUrl;
    string homepageUrl;
    string issuesUrl;
    string wingetId;
    string msStoreUrl;
    string homebrewCask;
    string logsDir;
    string configDir;
    string dataDir;
    string executablePath;
    string[] quietInstallerArgs;
    bool relaunchAfterInstall = true;
}

unittest
{
    assert(compareSemver("v0.2.0", "0.1.9") > 0);
    assert(compareSemver("1.0.0", "1.0.0-alpha.1") > 0);
    assert(compareSemver("1.2.3", "v1.2.3") == 0);
    assert(detectInstallChannel(`C:\Program Files\WindowsApps\App\app.exe`) == InstallChannel.msstore);
    assert(detectInstallChannel(`Z:\code\foo\.dub\app.exe`) == InstallChannel.dev);
    assert(detectInstallChannel(`C:\Program Files\Vibrato\Vibrato.exe`) == InstallChannel.direct);
}
