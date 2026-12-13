// Shared helpers: API calls, toasts, character counting, time formatting.
const csrf = document.querySelector('meta[name="csrf-token"]')?.content;
export const TZ = window.CADENCE?.timezone || "UTC";
export const LIMIT = 280;

export async function api(path, { method = "GET", body, signal } = {}) {
  const opts = { method, signal, headers: { "X-CSRF-Token": csrf, Accept: "application/json" } };
  if (body instanceof FormData) opts.body = body;
  else if (body !== undefined) {
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  const res = await fetch(path, opts);
  let data = {};
  try { data = await res.json(); } catch { /* empty body */ }
  if (!res.ok) {
    const err = new Error(data.error || "Something went wrong. Try again.");
    err.status = res.status;
    err.data = data;
    throw err;
  }
  return data;
}

export function toast(message, kind = "ok") {
  const box = document.getElementById("toasts");
  if (!box) return;
  const el = document.createElement("div");
  el.className = `toast toast-${kind}`;
  el.textContent = message;
  if (kind === "error") el.setAttribute("role", "alert");
  box.appendChild(el);
  setTimeout(() => el.classList.add("out"), 4500);
  setTimeout(() => el.remove(), 5000);
}

// --- Weighted length (X counting) ---------------------------------------
// The official twitter-text library; a close local fallback until it loads.
let twttr = null;
export const counterReady = import("https://cdn.jsdelivr.net/npm/twitter-text@3.1.0/+esm")
  .then((m) => { twttr = m.default?.parseTweet ? m.default : m; })
  .catch(() => {});

const URL_RE = /https?:\/\/\S+|(?<![@\w.-])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:com|net|org|io|co|ai|app|dev|me|info|biz|us|uk|ca|de|fr|jp|in|au|xyz|gg|tv|ly|so|to|sh)\b(?:\/\S*)?/gi;
const EMOJI_RE = /\p{Extended_Pictographic}|\p{Regional_Indicator}/u;
const LIGHT = [[0, 4351], [8192, 8205], [8208, 8223], [8242, 8247]];

function fallbackLength(text) {
  let n = 0;
  const rest = text.normalize("NFC").replace(URL_RE, (u) => { n += 23; return (u.match(/[.,!?;:)]+$/) || [""])[0]; });
  const seg = new Intl.Segmenter(undefined, { granularity: "grapheme" });
  for (const { segment } of seg.segment(rest)) {
    if (EMOJI_RE.test(segment)) { n += 2; continue; }
    for (const ch of segment) {
      const cp = ch.codePointAt(0);
      n += LIGHT.some(([a, b]) => cp >= a && cp <= b) ? 1 : 2;
    }
  }
  return n;
}

export function weightedLength(text) {
  if (twttr) return twttr.parseTweet(text).weightedLength;
  return fallbackLength(text);
}

// Updates a counter ring: amber from 260, red above 280.
export function paintRing(ring, length) {
  const fg = ring.querySelector(".ring-fg");
  const num = ring.querySelector(".ring-num");
  const c = 2 * Math.PI * 15;
  const pct = Math.min(length / LIMIT, 1);
  fg.style.strokeDasharray = `${c}`;
  fg.style.strokeDashoffset = `${c * (1 - pct)}`;
  ring.classList.toggle("amber", length >= 260 && length <= LIMIT);
  ring.classList.toggle("red", length > LIMIT);
  const left = LIMIT - length;
  num.textContent = left <= 20 ? String(left) : "";
  ring.setAttribute("aria-label", `${length} of ${LIMIT} characters`);
}

// --- Time in the user's time zone --------------------------------------

function parts(date) {
  const f = new Intl.DateTimeFormat("en-CA", {
    timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  });
  return Object.fromEntries(f.formatToParts(date).map((p) => [p.type, p.value]));
}

// "YYYY-MM-DDTHH:MM" wall-clock time in the user's zone (for datetime-local).
export function wallClock(date) {
  const p = parts(date);
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}`;
}

export function formatLocal(iso) {
  return new Intl.DateTimeFormat(undefined, {
    timeZone: TZ, weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit",
  }).format(new Date(iso));
}

export function relative(iso) {
  const diff = (new Date(iso) - Date.now()) / 1000;
  const abs = Math.abs(diff);
  const fmt = new Intl.RelativeTimeFormat(undefined, { numeric: "auto", style: "short" });
  if (abs < 60) return diff >= 0 ? "in under a minute" : "just now";
  if (abs < 3600) return fmt.format(Math.round(diff / 60), "minute");
  if (abs < 86400) return fmt.format(Math.round(diff / 3600), "hour");
  return fmt.format(Math.round(diff / 86400), "day");
}
