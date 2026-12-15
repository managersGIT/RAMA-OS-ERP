// GET /api/demandes?depuis=ISO — demandes enregistrées par l'assistant clients (site, WhatsApp),
// pour les importer dans la plateforme. Protégé par APP_ACCESS_KEY.
const SB = process.env.SUPABASE_URL, SBK = process.env.SUPABASE_SERVICE_ROLE_KEY;
module.exports = async (req, res) => {
  const need = process.env.APP_ACCESS_KEY;
  if (!need || req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide ou non définie" });
  if (!SB || !SBK) return res.status(200).json({ demandes: [], info: 'Supabase non configuré' });
  const q = req.query || Object.fromEntries(new URL(req.url, 'http://x').searchParams);
  const depuis = q.depuis && !isNaN(Date.parse(q.depuis)) ? new Date(q.depuis).toISOString() : new Date(Date.now() - 30 * 864e5).toISOString();
  try {
    const r = await fetch(`${SB}/rest/v1/leads?select=id,created_at,profil,canal,criteres,intention,contacts(nom,telephone,email,consentement),messages(texte,transcription,created_at)&or=(canal.like.Assistant*,canal.like.WhatsApp*)&created_at=gt.${encodeURIComponent(depuis)}&order=created_at.asc&limit=200`,
      { headers: { apikey: SBK, authorization: `Bearer ${SBK}` } });
    const j = await r.json(); if (!r.ok) throw new Error(j?.message || r.status);
    return res.status(200).json({ demandes: j });
  } catch (e) { return res.status(502).json({ error: e.message }); }
};
