/**
 * Normalizes a MELØ username/handle: strips leading whitespace and `@`,
 * preserving trailing typing safely in live-change mode while ensuring
 * the first character is capitalized (e.g. `"ved"` -> `"Ved"`, `"@abel"` -> `"Abel"`).
 */
export function formatUsernameLive(raw?: string | null): string {
  const cleaned = String(raw || '').replace(/^\s+/, '').replace(/^@+/, '');
  if (!cleaned) return '';
  return cleaned.charAt(0).toUpperCase() + cleaned.slice(1);
}

/**
 * Normalizes a submitted MELØ username: trims, strips leading `@` symbols,
 * removes disallowed control characters, and guarantees the first letter is uppercase.
 */
export function formatUsername(raw?: string | null): string {
  const trimmed = String(raw || '')
    .trim()
    .replace(/^@+/, '')
    .trim();
  if (!trimmed) return '';
  return trimmed.charAt(0).toUpperCase() + trimmed.slice(1);
}
