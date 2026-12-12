-- =====================================================================
-- RAMA OS — 3. Sécurité ligne à ligne (RLS)
-- Principe :
--   • chacun ne voit que les données de SON agence ;
--   • leads, messages, contacts, tâches : visibles par toute l'équipe
--     (les siens en tête dans l'interface), modifiables par la Direction
--     ou par le conseiller en charge ;
--   • finances, projets, planning, promotion, réglages : Direction seule
--     (super admin et super admin adjoint) ;
--   • le webhook WhatsApp écrit avec la clé de service (hors RLS).
-- =====================================================================

do $$
declare t text;
begin
  foreach t in array array['agences','equipes','membres','contacts','campagnes','biens','leads','lead_evenements',
    'messages','whatsapp_modeles','regles_distribution','transactions','offres','taches','projets','projet_biens',
    'projet_campagnes','depenses','planning_fonctions','planning_dependances','programmes','lots','lot_options',
    'ventes_vefa','stades_travaux','appels_fonds','aides_logement','bareme_aide_logement','juridique_rubriques',
    'journal_audit','journal_ia']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- ---------- Agence ----------
create policy agence_lecture on agences for select to authenticated using (id = (select public.mon_agence()));
create policy agence_maj     on agences for update to authenticated using (id = (select public.mon_agence()) and (select public.est_admin()));

-- ---------- Équipes et membres ----------
create policy equipes_lecture on equipes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy equipes_ecriture on equipes for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy membres_lecture on membres for select to authenticated using (agence_id = (select public.mon_agence()));
-- super admin : tous les membres ; adjoint : seulement les conseillers (le déclencheur bloque les rôles supérieurs)
create policy membres_ecriture on membres for all to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_super_admin()) or ((select public.est_admin()) and role = 'conseiller')))
  with check (agence_id = (select public.mon_agence()) and ((select public.est_super_admin()) or ((select public.est_admin()) and role = 'conseiller')));
-- chacun peut mettre à jour sa propre fiche (disponibilité…), sans changer son rôle (déclencheur)
create policy membres_soi on membres for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------- Données partagées par toute l'équipe ----------
-- contacts, leads, messages, historique, tâches : lecture pour tous les membres de l'agence
create policy contacts_lecture on contacts for select to authenticated using (agence_id = (select public.mon_agence()));
create policy contacts_creation on contacts for insert to authenticated with check (agence_id = (select public.mon_agence()));
create policy contacts_maj on contacts for update to authenticated using (agence_id = (select public.mon_agence()));
create policy contacts_suppr on contacts for delete to authenticated using (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy leads_lecture on leads for select to authenticated using (agence_id = (select public.mon_agence()));
create policy leads_creation on leads for insert to authenticated with check (agence_id = (select public.mon_agence()));
-- modification : Direction, conseiller en charge, ou lead libre (« Je le prends » — contrôlé par déclencheur)
create policy leads_maj on leads for update to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid()) or conseiller_id is null))
  with check (agence_id = (select public.mon_agence()));
create policy leads_suppr on leads for delete to authenticated using (agence_id = (select public.mon_agence()) and (select public.est_admin()));

create policy evts_lecture on lead_evenements for select to authenticated using (agence_id = (select public.mon_agence()));
create policy evts_creation on lead_evenements for insert to authenticated with check (agence_id = (select public.mon_agence()));

create policy messages_lecture on messages for select to authenticated using (agence_id = (select public.mon_agence()));
-- répondre : Direction ou conseiller en charge du lead (ou lead libre)
create policy messages_envoi on messages for insert to authenticated with check (
  agence_id = (select public.mon_agence()) and (
    (select public.est_admin()) or exists (select 1 from public.leads l where l.id = lead_id and (l.conseiller_id = (select auth.uid()) or l.conseiller_id is null))));

create policy taches_lecture on taches for select to authenticated using (agence_id = (select public.mon_agence()));
create policy taches_creation on taches for insert to authenticated with check (agence_id = (select public.mon_agence()));
create policy taches_maj on taches for update to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or membre_id = (select auth.uid())));
create policy taches_suppr on taches for delete to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or membre_id = (select auth.uid())));

-- biens et campagnes : lecture pour tous (rapprochement A6), écriture Direction
create policy biens_lecture on biens for select to authenticated using (agence_id = (select public.mon_agence()));
create policy biens_ecriture on biens for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));
create policy campagnes_lecture on campagnes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy campagnes_ecriture on campagnes for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

-- modèles WhatsApp : lecture pour tous (envoi hors fenêtre de 24 h), écriture Direction
create policy wa_lecture on whatsapp_modeles for select to authenticated using (agence_id = (select public.mon_agence()));
create policy wa_ecriture on whatsapp_modeles for all to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));

-- ventes de l'agence : lecture pour tous (page « Ventes & négociations »), écriture Direction ou conseiller en charge
create policy tx_lecture on transactions for select to authenticated using (agence_id = (select public.mon_agence()));
create policy tx_ecriture on transactions for all to authenticated
  using (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid())))
  with check (agence_id = (select public.mon_agence()) and ((select public.est_admin()) or conseiller_id = (select auth.uid())));
create policy offres_lecture on offres for select to authenticated
  using (exists (select 1 from public.transactions t where t.id = transaction_id and t.agence_id = (select public.mon_agence())));
create policy offres_ecriture on offres for insert to authenticated
  with check (exists (select 1 from public.transactions t where t.id = transaction_id and t.agence_id = (select public.mon_agence())
    and ((select public.est_admin()) or t.conseiller_id = (select auth.uid()))));

-- ---------- Direction seule ----------
do $$
declare t text;
begin
  foreach t in array array['regles_distribution','projets','depenses','planning_fonctions','programmes','lots',
    'lot_options','ventes_vefa','stades_travaux','appels_fonds','aides_logement','bareme_aide_logement','juridique_rubriques']
  loop
    execute format($p$create policy %1$s_direction on public.%1$I for all to authenticated
      using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
      with check (agence_id = (select public.mon_agence()) and (select public.est_admin()))$p$, t);
  end loop;
end $$;

-- tables de liaison sans agence_id : contrôle par le projet / la fonction
create policy pb_direction on projet_biens for all to authenticated
  using (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()));
create policy pc_direction on projet_campagnes for all to authenticated
  using (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.projets p where p.id = projet_id and p.agence_id = (select public.mon_agence())) and (select public.est_admin()));
create policy pd_direction on planning_dependances for all to authenticated
  using (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())) and (select public.est_admin()))
  with check (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())) and (select public.est_admin()));

-- ---------- Journaux : lecture Direction, écriture par les fonctions uniquement ----------
create policy audit_lecture on journal_audit for select to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()));
create policy ia_lecture on journal_ia for select to authenticated using (agence_id = (select public.mon_agence()));
create policy ia_creation on journal_ia for insert to authenticated with check (agence_id = (select public.mon_agence()));

-- aucun accès anonyme
revoke all on all tables in schema public from anon;
