/// Canonical latest.json + legacy feed + GitHub Releases updater with SHA-256 verification and quit-first installer apply.
module app_essentials.updater;

import app_essentials.http : httpDownloadFile, httpGetText;
import app_essentials.versioning : InstallChannel, isNewerVersion;
import std.algorithm : canFind, endsWith;
import std.ascii : LetterCase, toLower;
import std.conv : to;
import std.digest.sha : sha256Of, toHexString;
import std.file : exists, mkdirRecurse, read, remove, rename, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : baseName, buildPath, dirName, extension;
import std.process : thisProcessID;
import std.string : indexOf, splitLines, strip, toLower;

struct UpdateArtifact
{
    string os;
    string arch;
    string kind;
    string name;
    string url;
    string sha256;
    ulong size;
}

struct UpdateFeed
{
    string schema;
    string app;
    string channel;
    string version_;
    string buildId;
    string publishedAt;
    string releaseNotesUrl;
    string notes;
    UpdateArtifact[] artifacts;
}

enum UpdateStatus : string
{
    idle = "idle",
    checking = "checking",
    upToDate = "up_to_date",
    updateAvailable = "update_available",
    managedExternally = "managed_externally",
    disabledByPolicy = "disabled_by_policy",
    downloading = "downloading",
    readyToApply = "ready_to_apply",
    error = "error",
}

string[string] parseSha256Sums(string content) @safe
{
    string[string] map;
    foreach (raw; content.splitLines())
    {
        auto line = raw.strip();
        if (line.length < 66)
            continue;
        auto hashPart = line[0 .. 64].toLower();
        bool hexOk = true;
        foreach (c; hashPart)
        {
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
            {
                hexOk = false;
                break;
            }
        }
        if (!hexOk)
            continue;
        auto rest = line[64 .. $].strip();
        if (rest.length && rest[0] == '*')
            rest = rest[1 .. $].strip();
        if (rest.length)
            map[rest] = hashPart;
    }
    return map;
}

private string strField(ref const JSONValue obj, string key, string fallback = "") @trusted
{
    if (obj.type != JSONType.object)
        return fallback;
    if (auto p = key in obj)
        if (p.type == JSONType.string)
            return p.str;
    return fallback;
}

