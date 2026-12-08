/// Seamless daemon drain and self-update handoff helpers (aligned with dropin / rundock patterns).
module app_essentials.handoff;

import app_essentials.updater : verifyFileSha256;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, remove, rename, write;
import std.path : buildPath, dirName;
import std.process : Config, thisProcessID;

struct DaemonHandoffState
{
    uint previousPid;
    string binaryPath;
    string expectedSha256;
    string reason = "self-update";
}

/// Write a transient handoff marker before the resident daemon exits to allow replacement.
void writeHandoffCheckpoint(string stateDir, string daemonId, in DaemonHandoffState state) @safe
{
    mkdirRecurse(stateDir);
    auto marker = buildPath(stateDir, daemonId ~ ".handoff");
    auto body = state.previousPid.to!string ~ "\n"
        ~ state.binaryPath ~ "\n"
        ~ state.expectedSha256 ~ "\n"
        ~ state.reason ~ "\n";
    write(marker, body);
}

/// Read and remove any pending handoff checkpoint written before replacement.
bool consumeHandoffCheckpoint(string stateDir, string daemonId, out DaemonHandoffState state) @safe
{
    import std.string : splitLines;

    auto marker = buildPath(stateDir, daemonId ~ ".handoff");
    if (!exists(marker))
        return false;
    try
    {
        auto lines = readText(marker).splitLines();
        remove(marker);
        if (lines.length >= 2)
        {
            state.previousPid = lines[0].to!uint;
            state.binaryPath = lines[1];
            state.expectedSha256 = lines.length >= 3 ? lines[2] : "";
            state.reason = lines.length >= 4 ? lines[3] : "self-update";
            return true;
        }
    }
    catch (Exception)
    {
    }
    return false;
}

/// Stage a verified replacement binary and spawn a hidden one-shot handoff waiter to swap + relaunch.
bool scheduleSeamlessBinaryHandoff(string stagedNewExe, string targetExe,
    string expectedSha256, string[] relaunchArgs = null, string stateDir = null) @trusted
{
    if (!verifyFileSha256(stagedNewExe, expectedSha256))
        return false;

    auto dir = stateDir.length ? stateDir : dirName(stagedNewExe);
    mkdirRecurse(dir);
    auto pid = thisProcessID();

    version (Windows)
    {
        import core.sys.windows.windows;
        import std.array : replace;
        import std.utf : toUTF16z;

        static string q(string s) => "'" ~ s.replace("'", "''") ~ "'";
        auto psPath = buildPath(dir, "handoff-swap.ps1");
        string argsExpr;
        foreach (i, a; relaunchArgs)
        {
            if (i) argsExpr ~= ", ";
            argsExpr ~= q(a);
        }
        string script = "$ErrorActionPreference = 'Stop'\n"
            ~ "for ($i = 0; $i -lt 120; $i++) { if (-not (Get-Process -Id " ~ pid.to!string
            ~ " -ErrorAction SilentlyContinue)) { break }; Start-Sleep -Milliseconds 150 }\n"
            ~ "Copy-Item -LiteralPath " ~ q(stagedNewExe) ~ " -Destination " ~ q(targetExe) ~ " -Force\n"
            ~ (argsExpr.length
                ? ("Start-Process -FilePath " ~ q(targetExe) ~ " -ArgumentList @(" ~ argsExpr ~ ") -WindowStyle Hidden\n")
                : ("Start-Process -FilePath " ~ q(targetExe) ~ " -WindowStyle Hidden\n"))
            ~ "Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n";
        write(psPath, script);

        auto cmdLine = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" ~ psPath ~ "\"";
        auto mutCmd = (cmdLine ~ "\0").toUTF16z;
        STARTUPINFOW si;
        si.cb = STARTUPINFOW.sizeof;
        PROCESS_INFORMATION pi;
        enum DWORD CREATE_NO_WINDOW = 0x08000000;
        enum DWORD CREATE_NEW_PROCESS_GROUP = 0x00000200;
        if (CreateProcessW(null, cast(wchar*) mutCmd, null, null, FALSE,
                CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP, null, null, &si, &pi))
        {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            return true;
        }
        return false;
    }
    else
    {
        import std.process : spawnProcess;
        auto shPath = buildPath(dir, "handoff-swap.sh");
        string quotedArgs;
        foreach (a; relaunchArgs)
            quotedArgs ~= " \"" ~ a ~ "\"";
        string script = "#!/bin/sh\ni=0\nwhile kill -0 " ~ pid.to!string
            ~ " 2>/dev/null && [ $i -lt 120 ]; do sleep 0.15; i=$((i + 1)); done\n"
            ~ "chmod +x \"" ~ stagedNewExe ~ "\" && mv -f \"" ~ stagedNewExe ~ "\" \"" ~ targetExe ~ "\"\n"
            ~ "\"" ~ targetExe ~ "\"" ~ quotedArgs ~ " >/dev/null 2>&1 &\n"
            ~ "rm -f \"$0\"\n";
        write(shPath, script);
        spawnProcess(["/bin/sh", shPath], null, Config.detached | Config.suppressConsole);
        return true;
    }
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    auto dir = buildPath(tempDir(), "app_essentials_handoff_test");
    if (exists(dir))
        rmdirRecurse(dir);
    scope (exit)
        if (exists(dir))
            rmdirRecurse(dir);

    writeHandoffCheckpoint(dir, "hived", DaemonHandoffState(4242, "/tmp/hived", "abc", "upgrade"));
    DaemonHandoffState readBack;
    assert(consumeHandoffCheckpoint(dir, "hived", readBack));
    assert(readBack.previousPid == 4242);
    assert(readBack.binaryPath == "/tmp/hived");
    assert(!consumeHandoffCheckpoint(dir, "hived", readBack));
}
