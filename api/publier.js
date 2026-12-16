// POST /api/publier — la Direction publie ses programmes et ses lots (depuis la plateforme) vers Supabase,
// pour qu'ils apparaissent sur la page publique /projets et soient connus de l'assistant clients.
// Protégé par APP_ACCESS_KEY (obligatoire). Corps : { programmes: [{ code, nom, …, lots: [...] }] }
const SB = process.env.SUPABASE_URL, SBK = process.env.SUPABASE_SERVICE_ROLE_KEY;
const ST = { libre: 'libre', option: 'option', reserve: 'reserve', prelim: 'contrat_preliminaire', acte: 'acte', livre: 'livre' };

async function sb(path, opts = {}) {
  const r = await fetch(`${SB}/rest/v1/${path}`, { ...opts, headers: { apikey: SBK, authorization: `Bearer ${SBK}`, 'content-type': 'application/json', prefer: 'return=representation', ...(opts.headers || {}) } });
  const t = await r.text(); if (!r.ok) throw new Error(`Supabase ${r.status} : ${t.slice(0, 300)}`); return t ? JSON.parse(t) : null;
}

module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Méthode non autorisée' });
  const need = process.env.APP_ACCESS_KEY;
  if (!need) return res.status(503).json({ error: "APP_ACCESS_KEY doit être définie dans Vercel pour autoriser la publication" });
  if (req.headers['x-app-key'] !== need) return res.status(401).json({ error: "Clé d'accès de l'application invalide" });
  if (!SB || !SBK) return res.status(503).json({ error: 'SUPABASE_URL ou SUPABASE_SERVICE_ROLE_KEY non configurée' });
  let b = req.body; if (typeof b === 'string') { try { b = JSON.parse(b || '{}'); } catch { b = {}; } }
  const P = Array.isArray(b?.programmes) ? b.programmes : [];
  const complet = b?.complet === true; // liste complète des programmes à afficher : les autres sont retirés de la page d'accueil
  if (!P.length && !complet) return res.status(400).json({ error: 'Aucun programme à publier' });
  try {
    const ag = process.env.AGENCE_ID || (await sb('agences?select=id&limit=1'))[0]?.id;
    if (!ag) return res.status(400).json({ error: "Aucune agence dans la base : lancez d'abord seed.sql" });
    const bilan = await sb(`programmes?select=code,bilan&agence_id=eq.${ag}`);
    const out = [];
    for (const p of P) {
      const code = String(p.code || '').toUpperCase().replace(/[^A-Z]/g, '').slice(0, 4);
      if (code.length < 2) throw new Error(`Code de programme invalide : ${p.nom}`);
      const prev = bilan.find((x) => x.code === code)?.bilan || {};
      const [pr] = await sb('programmes?on_conflict=agence_id,code', { method: 'POST', headers: { prefer: 'resolution=merge-duplicates,return=representation' },
        body: JSON.stringify([{ agence_id: ag, code, nom: p.nom, promoteur: p.promoteur || null, ville: p.ville || null, quartier: p.quartier || null,
          livraison: p.livraison || null, couleur: p.couleur || null, bilan: { ...prev, en_ligne: true, description_publique: p.description || prev.description_publique || null } }]) });
      const lots = (p.lots || []).map((l) => ({ agence_id: ag, programme_id: pr.id, ref: l.ref, immeuble: l.immeuble, etage: l.etage, numero: l.numero,
        typologie: l.typologie, surface: l.surface, orientation: l.orientation || null, prix: l.prix, statut: ST[l.statut] || 'libre' }));
      for (let i = 0; i < lots.length; i += 200) {
        await sb('lots?on_conflict=programme_id,ref', { method: 'POST', headers: { prefer: 'resolution=merge-duplicates,return=minimal' }, body: JSON.stringify(lots.slice(i, i + 200)) });
      }
      // lots supprimés dans la plateforme : retirés en ligne seulement s'ils sont encore libres
      const refs = lots.map((l) => `"${l.ref.replace(/"/g, '')}"`).join(',');
      if (refs) await sb(`lots?programme_id=eq.${pr.id}&statut=eq.libre&ref=not.in.(${encodeURIComponent(refs)})`, { method: 'DELETE', headers: { prefer: 'return=minimal' } });
      out.push({ code, nom: p.nom, lots: lots.length });
    }
    const retires = [];
    if (complet) {
      const codes = new Set(out.map((x) => x.code));
      for (const x of bilan.filter((x) => !codes.has(x.code) && x.bilan?.en_ligne !== false)) {
        await sb(`programmes?agence_id=eq.${ag}&code=eq.${x.code}`, { method: 'PATCH', headers: { prefer: 'return=minimal' }, body: JSON.stringify({ bilan: { ...(x.bilan || {}), en_ligne: false } }) });
        retires.push(x.code);
      }
    }
    return res.status(200).json({ ok: true, publies: out, retires });
  } catch (e) { return res.status(502).json({ error: e.message }); }
};
