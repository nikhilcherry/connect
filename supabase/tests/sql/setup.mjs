// Every migration applied to an embedded Postgres (no Docker). The auth and storage schemas are stand-ins with just what the
// migrations use; the full stack is covered by ../e2e.mjs.
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";
import { readdirSync, readFileSync } from "node:fs";
import assert from "node:assert/strict";
export { assert };

export const db = new PGlite({ extensions: { pgcrypto } });
await db.exec(`
  create role anon; create role authenticated; create role service_role bypassrls;
  create schema extensions; create schema auth; create schema storage;
  create table auth.users (id uuid primary key default gen_random_uuid());
  create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
  create function auth.role() returns text language sql stable as $$ select current_user::text $$;
  create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
  create table storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text);
  create function storage.foldername(name text) returns text[] language sql as $$ select string_to_array(name, '/') $$;
  grant usage on schema public, auth, storage to anon, authenticated, service_role;
  create publication supabase_realtime;
  -- Supabase's defaults: new objects are open to the API roles unless a migration revokes them.
  alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
  alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
  alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
`);
const dir = new URL("../../migrations/", import.meta.url);
for (const f of readdirSync(dir).sort()) {
  try { await db.exec(readFileSync(new URL(f, dir), "utf8")); }
  catch (e) { console.error(`migration ${f}: ${e.message}`); process.exit(1); }
}
let n = 0;
export const done = () => console.log(`\n${n} checks passed`);
export const ok = (c, name) => { assert.ok(c, name); n++; console.log("ok   ", name); };
export const q = async (sql, p) => (await db.query(sql, p)).rows;
export const user = async () => (await q("insert into auth.users default values returning id"))[0].id;
/** Runs as a signed-in app user: real grants and RLS. */
export async function as(uid, sql, p) {
  await db.query("select set_config('test.uid', $1, false)", [uid]);
  await db.exec("set role authenticated");
  try { return await q(sql, p); } finally { await db.exec("reset role"); await db.query("select set_config('test.uid', '', false)"); }
}
export const fails = async (f) => { try { await f(); return null; } catch (e) { return e.message; } };

