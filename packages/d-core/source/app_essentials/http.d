/// Silent HTTPS client (WinHTTP on Windows, headless curl fallback on POSIX) without external DLLs.
module app_essentials.http;

import std.conv : to;
import std.file : exists, mkdirRecurse, remove, rename, write;
import std.path : dirName;
import std.string : indexOf, startsWith;

struct HttpResponse
{
    int statusCode;
    string bodyText;
    string errorMessage;

    bool ok() const @safe @nogc pure nothrow
    {
        return statusCode >= 200 && statusCode < 300;
    }
}

private struct ParsedUrl
{
    bool https;
    string host;
    ushort port;
    string pathAndQuery;
    bool valid;
}

private ParsedUrl parseHttpUrl(string url) @safe pure
{
    ParsedUrl res;
    if (url.startsWith("https://"))
    {
        res.https = true;
        url = url[8 .. $];
        res.port = 443;
    }
    else if (url.startsWith("http://"))
    {
        res.https = false;
        url = url[7 .. $];
        res.port = 80;
    }
    else
        return res;

    auto slash = url.indexOf('/');
    string hostPort = slash >= 0 ? url[0 .. slash] : url;
    res.pathAndQuery = slash >= 0 ? url[slash .. $] : "/";
    auto colon = hostPort.indexOf(':');
    if (colon >= 0)
    {
        res.host = hostPort[0 .. colon];
        try
            res.port = hostPort[colon + 1 .. $].to!ushort;
        catch (Exception)
            return ParsedUrl.init;
    }
    else
        res.host = hostPort;
    res.valid = res.host.length > 0;
    return res;
}

