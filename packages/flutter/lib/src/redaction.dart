final _secretKeyRe = RegExp(
  r'(secret|token|password|passwd|api[_-]?key|auth|bearer|cookie|session|private[_-]?key|credential|dsn|connection[_-]?string)',
  caseSensitive: false,
);

final _ghTokenRe = RegExp(r'\bgh[pousr]_[A-Za-z0-9_]{12,}\b');
final _patRe = RegExp(r'\bgithub_pat_[A-Za-z0-9_]{16,}\b');
final _skRe = RegExp(r'\bsk-[A-Za-z0-9_-]{16,}\b');
final _bearerRe = RegExp(r'\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}\b', caseSensitive: false);
final _urlCredRe = RegExp(r'([a-zA-Z][a-zA-Z0-9+.-]*://)([^:@/\s]+):([^@/\s]+)@');

String redactText(String input) {
  var out = input;
  out = out.replaceAll(_ghTokenRe, '[REDACTED_GH_TOKEN]');
  out = out.replaceAll(_patRe, '[REDACTED_GH_PAT]');
  out = out.replaceAll(_skRe, '[REDACTED_API_KEY]');
  out = out.replaceAllMapped(_bearerRe, (m) => '${m.group(1)} [REDACTED]');
  out = out.replaceAllMapped(_urlCredRe, (m) => '${m.group(1)}[REDACTED]:[REDACTED]@');
  return out;
}

String redactKeyValue(String key, String value) {
  if (_secretKeyRe.hasMatch(key)) {
    return '[REDACTED]';
  }
  return redactText(value);
}
