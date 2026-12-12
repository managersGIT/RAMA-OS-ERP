-- =====================================================================
-- RAMA OS — 6. Résultat des tâches pour la Direction
-- Un conseiller accepte (termine) sa tâche en notant le résultat ; la
-- Direction le voit comme « nouveau » jusqu'à sa lecture.
-- Relançable sans erreur.
-- =====================================================================
alter table taches add column if not exists faite_le        timestamptz;
alter table taches add column if not exists resultat        text;
alter table taches add column if not exists resultat_par    uuid references membres(id) on delete set null;
alter table taches add column if not exists resultat_le     timestamptz;
alter table taches add column if not exists resultat_lu     boolean not null default false;

-- Accepter une tâche : résultat obligatoire, réservé au responsable de la tâche ou à la Direction
create or replace function public.accepter_tache(p_tache uuid, p_resultat text) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.taches;
begin
  select * into t from public.taches where id = p_tache for update;
  if t.id is null or t.agence_id <> public.mon_agence() then raise exception 'Tâche introuvable'; end if;
  if not public.est_admin() and t.membre_id is distinct from (select auth.uid()) then raise exception 'Seul le responsable de la tâche peut l''accepter'; end if;
  if coalesce(trim(p_resultat), '') = '' then raise exception 'Le résultat est obligatoire'; end if;
  update public.taches set faite = true, faite_le = now(), resultat = trim(p_resultat),
    resultat_par = (select auth.uid()), resultat_le = now(), resultat_lu = public.est_admin()
  where id = t.id;
  if t.lead_id is not null then
    insert into public.lead_evenements (agence_id, lead_id, auteur_id, type, texte)
    values (t.agence_id, t.lead_id, (select auth.uid()), 'tache', format('Tâche « %s » faite : %s', t.titre, trim(p_resultat)));
  end if;
end $$;

-- La Direction marque les résultats comme lus
create or replace function public.marquer_resultats_lus() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not public.est_admin() then raise exception 'Réservé à la Direction'; end if;
  update public.taches set resultat_lu = true where agence_id = public.mon_agence() and resultat is not null and not resultat_lu;
  get diagnostics n = row_count; return n;
end $$;

revoke execute on function public.accepter_tache(uuid,text), public.marquer_resultats_lus() from public, anon;
grant execute on function public.accepter_tache(uuid,text), public.marquer_resultats_lus() to authenticated;

create or replace view public.v_resultats_a_lire with (security_invoker = true) as
select t.id, t.titre, t.resultat, t.resultat_le, m.nom as conseiller, t.lead_id
from public.taches t left join public.membres m on m.id = t.resultat_par
where t.resultat is not null and not t.resultat_lu;