version (Windows)
{
    import core.sys.windows.windows;
    import std.utf : toUTF16z;

    private extern (Windows) nothrow @nogc
    {
        alias HINTERNET = void*;
        enum DWORD WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = 0;
        enum DWORD WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY = 4;
        enum DWORD WINHTTP_FLAG_SECURE = 0x00800000;
        enum DWORD WINHTTP_QUERY_STATUS_CODE = 19;
        enum DWORD WINHTTP_QUERY_FLAG_NUMBER = 0x20000000;
        enum DWORD WINHTTP_OPTION_REDIRECT_POLICY = 88;
        enum DWORD WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS = 2;

        HINTERNET WinHttpOpen(const(wchar)* pwszAgent, DWORD dwAccessType,
            const(wchar)* pwszProxy, const(wchar)* pwszProxyBypass, DWORD dwFlags);
        HINTERNET WinHttpConnect(HINTERNET hSession, const(wchar)* pswzServerName,
            ushort nServerPort, DWORD dwReserved);
        HINTERNET WinHttpOpenRequest(HINTERNET hConnect, const(wchar)* pwszVerb,
            const(wchar)* pwszObjectName, const(wchar)* pwszVersion,
            const(wchar)* pwszReferrer, const(wchar)** ppwszAcceptTypes, DWORD dwFlags);
        BOOL WinHttpSetOption(HINTERNET hInternet, DWORD dwOption, void* lpBuffer, DWORD dwBufferLength);
        BOOL WinHttpSendRequest(HINTERNET hRequest, const(wchar)* pwszHeaders, DWORD dwHeadersLength,
            void* lpOptional, DWORD dwOptionalLength, DWORD dwTotalLength, usize dwContext);
        BOOL WinHttpReceiveResponse(HINTERNET hRequest, void* lpReserved);
        BOOL WinHttpQueryHeaders(HINTERNET hRequest, DWORD dwInfoLevel, const(wchar)* pwszName,
            void* lpBuffer, DWORD* lpdwBufferLength, DWORD* lpdwIndex);
        BOOL WinHttpQueryDataAvailable(HINTERNET hRequest, DWORD* lpdwNumberOfBytesAvailable);
        BOOL WinHttpReadData(HINTERNET hRequest, void* lpBuffer, DWORD dwNumberOfBytesToRead,
            DWORD* lpdwNumberOfBytesRead);
        BOOL WinHttpCloseHandle(HINTERNET hInternet);
    }

    private alias usize = size_t;

    private HttpResponse winHttpFetch(string url, string saveToFile = null) @trusted
    {
        auto parsed = parseHttpUrl(url);
        if (!parsed.valid)
            return HttpResponse(0, "", "Invalid URL: " ~ url);

        auto session = WinHttpOpen("devcentr-app-essentials/0.1.0"w.ptr,
            WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0);
        if (session is null)
            session = WinHttpOpen("devcentr-app-essentials/0.1.0"w.ptr,
                WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0);
        if (session is null)
            return HttpResponse(0, "", "WinHttpOpen failed");
        scope (exit)
            WinHttpCloseHandle(session);

        auto conn = WinHttpConnect(session, parsed.host.toUTF16z, parsed.port, 0);
        if (conn is null)
            return HttpResponse(0, "", "WinHttpConnect failed");
        scope (exit)
            WinHttpCloseHandle(conn);

        auto reqFlags = parsed.https ? WINHTTP_FLAG_SECURE : 0;
        auto req = WinHttpOpenRequest(conn, "GET"w.ptr, parsed.pathAndQuery.toUTF16z,
            null, null, null, reqFlags);
        if (req is null)
            return HttpResponse(0, "", "WinHttpOpenRequest failed");
        scope (exit)
            WinHttpCloseHandle(req);

        DWORD redirPolicy = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
        WinHttpSetOption(req, WINHTTP_OPTION_REDIRECT_POLICY, &redirPolicy, DWORD.sizeof);

        auto headers = "Accept: application/json\r\n"w;
        if (!WinHttpSendRequest(req, headers.ptr, cast(DWORD) headers.length, null, 0, 0, 0)
            || !WinHttpReceiveResponse(req, null))
            return HttpResponse(0, "", "WinHTTP request failed");

        DWORD statusCode = 0;
        DWORD statusSize = DWORD.sizeof;
        WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            null, &statusCode, &statusSize, null);

        import std.stdio : File;
        File outFile;
        string partPath;
        bool writingFile = saveToFile.length > 0 && statusCode >= 200 && statusCode < 300;
        if (writingFile)
        {
            mkdirRecurse(dirName(saveToFile));
            partPath = saveToFile ~ ".part";
            outFile = File(partPath, "wb");
        }

        ubyte[] memBuf;
        ubyte[16384] chunk;
        while (true)
        {
            DWORD avail = 0;
            if (!WinHttpQueryDataAvailable(req, &avail) || avail == 0)
                break;
            DWORD want = avail > chunk.length ? cast(DWORD) chunk.length : avail;
            DWORD read = 0;
            if (!WinHttpReadData(req, chunk.ptr, want, &read) || read == 0)
                break;
            if (writingFile)
                outFile.rawWrite(chunk[0 .. read]);
            else
                memBuf ~= chunk[0 .. read];
        }

        if (writingFile)
        {
            outFile.close();
            if (exists(saveToFile))
                remove(saveToFile);
            rename(partPath, saveToFile);
            return HttpResponse(cast(int) statusCode, "", "");
        }
        return HttpResponse(cast(int) statusCode, cast(string) memBuf, "");
    }
}

HttpResponse httpGetText(string url) @trusted
{
    version (Windows)
    {
        return winHttpFetch(url, null);
    }
    else
    {
        import std.process : Config, execute;
        try
        {
            auto res = execute(["curl", "-fsSL", "--max-time", "12", "-H", "Accept: application/json", url],
                null, Config.suppressConsole);
            if (res.status == 0)
                return HttpResponse(200, res.output, "");
            return HttpResponse(0, "", res.output);
        }
        catch (Exception e)
        {
            return HttpResponse(0, "", e.msg);
        }
    }
}

HttpResponse httpDownloadFile(string url, string destinationPath) @trusted
{
    version (Windows)
    {
        return winHttpFetch(url, destinationPath);
    }
    else
    {
        import std.process : Config, execute;
        mkdirRecurse(dirName(destinationPath));
        auto part = destinationPath ~ ".part";
        try
        {
            auto res = execute(["curl", "-fsSL", "--max-time", "120", "-o", part, url],
                null, Config.suppressConsole);
            if (res.status == 0)
            {
                if (exists(destinationPath))
                    remove(destinationPath);
                rename(part, destinationPath);
                return HttpResponse(200, "", "");
            }
            if (exists(part))
                remove(part);
            return HttpResponse(0, "", res.output);
        }
        catch (Exception e)
        {
            if (exists(part))
                remove(part);
            return HttpResponse(0, "", e.msg);
        }
    }
}
