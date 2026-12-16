// Serveur de test local : node dev.js  →  http://localhost:3800
// Lit le fichier .env (copie de .env.example), sert index.html et les fonctions de /api comme sur Vercel.
const http = require('http'), fs = require('fs'), path = require('path');
const envFile = path.join(__dirname, '.env');
if (fs.existsSync(envFile)) for (const line of fs.readFileSync(envFile, 'utf8').split(/\r?\n/)) {
  const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/); if (m && !process.env[m[1]]) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
}
const PORT = +process.env.PORT || 3800;
http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://localhost');
  const api = u.pathname.match(/^\/api\/([a-z_]+)$/);
  if (api && fs.existsSync(path.join(__dirname, 'api', api[1] + '.js')) && !api[1].startsWith('_')) {
    let raw = ''; for await (const c of req) raw += c;
    req.query = Object.fromEntries(u.searchParams);
    try { req.body = raw && /json/.test(req.headers['content-type'] || '') ? JSON.parse(raw) : raw; } catch { req.body = raw; }
    res.status = (c) => { res.statusCode = c; return res; };
    res.json = (o) => { res.setHeader('content-type', 'application/json; charset=utf-8'); res.end(JSON.stringify(o)); };
    res.send = (t) => res.end(String(t));
    delete require.cache[require.resolve('./api/' + api[1])];
    try { await require('./api/' + api[1])(req, res); } catch (e) { res.statusCode = 500; res.end(e.message); }
    return;
  }
  if (u.pathname === '/' || u.pathname === '/index.html' || u.pathname === '/client.html' || u.pathname === '/client' || u.pathname === '/projets' || u.pathname === '/projets.html') { res.setHeader('content-type', 'text/html; charset=utf-8'); return res.end(fs.readFileSync(path.join(__dirname, u.pathname.startsWith('/client') ? 'client.html' : u.pathname.startsWith('/projets') ? 'projets.html' : 'index.html'))); }
  if (u.pathname.startsWith('/vendor/')) { // fichiers statiques (pdf.js)
    const f = path.join(__dirname, path.normalize(u.pathname).replace(/^(\.\.[\/\\])+/, ''));
    if (f.startsWith(path.join(__dirname, 'vendor')) && fs.existsSync(f)) { res.setHeader('content-type', f.endsWith('.js') ? 'text/javascript; charset=utf-8' : 'text/plain'); return res.end(fs.readFileSync(f)); }
  }
  res.statusCode = 404; res.end('Introuvable');
}).listen(PORT, () => console.log(`Plateforme : http://localhost:${PORT}  ·  IA : ${process.env.ANTHROPIC_API_KEY ? 'clé trouvée' : 'pas de clé (mode local)'}`));
