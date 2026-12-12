-- =====================================================================
-- RAMA OS — 4. Promotion immobilière ouverte aux conseillers
-- Les conseillers voient les programmes, les lots, les stades et les
-- appels de fonds ; ils peuvent poser une option, réserver un lot pour
-- un client (remise plafonnée au seuil de l'agence), compléter les
-- pièces, suivre l'aide au logement, annoter les lots et relancer leurs
-- acquéreurs. La création de programmes et de lots, les contrats,
-- l'attestation des stades, les encaissements et le bilan restent à la
-- Direction.
-- =====================================================================

alter table ventes_vefa add column if not exists conseiller_id uuid references membres(id) on delete set null;

-- ---------- Annotations sur les lots ----------
create table lot_notes (
  id         bigint generated always as identity primary key,
  agence_id  uuid not null references agences(id) on delete cascade,
  lot_id     uuid not null references lots(id) on delete cascade,
  auteur_id  uuid references membres(id) on delete set null,
  texte      text not null check (length(trim(texte)) > 0),
  created_at timestamptz not null default now()
);
create index on lot_notes (lot_id, created_at desc);
alter table lot_notes enable row level security;
create policy lot_notes_lecture on lot_notes for select to authenticated using (agence_id = (select public.mon_agence()));
create policy lot_notes_ajout on lot_notes for insert to authenticated
  with check (agence_id = (select public.mon_agence()) and auteur_id = (select auth.uid()));
create policy lot_notes_suppr on lot_notes for delete to authenticated
  using (agence_id = (select public.mon_agence()) and (auteur_id = (select auth.uid()) or (select public.est_admin())));

-- ---------- Lecture de la promotion par toute l'équipe ----------
create policy programmes_equipe on programmes   for select to authenticated using (agence_id = (select public.mon_agence()));
create policy lots_equipe       on lots         for select to authenticated using (agence_id = (select public.mon_agence()));
create policy stades_equipe     on stades_travaux for select to authenticated using (agence_id = (select public.mon_agence()));
create policy options_equipe    on lot_options  for select to authenticated using (agence_id = (select public.mon_agence()));
create policy ventes_equipe     on ventes_vefa  for select to authenticated using (agence_id = (select public.mon_agence()));
create policy appels_equipe     on appels_fonds for select to authenticated using (agence_id = (select public.mon_agence()));
create policy aides_equipe      on aides_logement for select to authenticated using (agence_id = (select public.mon_agence()));
create policy bareme_equipe     on bareme_aide_logement for select to authenticated using (agence_id = (select public.mon_agence()));

-- pièces du dossier : la Direction ou le conseiller qui a fait la réservation
create policy ventes_pieces_conseiller on ventes_vefa for update to authenticated
  using (agence_id = (select public.mon_agence()) and conseiller_id = (select auth.uid()))
  with check (agence_id = (select public.mon_agence()) and conseiller_id = (select auth.uid()));
-- un conseiller ne touche qu'aux pièces : prix, remise, dates et statut restent à la Direction
create or replace function public.controler_vente() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or public.est_admin() then return new; end if;
  if (new.prix, new.remise_pct, new.apport, new.lot_id, new.contact_id, new.annulee, new.date_preliminaire, new.date_acte, new.date_livraison, new.conseiller_id)
     is distinct from (old.prix, old.remise_pct, old.apport, old.lot_id, old.contact_id, old.annulee, old.date_preliminaire, old.date_acte, old.date_livraison, old.conseiller_id) then
    raise exception 'Seules les pièces du dossier peuvent être modifiées par un conseiller';
  end if;
  return new;
end $$;
create trigger trg_ventes_controle before update on public.ventes_vefa
  for each row execute function public.controler_vente();

-- suivi de l'aide au logement : Direction ou conseiller de la vente
create policy aides_suivi_conseiller on aides_logement for update to authenticated
  using (agence_id = (select public.mon_agence()) and exists (select 1 from public.ventes_vefa v where v.id = vente_id and v.conseiller_id = (select auth.uid())))
  with check (agence_id = (select public.mon_agence()));

-- ---------- Démarches : fonctions ouvertes aux membres actifs ----------
create or replace function public.poser_option(p_lot uuid, p_nom text, p_lead uuid default null, p_heures int default 48)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; o uuid;
begin
  if public.mon_agence() is null then raise exception 'Accès refusé'; end if;
  if not public.est_admin() and p_heures > 48 then raise exception 'Option limitée à 48 h'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut <> 'libre' then raise exception 'Lot % déjà pris (%)', l.ref, l.statut; end if;
  insert into public.lot_options (agence_id, lot_id, lead_id, nom, expire_le, pose_par)
  values (l.agence_id, l.id, p_lead, p_nom, now() + make_interval(hours => p_heures), (select auth.uid()))
  returning id into o;
  update public.lots set statut = 'option' where id = l.id;
  return o;
end $$;

create or replace function public.lever_option(p_lot uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare o public.lot_options;
begin
  select * into o from public.lot_options where lot_id = p_lot and active for update;
  if o.id is null or o.agence_id <> public.mon_agence() then raise exception 'Aucune option active'; end if;
  if not public.est_admin() and o.pose_par is distinct from (select auth.uid()) then
    raise exception 'Seul le conseiller qui a posé l''option ou la Direction peut la lever';
  end if;
  update public.lot_options set active = false where id = o.id;
  update public.lots set statut = 'libre' where id = p_lot and statut = 'option';
end $$;

create or replace function public.reserver_lot(
  p_lot uuid, p_contact uuid, p_lead uuid default null, p_remise_pct numeric default 0,
  p_apport numeric default 0, p_demande_aide boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l public.lots; o public.lot_options; v uuid; prix numeric; seuil numeric; aide numeric; pct_res numeric := 5; adm boolean := public.est_admin();
begin
  if public.mon_agence() is null then raise exception 'Accès refusé'; end if;
  perform public.liberer_options_expirees();
  select * into l from public.lots where id = p_lot for update;
  if l.id is null or l.agence_id <> public.mon_agence() then raise exception 'Lot introuvable'; end if;
  if l.statut not in ('libre','option') then raise exception 'Lot % déjà réservé', l.ref; end if;
  if l.statut = 'option' and not adm then
    select * into o from public.lot_options where lot_id = l.id and active;
    if o.pose_par is distinct from (select auth.uid()) then raise exception 'Lot en option pour un autre conseiller'; end if;
  end if;
  select seuil_remise_pct into seuil from public.agences where id = l.agence_id;
  if not adm and coalesce(p_remise_pct,0) > seuil then
    raise exception 'Remise limitée à % %% : au-delà, accord de la Direction nécessaire', seuil;
  end if;
  prix := round(l.prix * (1 - coalesce(p_remise_pct,0)/100) / 1000) * 1000;
  update public.lot_options set active = false where lot_id = l.id and active;
  insert into public.ventes_vefa (agence_id, lot_id, contact_id, lead_id, prix, remise_pct, remise_validee_par, apport, conseiller_id)
  values (l.agence_id, l.id, p_contact, p_lead, prix, coalesce(p_remise_pct,0),
          case when coalesce(p_remise_pct,0) > seuil then (select auth.uid()) end, coalesce(p_apport,0), (select auth.uid()))
  returning id into v;
  update public.lots set statut = 'reserve' where id = l.id;
  insert into public.appels_fonds (agence_id, vente_id, stade_code, montant, echeance, statut, paye_le)
  values (l.agence_id, v, 'reservation', round(prix * pct_res / 100), current_date, 'paye', current_date);
  if p_demande_aide then
    select b.montant into aide from public.bareme_aide_logement b
    where b.agence_id = l.agence_id and prix <= b.prix_max order by b.prix_max limit 1;
    if aide is not null then insert into public.aides_logement (vente_id, agence_id, montant) values (v, l.agence_id, aide); end if;
  end if;
  if p_lead is not null then
    insert into public.lead_evenements (agence_id, lead_id, auteur_id, type, texte)
    values (l.agence_id, p_lead, (select auth.uid()), 'reservation', format('Réservation du lot %s à %s DH', l.ref, prix));
  end if;
  return v;
end $$;

-- Relancer un appel de fonds : Direction ou conseiller de la vente
create or replace function public.relancer_appel(p_appel uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare a public.appels_fonds; cons uuid; n int;
begin
  select * into a from public.appels_fonds where id = p_appel for update;
  if a.id is null or a.agence_id <> public.mon_agence() then raise exception 'Appel introuvable'; end if;
  if a.statut <> 'emis' then raise exception 'Cet appel n''est plus en attente'; end if;
  select conseiller_id into cons from public.ventes_vefa where id = a.vente_id;
  if not public.est_admin() and cons is distinct from (select auth.uid()) then raise exception 'Relance réservée au conseiller de la vente ou à la Direction'; end if;
  update public.appels_fonds set relances = relances + 1, derniere_relance = current_date where id = a.id returning relances into n;
  return n;
end $$;

revoke execute on function public.lever_option(uuid), public.relancer_appel(uuid), public.controler_vente() from public, anon;
grant execute on function public.lever_option(uuid), public.relancer_appel(uuid) to authenticated;
revoke execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean) from public, anon;
grant execute on function public.poser_option(uuid,text,uuid,int), public.reserver_lot(uuid,uuid,uuid,numeric,numeric,boolean) to authenticated;
