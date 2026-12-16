// Outils de l'assistant : ce que Claude peut consulter ou proposer.
// Deux sources de données :
//   • Supabase (production) si SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont configurées ;
//   • sinon, l'instantané envoyé par la page (démo, données du navigateur).
// L'assistant clients ne voit que le catalogue public (biens en ligne, lots libres) ;
// les actions (visite, transfert, réservation…) sont des PROPOSITIONS validées par un humain.

const SB = process.env.SUPABASE_URL, SBK = process.env.SUPABASE_SERVICE_ROLE_KEY;
const enLigne = () => !!(SB && SBK);

async function sb(path, opts = {}) {
  const r = await fetch(`${SB}/rest/v1/${path}`, {
    ...opts,
    headers: { apikey: SBK, authorization: `Bearer ${SBK}`, 'content-type': 'application/json', prefer: 'return=representation', ...(opts.headers || {}) },
  });
  const t = await r.text();
  if (!r.ok) throw new Error(`Supabase ${r.status} : ${t.slice(0, 200)}`);
  return t ? JSON.parse(t) : null;
}

const norm = (s) => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
const okTxt = (v, q) => !q || norm(v).includes(norm(q));

// ---------- Définitions (format Anthropic) ----------
const DEF = {
  chercher_biens: {
    description: "Cherche des biens à vendre ou à louer dans le catalogue de l'agence. Retourne au plus 8 biens avec référence, titre, prix, surface, chambres, ville et quartier. N'utilise que ces résultats pour parler des biens.",
    input_schema: { type: 'object', properties: {
      operation: { type: 'string', enum: ['vente', 'location'] }, type: { type: 'string', description: 'Appartement, Villa, Bureau, Terrain, Entrepôt…' },
      ville: { type: 'string' }, quartier: { type: 'string' }, budget_max: { type: 'number' }, budget_min: { type: 'number' }, chambres_min: { type: 'integer' } } },
  },
  fiche_bien: {
    description: "Détail d'un bien par sa référence (ex. PH-AINDIAB-03).",
    input_schema: { type: 'object', properties: { ref: { type: 'string' } }, required: ['ref'] },
  },
  chercher_lots: {
    description: "Cherche des lots libres dans les programmes neufs (vente sur plan). Indique l'éligibilité à l'aide directe au logement.",
    input_schema: { type: 'object', properties: { programme: { type: 'string' }, ville: { type: 'string' }, typologie: { type: 'string' }, budget_max: { type: 'number' } } },
  },
  enregistrer_demande: {
    description: "Enregistre la demande du client (nom, téléphone, critères, consentement) pour qu'un conseiller la reprenne. À utiliser dès que le client a donné son nom et un moyen de contact et accepte d'être recontacté.",
    input_schema: { type: 'object', properties: {
      nom: { type: 'string' }, telephone: { type: 'string' }, profil: { type: 'string', enum: ['Acquéreur', 'Vendeur', 'Bailleur', 'Locataire'] },
      criteres: { type: 'object', description: 'type, ville, quartier, budget, chambres, financement, delai' },
      consentement: { type: 'boolean', description: "Le client accepte d'être recontacté (loi 09-08)" }, resume: { type: 'string' } },
      required: ['nom', 'consentement'] },
  },
  proposer_visite: {
    description: "Propose une visite d'un bien ou d'un lot à un créneau souhaité. Ce n'est PAS une confirmation : un conseiller confirmera.",
    input_schema: { type: 'object', properties: { ref: { type: 'string' }, creneau_souhaite: { type: 'string' }, nom: { type: 'string' }, telephone: { type: 'string' } }, required: ['ref', 'creneau_souhaite'] },
  },
  transferer_conseiller: {
    description: "Transfère la conversation à un conseiller humain (question juridique, négociation, réclamation, client qui le demande, ou besoin hors de tes données).",
    input_schema: { type: 'object', properties: { motif: { type: 'string' }, urgence: { type: 'string', enum: ['normale', 'haute'] } }, required: ['motif'] },
  },
  // --- copilote (équipe) ---
  chercher_contacts: {
    description: "Cherche des leads/contacts par nom, téléphone, étape, conseiller ou canal.",
    input_schema: { type: 'object', properties: { texte: { type: 'string' }, etape: { type: 'string' }, conseiller: { type: 'string' } } },
  },
  resumer_dossier: {
    description: "Renvoie le dossier complet d'un lead (critères, historique, derniers messages, tâches, transactions) pour le résumer.",
    input_schema: { type: 'object', properties: { lead: { type: 'string', description: 'nom ou identifiant du lead' } }, required: ['lead'] },
  },
  leads_a_relancer: {
    description: "Liste les leads qui demandent une action : sans réponse, nouveaux non contactés, chauds sans tâche, dans le vivier.",
    input_schema: { type: 'object', properties: { conseiller: { type: 'string' } } },
  },
  appels_en_retard: {
    description: "Liste les appels de fonds VEFA en retard de paiement.",
    input_schema: { type: 'object', properties: {} },
  },
  proposer_action: {
    description: "Propose une action à l'équipe, qui la validera d'un clic : creer_tache, attribuer, envoyer_message (brouillon), ouvrir_fiche.",
    input_schema: { type: 'object', properties: {
      type: { type: 'string', enum: ['creer_tache', 'attribuer', 'envoyer_message', 'ouvrir_fiche'] },
      lead: { type: 'string' }, titre: { type: 'string' }, echeance: { type: 'string', description: 'AAAA-MM-JJ' }, texte: { type: 'string' }, conseiller: { type: 'string' } },
      required: ['type'] },
  },
};

