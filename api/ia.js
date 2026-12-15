// POST /api/ia  { task, data, fichiers? [{nom,type,base64}] }  →  { result, model, usage }
// La clé ANTHROPIC_API_KEY reste côté serveur (variables d'environnement Vercel).
const { SYSTEM, TASKS } = require('./_prompts');

function parseJson(text) {
  const t = text.replace(/^```(?:json)?\s*/i, '').replace(/```\s*$/, '').trim();
  const a = t.indexOf('{'), b = t.lastIndexOf('}');
  return JSON.parse(a >= 0 && b > a ? t.slice(a, b + 1) : t);
}

const QJ = +process.env.IA_QUOTA_JOUR || 400, QUOTA = new Map();
function quotaDepasse(ip) { const j = new Date().toISOString().slice(0, 10), k = ip + '|' + j, n = (QUOTA.get(k) || 0) + 1; QUOTA.set(k, n); if (QUOTA.size > 5000) QUOTA.clear(); return n > QJ; }

module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const key = process.env.ANTHROPIC_API_KEY;
  if (!key) return res.status(503).json({ error: 'ANTHROPIC_API_KEY non configurée' });
  const need = process.env.APP_ACCESS_KEY;
  if (need && req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });

  let body = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body || '{}'); } catch { body = {}; } }
  const task = TASKS[body?.task];
  if (!task) return res.status(400).json({ error: 'Tâche inconnue' });
  const data = body.data || {};
  const fichiers = Array.isArray(body.fichiers) ? body.fichiers.slice(0, 8) : [];
  if (JSON.stringify(data).length > 60000) return res.status(413).json({ error: 'Données trop volumineuses' });
  if (fichiers.reduce((n, f) => n + String(f.base64 || '').length, 0) > 3.4e6) return res.status(413).json({ error: 'Fichiers trop volumineux (3 Mo au total)' });
  const ip = String(req.headers['x-forwarded-for'] || req.socket?.remoteAddress || '?').split(',')[0].trim();
  if (quotaDepasse(ip)) return res.status(429).json({ error: `Limite d'usage de l'IA atteinte pour aujourd'hui (${QJ} demandes). Réessayez demain ou augmentez IA_QUOTA_JOUR dans Vercel.` });
  const blocs = [];
  for (const f of fichiers) {
    const mt = String(f.type || ''), d = String(f.base64 || '');
    if (mt === 'application/pdf') blocs.push({ type: 'document', source: { type: 'base64', media_type: mt, data: d }, title: String(f.nom || 'document').slice(0, 120) });
    else if (/^image\/(png|jpeg|webp|gif)$/.test(mt)) blocs.push({ type: 'image', source: { type: 'base64', media_type: mt, data: d } });
    else if (/^text\//.test(mt)) blocs.push({ type: 'text', text: `Fichier ${f.nom} :\n` + Buffer.from(d, 'base64').toString('utf8').slice(0, 40000) });
  }
  const content = blocs.length ? [...blocs, { type: 'text', text: task.user(data) }] : task.user(data);

  const model = task.fast ? (process.env.ANTHROPIC_MODEL_FAST || 'claude-haiku-5-5') : (process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5');
  try {
    const r = await fetch(process.env.ANTHROPIC_API_URL || 'https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
      body: JSON.stringify({ model, max_tokens: task.max || 800, system: SYSTEM + '\n\n' + task.system, messages: [{ role: 'user', content }] }),
    });
    const j = await r.json();
    if (!r.ok) return res.status(502).json({ error: j?.error?.message || `Erreur de l'API (${r.status})` });
    const text = (j.content || []).filter((c) => c.type === 'text').map((c) => c.text).join('').trim();
    let result = text;
    if (task.json) { try { result = parseJson(text); } catch { return res.status(502).json({ error: 'Réponse du modèle illisible', brut: text.slice(0, 500) }); } }
    return res.status(200).json({ result, model: j.model, usage: j.usage });
  } catch (e) {
    return res.status(502).json({ error: 'Service IA injoignable : ' + e.message });
  }
};
