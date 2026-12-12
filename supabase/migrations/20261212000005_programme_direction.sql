-- (Relançable sans erreur : ne recrée pas ce qui existe déjà.)
-- =====================================================================
-- RAMA OS — 5. Programme de la Direction visible par l'équipe
-- Les conseillers consultent les projets et les fonctions du planning
-- (sans pouvoir les modifier) et annotent chaque fonction ou tâche de
-- la Direction. Le super admin lit et répond ; les nouvelles
-- annotations sont marquées « non lues » jusqu'à sa lecture.
-- =====================================================================
drop policy if exists projets_equipe on projets;
create policy projets_equipe  on projets            for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists planning_equipe on planning_fonctions;
create policy planning_equipe on planning_fonctions for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists dependances_equipe on planning_dependances;
create policy dependances_equipe on planning_dependances for select to authenticated
  using (exists (select 1 from public.planning_fonctions f where f.id = fonction_id and f.agence_id = (select public.mon_agence())));

create table if not exists programme_notes (
  id          bigint generated always as identity primary key,
  agence_id   uuid not null references agences(id) on delete cascade,
  fonction_id uuid references planning_fonctions(id) on delete cascade,
  tache_id    uuid references taches(id) on delete cascade,
  auteur_id   uuid references membres(id) on delete set null,
  texte       text not null check (length(trim(texte)) > 0),
  de_la_direction boolean not null default false,
  lue_par_direction boolean not null default false,
  created_at  timestamptz not null default now(),
  check ((fonction_id is not null) <> (tache_id is not null))
);
create index if not exists programme_notes_suivi on programme_notes (agence_id, lue_par_direction, created_at desc);
alter table programme_notes enable row level security;
drop policy if exists pnotes_lecture on programme_notes;
create policy pnotes_lecture on programme_notes for select to authenticated using (agence_id = (select public.mon_agence()));
drop policy if exists pnotes_ajout on programme_notes;
create policy pnotes_ajout on programme_notes for insert to authenticated
  with check (agence_id = (select public.mon_agence()) and auteur_id = (select auth.uid())
              and de_la_direction = (select public.est_admin()) and lue_par_direction = (select public.est_admin()));
drop policy if exists pnotes_lu on programme_notes;
create policy pnotes_lu on programme_notes for update to authenticated
  using (agence_id = (select public.mon_agence()) and (select public.est_admin()))
  with check (agence_id = (select public.mon_agence()) and (select public.est_admin()));
