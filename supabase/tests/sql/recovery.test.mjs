// Account recovery: everything moves, nobody else gets in.
import { as, assert, done, fails, ok, q, user } from "./setup.mjs";

const old = await user(), fresh = await user(), kin = await user(), thief = await user();
const car = (await as(old, "insert into vehicles (reg_number, make, model) values ('KA01AB1234','Maruti','Swift') returning id"))[0].id;
const tag = (await as(old, "insert into tags (vehicle_id) values ($1) returning code", [car]))[0].code;
const kinCar = (await as(kin, "insert into vehicles (reg_number, make, model) values ('KA02CD5678','Tata','Nexon') returning id"))[0].id;
await q("insert into vehicle_members values ($1,$2,'Kin'), ($3,$4,'Old')", [car, kin, kinCar, old]);
await as(old, "insert into emergency_contacts (name, phone) values ('Mom','+919999999999')");
await q("insert into alerts (tag_code, vehicle_id, owner, kind, handled_by) values ($1,$2,$3,'blocking',$3)", [tag, car, old]);
await q("insert into blocked_scanners (owner, ip_hash) values ($1,'h')", [old]);
const soc = (await as(old, "select create_society('Lake View', 'A1', $1) id", [car]))[0].id;
await q("insert into society_notices (society_id, author, body) values ($1,$2,'hi')", [soc, old]);
await as(old, "select start_trip($1, 1)", [car]);
await q("insert into push_tokens (token, user_id) values (repeat('x', 30), $1)", [old]);

const code = (await as(old, "select create_recovery_code() c"))[0].c;
ok(/^[A-HJ-NP-Z2-9]{16}$/.test(code), "a 16-character code without look-alikes");
ok((await q("select code_hash from recovery_codes"))[0].code_hash.indexOf(code) < 0, "only a hash is stored");
ok(/permission denied/.test(await fails(() => as(thief, "select * from recovery_codes"))), "the app role cannot read recovery codes");
ok(/permission denied/.test(await fails(() => as(thief, "select _recovery_hash('x')"))), "the hash helper is not callable");
ok(/permission denied/.test(await fails(() => as(thief, "select purge_failures()"))), "the purge is not callable by users");

ok((await as(thief, "select recover_account('WRONGCODEWRONGCD') r"))[0].r === false, "a wrong code is refused");
for (let i = 0; i < 9; i++) await as(thief, "select recover_account('NOPE')");
ok(/too_many_attempts/.test(await fails(() => as(thief, "select recover_account($1)", [code]))), "ten wrong codes lock the account out, even for the right one");
ok(/not signed in/.test(await fails(() => as("", "select recover_account($1)", [code]))), "nobody recovers without a session");

// Reinstalled, and already added the same car again plus another one.
await as(fresh, "insert into vehicles (reg_number, make, model) values ('KA01AB1234','Maruti','Swift'), ('KA03EF9999','Kia','Seltos')");
const typed = code.toLowerCase().replace(/(.{4})/g, "$1-");
ok((await as(fresh, "select recover_account($1) r", [typed]))[0].r === true, "the code works in lower case with dashes");

const cars = await as(fresh, "select id, reg_number, owner from vehicles order by reg_number");
ok(cars.filter((c) => c.reg_number === "KA01AB1234").length === 1 && cars.find((c) => c.reg_number === "KA01AB1234").id === car, "the original car is back, its duplicate gone");
ok(cars.some((c) => c.reg_number === "KA03EF9999"), "a different car added meanwhile is kept");
ok(cars.some((c) => c.id === kinCar), "cars shared with the old account are still shared");
ok((await as(fresh, "select code from tags where vehicle_id = $1", [car]))[0].code === tag, "the printed tag still works");
ok((await as(fresh, "select handled_by from alerts"))[0].handled_by === fresh, "alert history moved");
ok((await as(fresh, "select name from emergency_contacts"))[0].name === "Mom", "emergency contacts moved");
ok((await as(fresh, "select admin from societies"))[0].admin === fresh, "still the society admin");
ok((await as(fresh, "select id from trips")).length === 1, "trips moved");
ok((await as(kin, "select id from vehicles where id = $1", [car])).length === 1, "family keep access");
ok((await q("select 1 from auth.users where id = $1", [old])).length === 0, "the old account is gone");
ok((await q("select 1 from push_tokens")).length === 0, "the old phone stops getting alerts");
ok((await q("select owner from blocked_scanners"))[0].owner === fresh, "blocks moved");

const third = await user();
ok((await as(third, "select recover_account($1) r", [code]))[0].r === true, "the same written-down code works for the next phone too");
const code2 = (await as(third, "select create_recovery_code() c"))[0].c;
ok((await as(fresh, "select 1")).length === 1 && code2 !== code, "a new code can be made");
const fourth = await user();
ok((await as(fourth, "select recover_account($1) r", [code]))[0].r === false, "making a new code retires the old one");

// Every column that points at an account must be handled by recover_account.
const refs = (await q(`select c.conrelid::regclass::text || '.' || a.attname as r from pg_constraint c
  join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
  where c.contype = 'f' and c.confrelid = 'auth.users'::regclass order by 1`)).map((x) => x.r);
const handled = ["alerts.handled_by", "alerts.owner", "blocked_scanners.owner", "emergency_contacts.owner", "invite_failures.user_id",
  "push_tokens.user_id", "recovery_codes.user_id", "recovery_failures.user_id", "societies.admin", "society_members.member",
  "society_notices.author", "tags.owner", "trips.owner", "v2v_sessions.user_id", "vehicle_invites.used_by", "vehicle_members.member", "vehicles.owner"];
assert.deepEqual(refs, handled, "a new table points at accounts: teach recover_account about it");
ok(true, "every table that points at an account is covered");

await q("update recovery_failures set created_at = now() - interval '2 days'");
await q("select purge_failures()");
ok((await q("select 1 from recovery_failures where created_at < now() - interval '1 day'")).length === 0, "old failure rows are purged");
done();
