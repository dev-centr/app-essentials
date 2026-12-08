/// Thread-safe rotating file logger with startup banner and breadcrumb ring buffer.
module app_essentials.logging;

import app_essentials.redaction : redactText;
import core.sync.mutex : Mutex;
import std.datetime.systime : Clock;
import std.file : append, exists, getSize, mkdirRecurse, readText, remove, rename;
import std.path : buildPath;
import std.string : replace, splitLines, toUpper;

enum LogLevel : string
{
    debug_ = "DEBUG",
    info = "INFO",
    warn = "WARN",
    error = "ERROR",
}

final class AppLogger
{
    const string logsDir;
    const string logFilePath;
    private const size_t maxBytes;
    private const size_t maxBackups;
    private const size_t maxBreadcrumbs;
    private Mutex mtx;
    private bool verbose;
    private string[] breadcrumbs;

    this(string appId, string appName, string appVersion, string buildId,
        string triplet, string installChannel, string logsDir,
        size_t maxBytes = 5 * 1024 * 1024, size_t maxBackups = 4,
        size_t maxBreadcrumbs = 40, bool verbose = false) @trusted
    {
        this.logsDir = logsDir;
        this.logFilePath = buildPath(logsDir, appId ~ ".log");
        this.maxBytes = maxBytes;
        this.maxBackups = maxBackups;
        this.maxBreadcrumbs = maxBreadcrumbs;
        this.verbose = verbose;
        this.mtx = new Mutex();
        try
            mkdirRecurse(logsDir);
        catch (Exception)
        {
        }
        auto cleanVer = appVersion.length && appVersion[0] == 'v' ? appVersion[1 .. $] : appVersion;
        auto effBuild = buildId.length ? buildId : cleanVer;
        info("=== " ~ appName ~ " v" ~ cleanVer ~ " (build=" ~ effBuild
            ~ ", target=" ~ triplet ~ ", channel=" ~ installChannel ~ ") ===");
    }

    bool isVerbose() @trusted
    {
        mtx.lock();
        scope (exit)
            mtx.unlock();
        return verbose;
    }

    void setVerbose(bool enabled) @trusted
    {
        {
            mtx.lock();
            scope (exit)
                mtx.unlock();
            verbose = enabled;
        }
        info(enabled ? "Verbose debug logging enabled" : "Verbose debug logging disabled");
    }

    void debug_(string msg) @safe { log(LogLevel.debug_, msg); }
    void info(string msg) @safe { log(LogLevel.info, msg); }
    void warn(string msg) @safe { log(LogLevel.warn, msg); }
    void error(string msg) @safe { log(LogLevel.error, msg); }

    void log(LogLevel level, string msg) @trusted
    {
        mtx.lock();
        scope (exit)
            mtx.unlock();
        if (level == LogLevel.debug_ && !verbose)
            return;

        string stamp;
        try
            stamp = Clock.currTime().toISOExtString();
        catch (Exception)
            stamp = "1970-01-01T00:00:00Z";

        auto safeMsg = redactText(msg).replace("\r\n", " | ").replace("\n", " | ");
        auto line = stamp ~ " [" ~ level ~ "] " ~ safeMsg;
        breadcrumbs ~= line;
        if (breadcrumbs.length > maxBreadcrumbs)
            breadcrumbs = breadcrumbs[$ - maxBreadcrumbs .. $];

        try
        {
            rotateIfNeeded();
            append(logFilePath, line ~ "\n");
        }
        catch (Exception)
        {
        }
    }

    string[] readTail(size_t maxLines = 30) @trusted
    {
        mtx.lock();
        scope (exit)
            mtx.unlock();
        try
        {
            if (exists(logFilePath))
            {
                auto text = readText(logFilePath);
                string[] lines;
                foreach (l; text.splitLines())
                    if (l.length)
                        lines ~= redactText(l);
                if (lines.length > maxLines)
                    return lines[$ - maxLines .. $];
                return lines;
            }
        }
        catch (Exception)
        {
        }
        if (breadcrumbs.length > maxLines)
            return breadcrumbs[$ - maxLines .. $].dup;
        return breadcrumbs.dup;
    }

    private void rotateIfNeeded() @trusted
    {
        if (!exists(logFilePath))
            return;
        if (getSize(logFilePath) < maxBytes)
            return;
        auto oldest = logFilePath ~ "." ~ [cast(char)('0' + maxBackups)];
        if (exists(oldest))
            remove(oldest);
        for (size_t i = maxBackups; i > 1; i--)
        {
            import std.conv : to;
            auto src = logFilePath ~ "." ~ (i - 1).to!string;
            auto dst = logFilePath ~ "." ~ i.to!string;
            if (exists(src))
                rename(src, dst);
        }
        rename(logFilePath, logFilePath ~ ".1");
    }
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    import std.path : buildPath;
    import std.algorithm : canFind;

    auto root = buildPath(tempDir(), "app_essentials_log_test");
    if (exists(root))
        rmdirRecurse(root);
    scope (exit)
        if (exists(root))
            rmdirRecurse(root);

    auto logger = new AppLogger("demo", "Demo App", "0.1.0", "0.1.0", "windows-x64", "direct", root);
    logger.debug_("hidden debug");
    logger.info("token=ghp_1234567890abcdef");
    auto tail = logger.readTail(10);
    assert(tail.length == 2);
    assert(!tail[1].canFind("ghp_1234567890abcdef"));
    logger.setVerbose(true);
    logger.debug_("visible debug");
    assert(logger.readTail(10).length == 4);
}