bool parseUpdateFeed(string jsonText, out UpdateFeed feed, out string sumsUrl) @trusted
{
    sumsUrl = "";
    JSONValue root;
    try
        root = parseJSON(jsonText);
    catch (Exception)
        return false;

    if (root.type != JSONType.object)
        return false;

    if (auto verP = "version" in root)
    {
        if (verP.type != JSONType.string)
            return false;
        feed.schema = strField(root, "schema");
        feed.app = strField(root, "app");
        feed.channel = strField(root, "channel", "stable");
        feed.version_ = verP.str;
        if (feed.version_.length && feed.version_[0] == 'v')
            feed.version_ = feed.version_[1 .. $];
        feed.buildId = strField(root, "buildId");
        feed.publishedAt = strField(root, "publishedAt");
        feed.releaseNotesUrl = strField(root, "releaseNotesUrl");
        feed.notes = strField(root, "notes");

        if (auto artP = "artifacts" in root)
        {
            if (artP.type == JSONType.array)
            {
                foreach (item; artP.array)
                {
                    if (item.type != JSONType.object)
                        continue;
                    UpdateArtifact a;
                    a.os = strField(item, "os");
                    a.arch = strField(item, "arch");
                    a.kind = strField(item, "kind");
                    a.name = strField(item, "name");
                    a.url = strField(item, "url");
                    a.sha256 = strField(item, "sha256").toLower();
                    if (auto sz = "size" in item)
                        if (sz.type == JSONType.integer || sz.type == JSONType.uinteger)
                            a.size = sz.get!ulong;
                    if (a.url.length)
                        feed.artifacts ~= a;
                }
            }
            else if (artP.type == JSONType.object)
            {
                // Vibrato legacy platform-keyed map: artifacts["windows-x64"].setup / .portable
                foreach (platKey, kindsVal; artP.object)
                {
                    if (kindsVal.type != JSONType.object)
                        continue;
                    auto dash = platKey.indexOf('-');
                    auto osPart = dash >= 0 ? platKey[0 .. dash] : "windows";
                    auto archPart = dash >= 0 ? platKey[dash + 1 .. $] : "x64";
                    foreach (kindKey, item; kindsVal.object)
                    {
                        if (item.type != JSONType.object)
                            continue;
                        UpdateArtifact a;
                        a.os = osPart;
                        a.arch = archPart;
                        a.kind = kindKey == "setup" ? (osPart == "windows" ? "nsis" : "installer") : kindKey;
                        a.url = strField(item, "url");
                        a.name = strField(item, "name", baseName(a.url));
                        a.sha256 = strField(item, "sha256").toLower();
                        if (a.url.length && a.sha256.length)
                            feed.artifacts ~= a;
                    }
                }
            }
        }
        return true;
    }

    if (auto tagP = "tag_name" in root)
    {
        if (tagP.type != JSONType.string)
            return false;
        feed.channel = "stable";
        feed.version_ = tagP.str;
        if (feed.version_.length && (feed.version_[0] == 'v' || feed.version_[0] == 'V'))
            feed.version_ = feed.version_[1 .. $];
        feed.publishedAt = strField(root, "published_at");
        feed.releaseNotesUrl = strField(root, "html_url");
        if (auto assetsP = "assets" in root)
        {
            if (assetsP.type == JSONType.array)
            {
                foreach (asset; assetsP.array)
                {
                    if (asset.type != JSONType.object)
                        continue;
                    auto name = strField(asset, "name");
                    auto url = strField(asset, "browser_download_url");
                    auto lower = name.toLower();
                    if (lower == "sha256sums" || lower == "sha256sums.txt")
                    {
                        sumsUrl = url;
                        continue;
                    }
                    if (!name.length || !url.length || lower == "latest.json")
                        continue;
                    UpdateArtifact a;
                    a.name = name;
                    a.url = url;
                    a.os = (lower.canFind("win") || lower.endsWith(".exe") || lower.endsWith(".msi"))
                        ? "windows"
                        : ((lower.canFind("mac") || lower.canFind("darwin") || lower.endsWith(".dmg"))
                            ? "macos" : "linux");
                    a.arch = (lower.canFind("arm64") || lower.canFind("aarch64"))
                        ? "arm64"
                        : ((lower.canFind("x86") || lower.canFind("i686")) ? "x86" : "x64");
                    a.kind = lower.endsWith(".msi") ? "msi"
                        : (lower.canFind("setup") && lower.endsWith(".exe")) ? "nsis"
                        : lower.endsWith(".dmg") ? "dmg"
                        : lower.endsWith(".appimage") ? "appimage"
                        : lower.endsWith(".zip") ? "zip" : "portable";
                    feed.artifacts ~= a;
                }
            }
        }
        return true;
    }

    return false;
}

private int kindRank(string osName, string kind) @safe pure
{
    auto k = kind.toLower();
    if (osName == "windows")
    {
        switch (k)
        {
        case "nsis": return 0;
        case "msi": return 1;
        case "portable": return 2;
        case "zip": return 3;
        default: return 10;
        }
    }
    if (osName == "macos")
    {
        switch (k)
        {
        case "dmg": return 0;
        case "pkg": return 1;
        case "zip": return 2;
        default: return 10;
        }
    }
    switch (k)
    {
    case "appimage": return 0;
    case "deb": return 1;
    case "tar.gz": return 2;
    case "zip": return 3;
    default: return 10;
    }
}

bool selectBestArtifact(const(UpdateArtifact)[] artifacts, string targetOs, string targetArch, out UpdateArtifact selected) @safe
{
    bool found;
    int bestScore = 999;
    foreach (a; artifacts)
    {
        if (a.os.toLower() != targetOs)
            continue;
        auto aa = a.arch.toLower();
        if (aa != targetArch && aa != "universal")
            continue;
        auto score = kindRank(targetOs, a.kind);
        if (!found || score < bestScore)
        {
            bestScore = score;
            selected = a;
            found = true;
        }
    }
    return found;
}