const OUTILS = {
  client: ['chercher_biens', 'fiche_bien', 'chercher_lots', 'enregistrer_demande', 'proposer_visite', 'transferer_conseiller'],
  copilote: ['chercher_biens', 'fiche_bien', 'chercher_lots', 'chercher_contacts', 'resumer_dossier', 'leads_a_relancer', 'appels_en_retard', 'proposer_action'],
};
const definitions = (mode) => OUTILS[mode].map((n) => ({ name: n, ...DEF[n] }));

// ---------- Exécution ----------
async function executer(nom, a, ctx) {
  const snap = ctx.snapshot || {};
  switch (nom) {
    case 'chercher_biens': {
      let L;
      if (enLigne()) {
        L = await sb('catalogue_biens?select=*&limit=200');
      } else L = snap.biens || [];
      L = L.filter((b) => (!a.operation || norm(b.operation || 'vente') === norm(a.operation)) && okTxt(b.type, a.type) && okTxt(b.ville, a.ville)
        && okTxt(b.quartier, a.quartier) && (!a.budget_max || b.prix <= a.budget_max * 1.05) && (!a.budget_min || b.prix >= a.budget_min)
        && (!a.chambres_min || (b.chambres || 0) >= a.chambres_min));
      return { nombre: L.length, biens: L.slice(0, 8).map(({ ref, titre, type, operation, ville, quartier, prix, surface, chambres }) => ({ ref, titre, type, operation, ville, quartier, prix, surface, chambres })) };
    }
    case 'fiche_bien': {
      const L = enLigne() ? await sb(`catalogue_biens?select=*&ref=eq.${encodeURIComponent(a.ref)}`) : (snap.biens || []).filter((b) => norm(b.ref) === norm(a.ref));
      return L[0] || { erreur: `Aucun bien ${a.ref} dans le catalogue` };
    }
    case 'chercher_lots': {
      let L = snap.lots || [];
      if (enLigne()) {
        const [lots, progs] = await Promise.all([sb('catalogue_lots?select=*&limit=500'), sb('programmes?select=nom,bilan')]);
        const caches = new Set((progs || []).filter((p) => p.bilan?.en_ligne === false).map((p) => p.nom)); // retirés de la page d'accueil
        L = (lots || []).filter((l) => !caches.has(l.programme));
      }
      L = L.filter((l) => okTxt(l.programme, a.programme) && okTxt(l.ville, a.ville) && okTxt(l.typologie, a.typologie) && (!a.budget_max || l.prix <= a.budget_max * 1.05));
      return { nombre: L.length, lots: L.slice(0, 10) };
    }
    case 'enregistrer_demande': {
      if (!a.consentement) return { refuse: "Le client n'a pas donné son accord pour être recontacté : ne rien enregistrer, proposer de le faire plus tard." };
      if (enLigne()) {
        const ag = process.env.AGENCE_ID || (await sb('agences?select=id&limit=1'))[0]?.id;
        const [c] = await sb('contacts', { method: 'POST', body: JSON.stringify({ agence_id: ag, nom: a.nom, telephone: a.telephone || null, consentement: true, consentement_le: new Date().toISOString(), consentement_source: 'assistant ' + (ctx.canal || 'site') }) });
        const [l] = await sb('leads', { method: 'POST', body: JSON.stringify({ agence_id: ag, contact_id: c.id, profil: a.profil || 'Acquéreur', canal: 'Assistant — ' + (ctx.canal || 'site'), criteres: a.criteres || {}, intention: a.resume || null }) });
        await sb('journal_ia', { method: 'POST', body: JSON.stringify({ agence_id: ag, code: 'A1', texte: `Demande enregistrée par l'assistant : ${a.nom}`, lead_id: l.id }) });
        ctx.actions.push({ type: 'demande_enregistree', lead: l.id, nom: a.nom });
        return { ok: true, message: 'Demande enregistrée ; un conseiller va la reprendre.' };
      }
      ctx.actions.push({ type: 'demande_enregistree', ...a });
      return { ok: true, message: 'Demande enregistrée (démo) ; un conseiller va la reprendre.' };
    }
    case 'proposer_visite':
      ctx.actions.push({ type: 'visite_proposee', ...a });
      return { ok: true, statut: 'proposée — à confirmer par un conseiller' };
    case 'transferer_conseiller':
      ctx.actions.push({ type: 'transfert', ...a });
      return { ok: true, message: 'Un conseiller est prévenu.' };
    // --- copilote : données de l'instantané (la page n'envoie que ce que la session peut voir) ---
    case 'chercher_contacts': {
      const L = (snap.leads || []).filter((l) => (!a.texte || okTxt([l.nom, l.tel, l.canal].join(' '), a.texte)) && (!a.etape || okTxt(l.etape, a.etape)) && (!a.conseiller || okTxt(l.conseiller, a.conseiller)));
      return { nombre: L.length, leads: L.slice(0, 15) };
    }
    case 'resumer_dossier': {
      const l = (snap.leads || []).find((x) => x.id === a.lead || okTxt(x.nom, a.lead));
      if (!l) return { erreur: 'Lead introuvable' };
      return { lead: l, messages: (snap.messages || []).filter((m) => m.lead === l.id).slice(-12), taches: (snap.taches || []).filter((t) => t.lead === l.id) };
    }
    case 'leads_a_relancer':
      return { leads: (snap.a_relancer || []).filter((l) => !a.conseiller || okTxt(l.conseiller, a.conseiller)).slice(0, 15) };
    case 'appels_en_retard':
      return { appels: snap.appels_retard || [] };
    case 'proposer_action':
      ctx.actions.push({ type: a.type, ...a });
      return { ok: true, statut: "proposée — l'utilisateur la validera" };
    default:
      return { erreur: 'Outil inconnu' };
  }
}

module.exports = { definitions, executer, enLigne, sb };
