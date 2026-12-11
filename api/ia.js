// POST /api/ia  { task, data }  →  { result, model, usage }
// La clé ANTHROPIC_API_KEY reste côté serveur (variables d'environnement Vercel).
const { SYSTEM, TASKS } = require('./_prompts');

function parseJson(text) {
  const t = text.replace(/^```(?:json)?\s*/i, '').replace(/```\s*$/, '').trim();
  const a = t.indexOf('{'), b = t.lastIndexOf('}');
  return JSON.parse(a >= 0 && b > a ? t.slice(a, b + 1) : t);
}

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
  if (JSON.stringify(data).length > 60000) return res.status(413).json({ error: 'Données trop volumineuses' });

  const model = task.fast ? (process.env.ANTHROPIC_MODEL_FAST || 'claude-haiku-5-5') : (process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5');
  try {
    const r = await fetch(process.env.ANTHROPIC_API_URL || 'https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01', 'content-type': 'application/json' },
      body: JSON.stringify({ model, max_tokens: task.max || 800, system: SYSTEM + '\n\n' + task.system, messages: [{ role: 'user', content: task.user(data) }] }),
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
