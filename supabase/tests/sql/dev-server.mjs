// A tiny stand-in for Supabase over the embedded Postgres: enough of the REST API for the
// app's main flows, with the real migrations, grants and row security. For trying the app on
// an emulator without Docker. Never for real data: tokens are not verified.
//   node dev-server.mjs     then build with --dart-define=SUPABASE_URL=http://10.0.2.2:8199
import http from "node:http";
import { as, q, user } from "./setup.mjs";

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
const session = (id) => {
  const exp = Math.floor(Date.now() / 1000) + 3600;
  const u = { id, aud: "authenticated", role: "authenticated", is_anonymous: true, app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() };
  return { access_token: `${b64({ alg: "HS256", typ: "JWT" })}.${b64({ sub: id, exp, role: "authenticated" })}.x`, token_type: "bearer", expires_in: 3600, expires_at: exp, refresh_token: id, user: u };
};
const ident = (s) => { if (!/^[a-z_0-9]+$/.test(s)) throw new Error("bad name"); return s; };
// One statement at a time: the signed-in user is a setting on the shared connection.
let turn = Promise.resolve();
const inTurn = (f) => (turn = turn.then(f, f));

export async function handle(method, path, params, body, uid) {
  if (path.startsWith("/auth/v1/signup")) return [200, session(await user())];
  if (path.startsWith("/auth/v1/token")) return [200, session(body.refresh_token)];
  if (path.startsWith("/auth/v1")) return [200, uid ? session(uid).user : {}];
  let m = path.match(/^\/rest\/v1\/rpc\/(\w+)$/);
  if (m) {
    const k = Object.keys(body ?? {});
    const rows = await as(uid, `select ${ident(m[1])}(${k.map((x, i) => `${ident(x)} => $${i + 1}`).join(",")}) r`, k.map((x) => body[x]));
    return [200, rows[0]?.r ?? null];
  }
  m = path.match(/^\/rest\/v1\/(\w+)$/);
  if (!m) return [404, { message: "not here" }];
  const t = ident(m[1]), vals = [];
  const where = [...params].filter(([, v]) => v.startsWith("eq.")).map(([c, v]) => `${ident(c)} = $${vals.push(v.slice(3))}`);
  const w = where.length ? ` where ${where.join(" and ")}` : "";
  const cols = (params.get("select") ?? "*").replace(/\s/g, "").split(",").map((c) => (c === "*" ? c : ident(c))).join(",");
  if (method === "GET") return [200, await as(uid, `select ${cols} from ${t}${w}`, vals)];
  if (method === "DELETE") return [200, await as(uid, `delete from ${t}${w} returning *`, vals)];
  const k = Object.keys(body);
  if (method === "POST") return [201, await as(uid, `insert into ${t} (${k.map(ident)}) values (${k.map((_, i) => `$${i + 1}`)}) returning ${cols}`, k.map((x) => body[x]))];
  return [200, await as(uid, `update ${t} set ${k.map((x) => `${ident(x)} = $${vals.push(body[x])}`)}${w} returning ${cols}`, vals)];
}

http.createServer((req, res) => {
  let d = "";
  req.on("data", (c) => (d += c)).on("end", async () => {
    const u = new URL(req.url, "http://x");
    let uid = null;
    try { uid = JSON.parse(Buffer.from((req.headers.authorization ?? "").split(".")[1], "base64url")).sub; } catch { /* not signed in */ }
    let status, out;
    try { [status, out] = await inTurn(() => handle(req.method, u.pathname, u.searchParams, d ? JSON.parse(d) : {}, uid)); }
    catch (e) { [status, out] = [e.code === "42501" ? 403 : 400, { message: e.message, code: e.code ?? "x" }]; console.log(req.method, u.pathname, e.message); }
    if (Array.isArray(out) && (req.headers.accept ?? "").includes("pgrst.object")) out = out[0] ?? null;
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify(out));
  });
}).listen(Number(process.env.PORT ?? 8199), "127.0.0.1", () => console.log("ready"));
