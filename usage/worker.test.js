import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import worker, { active, count, read } from "./worker.js";

/** D1's calls on a database in memory. */
function database() {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("schema.sql", import.meta.url), "utf8"));
  const prepare = (sql, args = []) => ({
    bind: (...a) => prepare(sql, a),
    run: async () => db.prepare(sql).run(...args),
    first: async (column) => db.prepare(sql).get(...args)?.[column] ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
  });
  return { prepare, batch: (all) => Promise.all(all.map((s) => s.all())), rows: (sql) => db.prepare(sql).all().map((r) => ({ ...r })) };
}
const A = "a".repeat(32), B = "b".repeat(32);

test("takes only the three messages", () => {
  for (const ok of [{ app: "mac", days: 0 }, { app: "ios", days: 30, id: A }, { forget: A }]) assert.deepEqual(read(JSON.stringify(ok)), ok);
  for (const no of ["", "null", "[]", '{"app":"mac"}', '{"app":"linux","days":1}', '{"app":"mac","days":31}', '{"app":"mac","days":1.5}', '{"app":"mac","days":1,"url":"x"}',
    '{"app":"mac","days":1,"id":"me"}', '{"forget":"me"}', `{"forget":["${A}"]}`]) assert.equal(read(no), null, no);
});

test("daily and monthly users are right without knowing who is who", async () => {
  const db = database();
  // Pretend people, each with the days they use Valerie; what's counted must match what a list of names would say.
  let seed = 7;
  const random = () => (seed = (seed * 48271) % 2147483647) / 2147483647;
  const people = Array.from({ length: 40 }, () => { const often = random(); return Array.from({ length: 120 }, (_, i) => 1000 + i).filter(() => random() < often * often); });
  for (const days of people) for (const [i, d] of days.entries()) await count(db, { app: "mac", days: i ? Math.min(d - days[i - 1], 30) : 0 }, d);
  const rows = db.rows("SELECT * FROM counts");
  for (const window of [1, 7, 30]) for (let d = 1000; d < 1120; d++) {
    assert.equal(active(rows, "people", d, window), people.filter((p) => p.some((x) => x > d - window && x <= d)).length, `${window} days up to ${d}`);
  }
});

test("a shared ID makes a Mac and an iPhone one person", async () => {
  const db = database();
  await count(db, { app: "mac", days: 0, id: A }, 100);
  await count(db, { app: "ios", days: 0, id: A }, 100);
  await count(db, { app: "ios", days: 0, id: B }, 100);
  await count(db, { app: "mac", days: 5, id: A }, 105);
  const rows = db.rows("SELECT * FROM counts"), n = (who, d, w) => active(rows, who, d, w);
  assert.deepEqual([n("people", 100, 1), n("mac", 100, 1), n("ios", 100, 1)], [2, 1, 2]);
  assert.deepEqual([n("people", 105, 1), n("people", 105, 30)], [1, 2]);
  assert.deepEqual(db.rows("SELECT * FROM ids ORDER BY id"), [{ id: A, day: 105 }, { id: B, day: 100 }]);
  await count(db, { forget: A }, 106);
  assert.deepEqual(db.rows("SELECT id FROM ids"), [{ id: B }]);
  // Counted again after that by another device that still has the ID: not as somebody new.
  await count(db, { app: "ios", days: 7, id: A }, 107);
  assert.equal(active(db.rows("SELECT * FROM counts"), "people", 107, 30), 2);
});

test("answers", async () => {
  const env = { DB: database(), PAGE_LOGIN: "me:p:w" };
  crypto.subtle.timingSafeEqual ??= (a, b) => Buffer.from(a).equals(Buffer.from(b));
  const ask = (method, body, headers = {}) => worker.fetch(new Request("https://x/", { method, body, headers: { ...(body && { "content-length": String(body.length) }), ...headers } }), env);
  assert.equal((await ask("POST", '{"app":"mac","days":0}')).status, 204);
  assert.equal((await ask("POST", "{}")).status, 400);
  assert.equal((await ask("POST", " ".repeat(300))).status, 413);
  assert.equal((await ask("GET")).status, 401);
  assert.equal((await ask("GET", undefined, { authorization: "Basic " + btoa("me:no") })).status, 401);
  assert.equal((await ask("GET", undefined, { authorization: "Basic " + btoa("x:p:w") })).status, 401);
  const page = await ask("GET", undefined, { authorization: "Basic " + btoa("me:p:w") });
  assert.equal(page.status, 200);
  assert.match(await page.text(), /Monthly users/);
});

test("five wrong logins in 24 hours lock the page", async (t) => {
  t.mock.timers.enable({ apis: ["Date"], now: 1e12 });
  crypto.subtle.timingSafeEqual ??= (a, b) => Buffer.from(a).equals(Buffer.from(b));
  const env = { DB: database(), PAGE_LOGIN: "me:pw" };
  const get = async (login) => (await worker.fetch(new Request("https://x/", { headers: login ? { authorization: "Basic " + btoa(login) } : {} }), env)).status;
  for (let i = 0; i < 9; i++) assert.deepEqual([await get("me:pw"), await get()], [200, 401]);
  assert.deepEqual(await Promise.all([1, 2, 3, 4].map((n) => get("me:" + n))), [401, 401, 401, 401]);
  assert.equal(await get("me:pw"), 200);
  t.mock.timers.tick(3600000);
  assert.deepEqual([await get("me:5"), await get("me:6"), await get("me:pw")], [401, 429, 429]);
  t.mock.timers.tick(23 * 3600000 - 1);
  assert.equal(await get("me:pw"), 429);
  t.mock.timers.tick(1);
  assert.equal(await get("me:pw"), 200);
});
