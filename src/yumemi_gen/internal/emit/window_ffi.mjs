// Validates IANA time zone names for `Windowed` (article 82). Returns the canonical name via Node's Intl, or '' for invalid names or fixed offsets (e.g. `+09:00`).
const named = /^[A-Za-z][A-Za-z0-9_+-]*(\/[A-Za-z0-9_+-]+)*$/;

export function zone_read(name) {
  if (!named.test(name)) return "";
  try {
    return new Intl.DateTimeFormat("en-US", { timeZone: name }).resolvedOptions().timeZone;
  } catch {
    return "";
  }
}