string managedUpgradeCommand(InstallChannel ch, string repoSlug, string wingetId = "", string msStoreUrl = "", string homebrewCask = "") @safe
{
    switch (ch)
    {
    case InstallChannel.winget:
        return wingetId.length ? ("winget upgrade --id " ~ wingetId) : "winget upgrade";
    case InstallChannel.msstore:
        return msStoreUrl.length ? msStoreUrl : "Update via Microsoft Store Library";
    case InstallChannel.homebrew:
        return homebrewCask.length ? ("brew upgrade --cask " ~ homebrewCask) : "brew upgrade";
    case InstallChannel.packageManager:
        return "Update via your system package manager";
    case InstallChannel.scoop:
        return "scoop update " ~ baseName(repoSlug);
    case InstallChannel.cargo:
        return "cargo install --locked " ~ baseName(repoSlug);
    case InstallChannel.npm:
        return "pnpm up -g " ~ baseName(repoSlug);
    default:
        return "";
    }
}

bool fetchUpdateFeedWithFallback(string repoSlug, string explicitFeedUrl, out UpdateFeed feed, out string errMsg) @safe
{
    string[] urls;
    if (explicitFeedUrl.length)
        urls ~= explicitFeedUrl;
    if (repoSlug.length)
    {
        urls ~= "https://github.com/" ~ repoSlug ~ "/releases/latest/download/latest.json";
        urls ~= "https://api.github.com/repos/" ~ repoSlug ~ "/releases/latest";
    }

    foreach (url; urls)
    {
        auto resp = httpGetText(url);
        if (!resp.ok())
            continue;
        string sumsUrl;
        UpdateFeed parsed;
        if (!parseUpdateFeed(resp.bodyText, parsed, sumsUrl))
            continue;
        if (sumsUrl.length)
        {
            auto sumsResp = httpGetText(sumsUrl);
            if (sumsResp.ok())
            {
                auto sums = parseSha256Sums(sumsResp.bodyText);
                foreach (ref a; parsed.artifacts)
                    if (!a.sha256.length)
                        if (auto h = a.name in sums)
                            a.sha256 = *h;
            }
        }
        feed = parsed;
        return true;
    }
    errMsg = "Could not reach release update feed.";
    return false;
}

bool verifyFileSha256(string filePath, string expectedHex) @safe
{
    if (!exists(filePath) || expectedHex.length != 64)
        return false;
    try
    {
        auto bytes = cast(const(ubyte)[]) read(filePath);
        auto digest = sha256Of(bytes);
        auto actual = toHexString!(LetterCase.lower)(digest);
        return actual == expectedHex.toLower();
    }
    catch (Exception)
    {
        return false;
    }
}

string downloadAndVerifyArtifact(in UpdateArtifact artifact, string stagingDir) @safe
{
    if (artifact.sha256.length != 64)
        throw new Exception("Refusing update without SHA-256 verification hash");
    mkdirRecurse(stagingDir);
    auto dest = buildPath(stagingDir, artifact.name);
    auto resp = httpDownloadFile(artifact.url, dest);
    if (!resp.ok())
        throw new Exception("Update download failed: " ~ resp.errorMessage);
    if (!verifyFileSha256(dest, artifact.sha256))
    {
        if (exists(dest))
            remove(dest);
        throw new Exception("Downloaded update failed SHA-256 checksum verification");
    }
    return dest;
}

private string psQuote(string s) @safe pure
{
    import std.array : replace;
    return "'" ~ s.replace("'", "''") ~ "'";
}

