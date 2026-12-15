// Catalogue de démonstration (programmes fictifs) utilisé tant qu'aucun programme n'est publié dans Supabase.
function lotsDemo(code, bats, etages, par, typ, pm2, vendu) {
  let r = 7; const rnd = () => (r = (r * 9301 + 49297) % 233280) / 233280; const L = [];
  bats.forEach((b) => { for (let e = 0; e < etages; e++) for (let n = 1; n <= par; n++) {
    const [t, s] = typ(e, n), x = rnd();
    L.push({ ref: `${code}-${b}${e}${String(n).padStart(2, '0')}`, immeuble: b, etage: e, numero: n, typologie: t, surface: s,
      orientation: ['Sud', 'Est', 'Ouest', 'Nord'][(n - 1) % 4], prix: Math.round(s * (pm2 + e * pm2 * 0.025) / 1000) * 1000,
      statut: x < vendu ? 'vendu' : x < vendu + 0.05 ? 'option' : 'disponible' });
  } });
  return L;
}
const DEMO = {
  demo: true,
  bareme: [[300000, 100000], [700000, 70000]],
  programmes: [
    { code: 'JA', nom: "Résidence Les Jardins d'Anfa", promoteur: 'Programme de démonstration', ville: 'Casablanca', quartier: 'Anfa', livraison: '2028-02-15', couleur: '#2F4A75',
      description: 'Appartements et penthouses haut de gamme, jardins paysagers, piscine et salle de sport.',
      lots: lotsDemo('JA', ['A', 'B'], 6, 4, (e, n) => e === 5 ? ['Penthouse', n < 3 ? 185 : 160] : n === 1 || n === 4 ? ['F4', 142] : n === 2 ? ['F3', 112] : ['F2', 78], 19500, 0.58) },
    { code: 'AM', nom: 'Résidence Al Amal', promoteur: 'Programme de démonstration', ville: 'Had Soualem', quartier: 'Centre', livraison: '2028-06-30', couleur: '#C8704F',
      description: "Logements économiques et moyen standing, éligibles à l'aide directe au logement selon le prix.",
      lots: lotsDemo('AM', ['C'], 5, 6, (e, n) => n <= 2 ? ['F2', 56] : n <= 4 ? ['F3', 72] : ['F4', 96], 5200, 0.42) },
  ],
};
module.exports = { DEMO };
