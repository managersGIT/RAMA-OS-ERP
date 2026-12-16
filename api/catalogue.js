// GET /api/catalogue — catalogue PUBLIC des programmes et de la répartition des lots.
// Aucune donnée personnelle : ni acquéreur, ni remise, ni marge. Le statut est simplifié
// (disponible / option / vendu) et le prix des lots vendus n'est pas communiqué.
const { DEMO } = require('./_demo');
const SB = process.env.SUPABASE_URL, SBK = process.env.SUPABASE_SERVICE_ROLE_KEY;
const pub = (s) => (s === 'libre' ? 'disponible' : s === 'option' ? 'option' : 'vendu');

module.exports = async (req, res) => {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Méthode non autorisée' });
  res.setHeader('cache-control', 'public, s-maxage=15, stale-while-revalidate=60');
  if (!SB || !SBK) return res.status(200).json(DEMO);
  try {
    const h = { apikey: SBK, authorization: `Bearer ${SBK}` };
    const ag = process.env.AGENCE_ID;
    const q = `programmes?select=code,nom,promoteur,ville,quartier,livraison,couleur,bilan,lots(ref,immeuble,etage,numero,typologie,surface,orientation,prix,statut)${ag ? `&agence_id=eq.${ag}` : ''}&order=nom`;
    const [P, B] = await Promise.all([
      fetch(`${SB}/rest/v1/${q}`, { headers: h }).then((r) => r.json()),
      fetch(`${SB}/rest/v1/bareme_aide_logement?select=prix_max,montant&order=prix_max${ag ? `&agence_id=eq.${ag}` : ''}`, { headers: h }).then((r) => r.json()),
    ]);
    if (!Array.isArray(P)) return res.status(200).json(DEMO);
    const V = P.filter((p) => p.bilan?.en_ligne !== false); // programmes retirés de la page d'accueil par la Direction
    if (!V.length) return res.status(200).json(P.length ? { demo: false, bareme: DEMO.bareme, programmes: [] } : DEMO);
    return res.status(200).json({
      demo: false,
      bareme: Array.isArray(B) && B.length ? B.map((b) => [Number(b.prix_max), Number(b.montant)]) : DEMO.bareme,
      programmes: V.map((p) => ({
        code: p.code, nom: p.nom, promoteur: p.promoteur, ville: p.ville, quartier: p.quartier, livraison: p.livraison, couleur: p.couleur,
        description: p.bilan?.description_publique || null,
        lots: (p.lots || []).map((l) => { const s = pub(l.statut); return { ref: l.ref, immeuble: l.immeuble, etage: l.etage, numero: l.numero, typologie: l.typologie,
          surface: Number(l.surface), orientation: l.orientation, prix: s === 'vendu' ? null : Number(l.prix), statut: s }; })
          .sort((a, b) => a.immeuble.localeCompare(b.immeuble) || a.etage - b.etage || a.numero - b.numero),
      })),
    });
  } catch (e) {
    return res.status(200).json({ ...DEMO, erreur: 'Catalogue en ligne indisponible : données de démonstration' });
  }
};