void launchQuitFirstInstaller(string stagedPath, string targetExe, string stagingDir,
    bool relaunchAfterInstall = true, const(string)[] extraInstallerArgs = null) @trusted
{
    mkdirRecurse(stagingDir);
    auto pid = thisProcessID();
    auto ext = extension(stagedPath).toLower();

    version (Windows)
    {
        import core.sys.windows.windows;
        import std.utf : toUTF16z;

        auto scriptPath = buildPath(stagingDir, "apply-once.ps1");
        string body;
        body ~= "$ErrorActionPreference = 'Stop'\n";
        body ~= "$pidToWait = " ~ pid.to!string ~ "\n";
        body ~= "for ($i = 0; $i -lt 120; $i++) {\n";
        body ~= "  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }\n";
        body ~= "  Start-Sleep -Milliseconds 250\n";
        body ~= "}\n";
        if (ext == ".zip")
        {
            body ~= "$dest = Split-Path -Parent " ~ psQuote(targetExe) ~ "\n";
            body ~= "Expand-Archive -LiteralPath " ~ psQuote(stagedPath) ~ " -DestinationPath $dest -Force\n";
        }
        else if (ext == ".msi")
        {
            body ~= "Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "
                ~ psQuote(stagedPath) ~ ", '/passive', '/norestart') -Wait -WindowStyle Hidden\n";
        }
        else
        {
            string argExpr = extraInstallerArgs.length ? "" : "'/S'";
            if (extraInstallerArgs.length)
            {
                foreach (i, a; extraInstallerArgs)
                {
                    if (i) argExpr ~= ", ";
                    argExpr ~= psQuote(a);
                }
            }
            body ~= "Start-Process -FilePath " ~ psQuote(stagedPath) ~ " -ArgumentList @(" ~ argExpr
                ~ ") -Wait -WindowStyle Hidden\n";
        }
        if (relaunchAfterInstall)
            body ~= "if (Test-Path -LiteralPath " ~ psQuote(targetExe) ~ ") { Start-Process -FilePath " ~ psQuote(targetExe) ~ " }\n";
        body ~= "Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n";

        write(scriptPath, body);

        auto cmdLine = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" ~ scriptPath ~ "\"";
        auto mutCmd = (cmdLine ~ "\0").toUTF16z;
        STARTUPINFOW si;
        si.cb = STARTUPINFOW.sizeof;
        PROCESS_INFORMATION pi;
        enum DWORD CREATE_NO_WINDOW = 0x08000000;
        enum DWORD CREATE_NEW_PROCESS_GROUP = 0x00000200;
        enum DWORD CREATE_BREAKAWAY_FROM_JOB = 0x01000000;

        auto created = CreateProcessW(null, cast(wchar*) mutCmd, null, null, FALSE,
            CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB,
            null, null, &si, &pi);
        if (!created)
        {
            created = CreateProcessW(null, cast(wchar*) mutCmd, null, null, FALSE,
                CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP,
                null, null, &si, &pi);
        }
        if (created)
        {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
    }
    else
    {
        import std.process : Config, spawnProcess;
        auto scriptPath = buildPath(stagingDir, "apply-once.sh");
        string body = "#!/bin/sh\nPID_TO_WAIT=" ~ pid.to!string ~ "\ni=0\n"
            ~ "while kill -0 \"$PID_TO_WAIT\" 2>/dev/null && [ $i -lt 120 ]; do sleep 0.25; i=$((i + 1)); done\n";
        if (ext == ".appimage" || !ext.length)
        {
            body ~= "chmod +x \"" ~ stagedPath ~ "\" && mv -f \"" ~ stagedPath ~ "\" \"" ~ targetExe ~ "\"\n";
            if (relaunchAfterInstall)
                body ~= "\"" ~ targetExe ~ "\" >/dev/null 2>&1 &\n";
        }
        else
        {
            version (OSX)
                body ~= "open \"" ~ stagedPath ~ "\"\n";
            else
                body ~= "xdg-open \"" ~ stagedPath ~ "\" >/dev/null 2>&1 &\n";
        }
        body ~= "rm -f \"$0\"\n";
        write(scriptPath, body);
        spawnProcess(["/bin/sh", scriptPath], null, Config.detached | Config.suppressConsole);
    }
}

unittest
{
    auto json = `{
      "schema": "devcentr.update-feed/v1",
      "version": "0.2.0",
      "artifacts": [
        {"os":"windows","arch":"x64","kind":"nsis","name":"App-Setup.exe","url":"https://x/s.exe","sha256":"` ~ "a".replicate(64) ~ `"}
      ]
    }`;
    UpdateFeed feed;
    string sumsUrl;
    assert(parseUpdateFeed(json, feed, sumsUrl));
    assert(feed.version_ == "0.2.0");
    UpdateArtifact art;
    assert(selectBestArtifact(feed.artifacts, "windows", "x64", art));
    assert(art.kind == "nsis");
}

private string replicate(string s, size_t n) @safe pure
{
    string r;
    foreach (_; 0 .. n)
        r ~= s;
    return r;
}
