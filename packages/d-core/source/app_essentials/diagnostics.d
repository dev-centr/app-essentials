/// Redacted debug report generation, dump export, clipboard copy, and external path openers.
module app_essentials.diagnostics;

import app_essentials.redaction : redactKeyValue, redactText;
import std.array : appender;
import std.datetime.systime : Clock;
import std.file : mkdirRecurse, write;
import std.path : buildPath, dirName;
import std.process : Config, pipeProcess, ProcessPipes, Redirect, spawnProcess;
import std.string : replace;

struct DebugContext
{
    string appId;
    string appName;
    string appVersion;
    string buildId;
    string commitSha;
    string triplet;
    string toolkit;
    string installChannel;
    string updatePolicy;
    string executablePath;
    string configDir;
    string dataDir;
    string logsDir;
    string logFilePath;
    string daemonStatus = "standalone";
    string[string] extraFields;
    string[] recentLogTail;
}

string osSummary() @safe
{
    version (Windows)
    {
        version (X86_64)
            return "Windows (x64)";
        else version (AArch64)
            return "Windows (arm64)";
        else
            return "Windows";
    }
    else version (OSX)
    {
        version (AArch64)
            return "macOS (arm64)";
        else
            return "macOS (x64)";
    }
    else
    {
        return "Linux";
    }
}

string formatDebugReportMarkdown(in DebugContext ctx) @safe
{
    auto cleanVer = ctx.appVersion.length && ctx.appVersion[0] == 'v'
        ? ctx.appVersion[1 .. $] : ctx.appVersion;
    auto app = appender!string();
    app ~= "# " ~ ctx.appName ~ " Diagnostics\n\n";
    app ~= "- **App**: " ~ ctx.appName ~ " (`" ~ ctx.appId ~ "`)\n";
    app ~= "- **Version**: v" ~ cleanVer ~ " (`" ~ (ctx.buildId.length ? ctx.buildId : cleanVer) ~ "`)\n";
    if (ctx.commitSha.length)
        app ~= "- **Commit**: `" ~ ctx.commitSha ~ "`\n";
    app ~= "- **Platform**: " ~ osSummary() ~ " / `" ~ ctx.triplet ~ "`\n";
    app ~= "- **Toolkit**: " ~ ctx.toolkit ~ "\n";
    app ~= "- **Install Channel**: `" ~ ctx.installChannel ~ "` (policy: `" ~ ctx.updatePolicy ~ "`)\n";
    app ~= "- **Executable**: `" ~ redactText(ctx.executablePath) ~ "`\n";
    app ~= "- **Config Dir**: `" ~ redactText(ctx.configDir) ~ "`\n";
    app ~= "- **Data Dir**: `" ~ redactText(ctx.dataDir) ~ "`\n";
    app ~= "- **Log File**: `" ~ redactText(ctx.logFilePath) ~ "`\n";
    app ~= "- **Companion Daemon**: " ~ redactText(ctx.daemonStatus) ~ "\n";

    foreach (k, v; ctx.extraFields)
        app ~= "- **" ~ k ~ "**: " ~ redactKeyValue(k, v) ~ "\n";

    if (ctx.recentLogTail.length)
    {
        app ~= "\n## Recent Log Tail\n\n```text\n";
        foreach (line; ctx.recentLogTail)
            app ~= redactText(line) ~ "\n";
        app ~= "```\n";
    }
    return app.data;
}

string exportDebugDump(string logsDir, string appId, string reportMarkdown, string destinationPath = null) @safe
{
    string stamp;
    try
        stamp = Clock.currTime().toISOString().replace(":", "-").replace(".", "-");
    catch (Exception)
        stamp = "dump";

    auto target = destinationPath.length
        ? destinationPath
        : buildPath(logsDir, "dumps", appId ~ "-debug-" ~ stamp ~ ".txt");
    mkdirRecurse(dirName(target));
    write(target, redactText(reportMarkdown));
    return target;
}

bool copyTextToClipboard(string utf8) @trusted
{
    version (Windows)
    {
        import core.sys.windows.windows;
        import std.utf : toUTF16z;

        if (!OpenClipboard(null))
            return false;
        scope (exit)
            CloseClipboard();
        EmptyClipboard();
        auto w = utf8.toUTF16z;
        size_t n = 0;
        while (w[n] != 0)
            n++;
        auto h = GlobalAlloc(GMEM_MOVEABLE, (n + 1) * wchar.sizeof);
        if (h is null)
            return false;
        auto p = cast(wchar*) GlobalLock(h);
        if (p is null)
        {
            GlobalFree(h);
            return false;
        }
        p[0 .. n + 1] = w[0 .. n + 1];
        GlobalUnlock(h);
        if (SetClipboardData(CF_UNICODETEXT, h) is null)
        {
            GlobalFree(h);
            return false;
        }
        return true;
    }
    else
    {
        version (OSX)
            auto candidates = [["pbcopy"]];
        else
            auto candidates = [["wl-copy"], ["xclip", "-selection", "clipboard"], ["xsel", "--clipboard", "--input"]];

        foreach (cmd; candidates)
        {
            try
            {
                auto p = pipeProcess(cmd, Redirect.stdin | Redirect.stdout | Redirect.stderr,
                    null, Config.suppressConsole);
                p.stdin.rawWrite(utf8);
                p.stdin.close();
                if (wait(p.pid) == 0)
                    return true;
            }
            catch (Exception)
            {
            }
        }
        return false;
    }
}

private int wait(T)(T pid)
{
    import std.process : wait;
    return wait(pid);
}

bool openPathExternal(string targetPath) @trusted
{
    if (!targetPath.length)
        return false;
    version (Windows)
    {
        import core.sys.windows.windows;
        import std.utf : toUTF16z;

        auto res = cast(ptrdiff_t) ShellExecuteW(null, "open"w.ptr, targetPath.toUTF16z, null, null, SW_SHOWNORMAL);
        return res > 32;
    }
    else version (OSX)
    {
        try
        {
            spawnProcess(["open", targetPath], null, Config.detached | Config.suppressConsole);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
    else
    {
        try
        {
            spawnProcess(["xdg-open", targetPath], null, Config.detached | Config.suppressConsole);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

unittest
{
    DebugContext ctx;
    ctx.appId = "demo";
    ctx.appName = "Demo";
    ctx.appVersion = "0.1.0";
    ctx.buildId = "0.1.0+abc";
    ctx.triplet = "windows-x64";
    ctx.toolkit = "dui";
    ctx.installChannel = "direct";
    ctx.updatePolicy = "auto";
    ctx.executablePath = `C:\Program Files\Demo\Demo.exe`;
    ctx.configDir = `C:\Users\x\AppData\Roaming\Demo`;
    ctx.dataDir = `C:\Users\x\AppData\Local\Demo`;
    ctx.logsDir = `C:\Users\x\AppData\Local\Demo\logs`;
    ctx.logFilePath = `C:\Users\x\AppData\Local\Demo\logs\demo.log`;
    ctx.extraFields["SECRET_KEY"] = "ghp_1234567890abcdef";
    auto md = formatDebugReportMarkdown(ctx);
    import std.algorithm : canFind;
    assert(md.canFind("**SECRET_KEY**: [REDACTED]"));
    assert(!md.canFind("ghp_1234567890abcdef"));
}
