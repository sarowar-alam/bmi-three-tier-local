// Measurement dates are calendar days: never run them through UTC conversion.
export function todayLocal() {
  const d = new Date();
  const pad = n => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

// Date-only strings (YYYY-MM-DD) become local midnight; full timestamps parse normally.
export function parseDay(raw) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(raw);
  return m ? new Date(+m[1], +m[2] - 1, +m[3]) : new Date(raw);
}
