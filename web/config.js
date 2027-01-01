// Written by scripts/deploy.sh. Both values are public by design: the
// publishable key only reaches what RLS and the scan function allow.
// Local dev: web/serve.py serves config.local.js instead when it exists.
window.CONNECT_CONFIG = {
  supabaseUrl: "",
  anonKey: "",
  // Where /get sends people. Leave empty until there is something to install.
  playUrl: "",
  apkUrl: "",
};
