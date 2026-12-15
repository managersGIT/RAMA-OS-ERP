-- =====================================================================
-- RAMA OS — 7. Catalogue public pour l'assistant LLM
-- Deux vues ne contenant QUE des informations publiables : biens en
-- commercialisation et lots libres (aucun nom d'acquéreur, aucune marge,
-- aucun propriétaire). Le serveur de l'assistant les lit avec la clé de
-- service ; les membres connectés les voient selon leur agence (RLS).
-- Relançable sans erreur.
-- =====================================================================
create or replace view public.catalogue_biens with (security_invoker = true) as
select b.agence_id, b.ref, b.titre, b.type, b.operation, b.ville, b.quartier, b.prix, b.surface, b.chambres,
       b.statut, left(coalesce(b.description, ''), 600) as description
from public.biens b
where b.statut in ('En ligne', 'Avant-première', 'Sous offre');

create or replace view public.catalogue_lots with (security_invoker = true) as
select l.agence_id, l.ref, p.nom as programme, p.ville, p.quartier, p.livraison, l.immeuble, l.etage, l.typologie,
       l.surface, l.orientation, l.prix,
       (select b.montant from public.bareme_aide_logement b where b.agence_id = l.agence_id and l.prix <= b.prix_max order by b.prix_max limit 1) as aide_logement
from public.lots l join public.programmes p on p.id = l.programme_id
where l.statut = 'libre';

revoke all on public.catalogue_biens, public.catalogue_lots from anon;
grant select on public.catalogue_biens, public.catalogue_lots to authenticated, service_role;
