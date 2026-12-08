use std::collections::BTreeMap;

const SECRET_KEYS: &[&str] = &[
    "secret",
    "token",
    "password",
    "passwd",
    "api_key",
    "apikey",
    "api-key",
    "auth",
    "bearer",
    "cookie",
    "session",
    "private_key",
    "private-key",
    "credential",
    "dsn",
    "connection_string",
    "connection-string",
];

pub fn is_secret_key(key: &str) -> bool {
    let lower = key.to_ascii_lowercase();
    SECRET_KEYS.iter().any(|k| lower.contains(k))
}

fn mask_prefix_token(input: &str, prefix: &str, replacement: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    let bytes = input.as_bytes();
    while i < bytes.len() {
        if input[i..].starts_with(prefix) {
            let mut end = i + prefix.len();
            while end < bytes.len()
                && (bytes[end].is_ascii_alphanumeric() || bytes[end] == b'_' || bytes[end] == b'-')
            {
                end += 1;
            }
            if end - (i + prefix.len()) >= 8 {
                out.push_str(replacement);
                i = end;
                continue;
            }
        }
        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn mask_bearer_tokens(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while !rest.is_empty() {
        let lower = rest.to_ascii_lowercase();
        let pos_bearer = lower.find("bearer ");
        let pos_basic = lower.find("basic ");
        let next = match (pos_bearer, pos_basic) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (Some(a), None) => Some(a),
            (None, Some(b)) => Some(b),
            (None, None) => None,
        };
        let Some(idx) = next else {
            out.push_str(rest);
            break;
        };
        out.push_str(&rest[..idx]);
        let after = &rest[idx..];
        let scheme_len = if after.to_ascii_lowercase().starts_with("bearer ") {
            7
        } else {
            6
        };
        out.push_str(&after[..scheme_len]);
        let mut token_end = scheme_len;
        let bytes = after.as_bytes();
        while token_end < bytes.len() && !bytes[token_end].is_ascii_whitespace() {
            token_end += 1;
        }
        if token_end - scheme_len >= 6 {
            out.push_str("[REDACTED]");
        } else {
            out.push_str(&after[scheme_len..token_end]);
        }
        rest = &after[token_end..];
    }
    out
}

fn mask_url_credentials(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(scheme_end) = rest.find("://") {
        let split_at = scheme_end + 3;
        out.push_str(&rest[..split_at]);
        rest = &rest[split_at..];
        let auth_bound = rest.find(['/', ' ', '\t', '\r', '\n']).unwrap_or(rest.len());
        let segment = &rest[..auth_bound];
        if let Some(at) = segment.find('@') {
            if segment[..at].contains(':') {
                out.push_str("[REDACTED]:[REDACTED]");
                out.push_str(&segment[at..]);
                rest = &rest[auth_bound..];
                continue;
            }
        }
        out.push_str(segment);
        rest = &rest[auth_bound..];
    }
    out.push_str(rest);
    out
}

pub fn redact_text(input: &str) -> String {
    let mut s = input.to_string();
    for p in ["ghp_", "gho_", "ghu_", "ghs_", "ghr_"] {
        s = mask_prefix_token(&s, p, "[REDACTED_GH_TOKEN]");
    }
    s = mask_prefix_token(&s, "github_pat_", "[REDACTED_GH_PAT]");
    s = mask_prefix_token(&s, "sk-", "[REDACTED_API_KEY]");
    s = mask_bearer_tokens(&s);
    s = mask_url_credentials(&s);
    s
}

pub fn redact_key_value(key: &str, value: &str) -> String {
    if is_secret_key(key) {
        "[REDACTED]".to_string()
    } else {
        redact_text(value)
    }
}

pub fn redact_map(map: &BTreeMap<String, String>) -> BTreeMap<String, String> {
    map.iter()
        .map(|(k, v)| (k.clone(), redact_key_value(k, v)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_tokens_and_urls() {
        let s = redact_text("Bearer supersecret123 https://u:pw@host.com/a ghp_1234567890abcdef");
        assert!(!s.contains("supersecret123"));
        assert!(!s.contains("pw@host.com"));
        assert!(!s.contains("ghp_1234567890abcdef"));
        assert_eq!(redact_key_value("OPENAI_API_KEY", "abc"), "[REDACTED]");
    }
}
