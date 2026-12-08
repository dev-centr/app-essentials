const SECRET_KEY_RE = /(secret|token|password|passwd|api[_-]?key|auth|bearer|cookie|session|private[_-]?key|credential|dsn|connection[_-]?string)/i;
const TOKEN_PATTERNS = [
    [/\bgh[pousr]_[A-Za-z0-9_]{12,}\b/g, '[REDACTED_GH_TOKEN]'],
    [/\bgithub_pat_[A-Za-z0-9_]{16,}\b/g, '[REDACTED_GH_PAT]'],
    [/\bsk-[A-Za-z0-9_-]{16,}\b/g, '[REDACTED_API_KEY]'],
    [/\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b/gi, '$&'.slice(0, 0) + 'Authorization [REDACTED]'],
    [/([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^:@/\s]+):([^@/\s]+)@/g, '$1[REDACTED]:[REDACTED]@'],
    [/(?:password|token|secret|api[_-]?key)\s*[:=]\s*("[^"]+"|'[^']+'|\S+)/gi, '[REDACTED_KV]'],
];
export function redactText(input) {
    let out = input;
    for (const [pattern, replacement] of TOKEN_PATTERNS) {
        out = out.replace(pattern, replacement);
    }
    // Also normalize Bearer/Basic cleanly if match had prefix
    out = out.replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b/gi, '$1 [REDACTED]');
    return out;
}
export function redactKeyValue(key, value) {
    if (SECRET_KEY_RE.test(key)) {
        return '[REDACTED]';
    }
    return redactText(value);
}
export function redactRecord(record) {
    const out = {};
    for (const [k, v] of Object.entries(record)) {
        out[k] = redactKeyValue(k, v);
    }
    return out;
}
