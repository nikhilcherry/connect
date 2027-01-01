// Vehicle to vehicle: who sees whom, and what they never see.
import { as, done, fails, ok, q, user } from "./setup.mjs";

const mk = async (plate, model) => {
  const u = await user();
  const v = (await as(u, "insert into vehicles (reg_number, make, model, colour, nickname) values ($1,'Tata',$2,'White','Secret name') returning id", [plate, model]))[0].id;
  return { u, v };
};
const start = async (d, onward = true) => (await as(d.u, "select v2v_start($1, $2) c", [d.v, onward]))[0].c;
const join = async (d, c) => (await as(d.u, "select v2v_join($1) s", [c]))[0].s;
const tick = async (d, o = {}) => (await as(d.u, "select v2v_tick($1,$2,5,$3,90,$4,$5) t",
  [o.lat ?? 12.97, o.lng ?? 77.59, o.speed ?? 10, o.braking ?? false, o.hazard ?? null]))[0].t;

const A = await mk("KA01AA1111", "Nexon"), B = await mk("KA02BB2222", "Punch"), C = await mk("KA03CC3333", "Harrier"), X = await mk("KA04XX4444", "Tiago");
ok((await tick(A)) === null, "no drive, no data");
ok(/not found/.test(await fails(() => as(A.u, "select v2v_start($1)", [B.v]))), "you can't drive someone else's car");
const ca = await start(A), cb = await start(B); await start(C); await start(X);
ok(/^[A-Z2-9]{8}$/.test(ca), "a code for the QR");
ok((await join(B, ca.toLowerCase())) !== null, "B scans A");
ok((await join(C, cb)) !== null, "C scans B");
ok((await join(X, "ZZZZZZZZ")) === null && (await join(A, ca)) === null, "a wrong code, or your own, connects nothing");

await tick(A); await tick(B, { braking: true }); await tick(C, { hazard: "breakdown", lat: 12.98 });
const a = await tick(A);
ok(a.length === 2 && a[0].via === null && a[0].car === "White Tata Punch" && a[0].braking === true, "A sees B braking");
ok(a[1].via === a[0].id && a[1].car === "White Tata Harrier" && a[1].hazard === "breakdown" && a[1].lat === 12.98, "B passes C's breakdown on to A");
const raw = JSON.stringify(a);
ok(!/KA0\d|Secret/.test(raw) && ![A, B, C].some((d) => raw.includes(d.u) || raw.includes(d.v)), "no plate, nickname or account id is ever sent");
ok((await tick(X)).length === 0, "an unconnected car sees nobody");
ok((await tick(B)).length === 2 && (await tick(B)).every((c) => c.via === null), "the middle car sees both directly");

await as(C.u, "select v2v_start($1, false)", [C.v]);
ok((await tick(A)).length === 1 && (await tick(B)).length === 2, "C can keep itself to its own connections");
ok((await tick(B)).length === 2, "changing that keeps the links");

await q("update v2v_sessions set updated_at = now() - interval '40 seconds' where user_id = $1", [B.u]);
const stale = (await tick(A))[0];
ok(stale.lat === null && stale.age_ms === null && stale.braking === false, "an old position is withheld, not shown as current");

await q("update v2v_sessions set code_until = now() - interval '1 second' where user_id = $1", [A.u]);
ok((await join(X, ca)) === null, "the code expires");
await as(A.u, "select v2v_unlink($1)", [stale.id]);
ok((await tick(A)).length === 0, "either side can disconnect");
for (let i = 0; i < 10; i++) try { await join(X, "NOPE"); } catch { /* locked out */ }
ok(/too_many_attempts/.test(await fails(() => join(X, cb))), "guessing codes locks out");
ok(/permission denied/.test(await fails(() => as(X.u, "select * from v2v_sessions"))) && /permission denied/.test(await fails(() => as(X.u, "select _v2v_neighbours($1)", [B.u]))), "positions can't be read around the functions");
ok(/violates check/.test(await fails(() => tick(A, { hazard: "ufo" }))), "only known hazards");

await as(B.u, "select v2v_stop()");
ok((await q("select 1 from v2v_sessions where user_id = $1", [B.u])).length === 0 && (await tick(C)).length === 0, "ending a drive erases its position and links");
await q("update v2v_sessions set ends_at = now() - interval '1 second'"); await q("select purge_failures()");
ok((await q("select 1 from v2v_sessions")).length === 0, "forgotten drives are swept");
done();
