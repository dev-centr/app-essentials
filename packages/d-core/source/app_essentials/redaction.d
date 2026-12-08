/// Secret redaction utilities for diagnostics, logs, and debug dumps.
module app_essentials.redaction;

import std.algorithm : any, canFind;
import std.ascii : toLower;
import std.regex : ctRegex, replaceAll;
import std.string : strip;

private enum secretKeyTokens = [
    "secret", "token", "password", "passwd", "api_key", "apikey",
    "api-key", "auth", "bearer", "cookie", "session", "private_key",
    "private-key", "credential", "dsn", "connection_string", "connection-string",
];

/// Return true if `key` names a secret-bearing field that must be redacted.
bool isSecretKey(string key) @safe
{
    if (!key.length)
        return false;
    string lower;
    foreach (c; key)
        lower ~= cast(char) toLower(c);
    return secretKeyTokens.any!(tok => lower.canFind(tok));
}

/// Redact bearer tokens, GitHub/API tokens, URL credentials, and key=value secrets.
string redactText(string input) @safe
{
    if (!input.length)
        return input;
    auto reGh = ctRegex!(`\bgh[pousr]_[A-Za-z0-9_]{12,}\b`);
    auto rePat = ctRegex!(`\bgithub_pat_[A-Za-z0-9_]{16,}\b`);
    auto reSk = ctRegex!(`\bsk-[A-Za-z0-9_-]{16,}\b`);
    auto reBearer = ctRegex!(`\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b`, "i");
    auto reUrlCred = ctRegex!(`([a-zA-Z][a-zA-Z0-9+.-]*://)([^:@/\s]+):([^@/\s]+)@`);
    auto reKv = ctRegex!(`(?:password|token|secret|api[_-]?key)\s*[:=]\s*("[^"]+"|'[^']+'|\S+)`, "i");

    string outStr = input.replaceAll(reGh, "[REDACTED_GH_TOKEN]");
    outStr = outStr.replaceAll(rePat, "[REDACTED_GH_PAT]");
    outStr = outStr.replaceAll(reSk, "[REDACTED_API_KEY]");
    outStr = outStr.replaceAll(reBearer, "$1 [REDACTED]");
    outStr = outStr.replaceAll(reUrlCred, "$1[REDACTED]:[REDACTED]@");
    outStr = outStr.replaceAll(reKv, "[REDACTED_KV]");
    return outStr;
}

/// Redact a single key/value diagnostic pair.
string redactKeyValue(string key, string value) @safe
{
    if (isSecretKey(key))
        return "[REDACTED]";
    return redactText(value);
}

unittest
{
    auto clean = redactText("Bearer mysecretjwt123456 https://alice:pass@host/path ghp_1234567890abcdef");
    assert(!clean.canFind("mysecretjwt123456"));
    assert(!clean.canFind("pass@host"));
    assert(!clean.canFind("ghp_1234567890abcdef"));
    assert(redactKeyValue("GITHUB_TOKEN", "secret") == "[REDACTED]");
    assert(redactKeyValue("Channel", "direct") == "direct");
}
