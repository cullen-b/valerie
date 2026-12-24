// The counter behind Valerie's usage numbers, which people opt in to. This is all of it.
//
// A device sends one of these, at most once on a day that somebody uses Valerie on it:
//   {"app":"mac","days":3}                  opted in without an ID
//   {"app":"mac","days":3,"id":"<random>"}  opted in with a random ID, which a person's synced devices share
//   {"forget":"<random>"}                   opted out again: forget the ID
// "days" is how many days ago this device last sent it: 0 = never before, 30 = 30 or more.
//
// Kept: totals for each day, and for an ID the last day it was used (schema.sql). This code never reads the sender's
// internet address or any header of a message, and logging is off (wrangler.jsonc).
import { page } from "./page.js";

const MOST = 30;
// Wrong logins on the owner's page in 24 hours, whoever types them, before it stays shut.
const TRIES = 5, DAY = 86400000;
const ID = /^[0-9a-f]{32}$/;
export const today = (ms = Date.now()) => Math.floor(ms / 86400000);

/** The message, or null for anything that isn't exactly one of the three. */
export function read(text) {
  let m;
  try { m = JSON.parse(text); } catch { return null; }
  if (!m || typeof m !== "object" || Array.isArray(m)) return null;
  const keys = Object.keys(m).sort().join();
  if (keys === "forget") return typeof m.forget === "string" && ID.test(m.forget) ? m : null;
  if (keys !== "app,days" && keys !== "app,days,id") return null;
  if ((m.app !== "mac" && m.app !== "ios") || !Number.isInteger(m.days) || m.days < 0 || m.days > MOST) return null;
  if ("id" in m && !(typeof m.id === "string" && ID.test(m.id))) return null;
  return m;
}

export async function count(db, m, day) {
  if (m.forget) return void (await db.prepare("DELETE FROM ids WHERE id = ?").bind(m.forget).run());
  const add = (who, gap) =>
    db.prepare("INSERT INTO counts VALUES (?, ?, ?, 1) ON CONFLICT DO UPDATE SET n = n + 1").bind(day, who, gap);
  const all = [add(m.app, m.days)];
  if (!m.id) all.push(add("people", m.days));
  else {
    const last = await db.prepare("SELECT day FROM ids WHERE id = ?").bind(m.id).first("day");
    // Another device of the same person was counted today: they're one person.
    if (last === null || last < day) all.push(add("people", last === null ? m.days : Math.min(day - last, MOST)));
    all.push(db.prepare("INSERT INTO ids VALUES (?, ?) ON CONFLICT DO UPDATE SET day = excluded.day").bind(m.id, day));
  }
  await db.batch(all);
}

/**
 * How many used Valerie in the `window` days that end on `day`. Each is counted on the first of their days inside the
 * window: that's the one whose gap reaches back past the window's start.
 */
export function active(rows, who, day, window) {
  const start = day - window + 1;
  let n = 0;
  for (const r of rows) if (r.who === who && r.day >= start && r.day <= day && (r.gap === 0 || r.gap > r.day - start)) n += r.n;
  return n;
}

async function same(a, b) {
  const h = (s) => crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  const [x, y] = await Promise.all([h(a), h(b)]);
  return crypto.subtle.timingSafeEqual(x, y);
}

/**
 * "ok", "wrong" or "locked". A try is written down before it's checked, so many at once can't slip past the limit, and a right
 * one is taken out again.
 */
async function signIn(login, env, now) {
  const id = await env.DB.prepare("INSERT INTO tries (at) SELECT ? WHERE (SELECT COUNT(*) FROM tries WHERE at > ?) < ? RETURNING id").bind(now, now - DAY, TRIES).first("id");
  if (id === null) return "locked";
  if (!env.PAGE_LOGIN || !(await same(login, env.PAGE_LOGIN))) return "wrong";
  await env.DB.prepare("DELETE FROM tries WHERE id = ?").bind(id).run();
  return "ok";
}

/** The owner's page with the totals. */
async function show(request, env) {
  const [kind, given] = (request.headers.get("authorization") || "").split(" ");
  let login = "";
  try { login = kind === "Basic" ? atob(given || "") : ""; } catch { /* not base64 */ }
  // PAGE_LOGIN is a secret: "name:password".
  const answer = login ? await signIn(login, env, Date.now()) : "wrong";
  if (answer === "locked") return new Response("Too many wrong logins. Try again within 24 hours.\n", { status: 429, headers: { "cache-control": "no-store" } });
  if (answer !== "ok") {
    return new Response("This is where Valerie counts its usage numbers: https://github.com/cullen-b/valerie/tree/main/usage\n", {
      status: 401, headers: { "www-authenticate": 'Basic realm="Valerie usage numbers"', "cache-control": "no-store" },
    });
  }
  const day = today();
  const [counts, downloads] = await env.DB.batch([
    env.DB.prepare("SELECT * FROM counts WHERE day > ?").bind(day - 120),
    env.DB.prepare("SELECT * FROM downloads WHERE day >= ? ORDER BY day").bind(day - 31),
  ]);
  return new Response(page(counts.results, downloads.results, day, active), {
    headers: {
      "content-type": "text/html; charset=utf-8", "cache-control": "no-store", "x-frame-options": "DENY",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'",
    },
  });
}

/** What GitHub has counted for the Mac app: Valerie.dmg is the website's button; the zip is updates and install.sh. */
async function downloads(env, day) {
  const n = { dmg: 0, zip: 0 };
  for (let p = 1; p <= 20; p++) {
    const r = await fetch(`https://api.github.com/repos/cullen-b/valerie/releases?per_page=100&page=${p}`, { headers: { "user-agent": "valerie-usage" } });
    if (!r.ok) throw new Error(`GitHub said ${r.status}`);
    const list = await r.json();
    for (const a of list.flatMap((x) => x.assets)) {
      if (a.name === "Valerie.dmg") n.dmg += a.download_count;
      if (a.name === "Valerie-macos.zip") n.zip += a.download_count;
    }
    if (list.length < 100) break;
  }
  await env.DB.batch(Object.entries(n).map(([file, k]) =>
    env.DB.prepare("INSERT INTO downloads VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET n = excluded.n").bind(day, file, k)));
}

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== "/") return new Response(null, { status: 404 });
    if (request.method === "GET") return show(request, env);
    if (request.method !== "POST") return new Response(null, { status: 405 });
    if (!(Number(request.headers.get("content-length")) <= 200)) return new Response(null, { status: 413 });
    const m = read(await request.text());
    if (!m) return new Response(null, { status: 400 });
    await count(env.DB, m, today());
    return new Response(null, { status: 204 });
  },

  async scheduled(event, env) {
    const day = today(event.scheduledTime);
    await env.DB.prepare("DELETE FROM ids WHERE day < ?").bind(day - 31).run();
    await env.DB.prepare("DELETE FROM tries WHERE at <= ?").bind(event.scheduledTime - DAY).run();
    await downloads(env, day);
  },
};
