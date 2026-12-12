-- RAMA OS — vérification de l'installation (lecture seule, sans risque)
select
  (select count(*) from pg_tables where schemaname = 'public')                              as tables,          -- attendu : 33
  (select count(*) from pg_policies where schemaname = 'public')                            as regles_acces,    -- attendu : 71
  (select count(*) from pg_tables where schemaname = 'public' and not rowsecurity)          as tables_sans_rls, -- attendu : 0
  exists (select 1 from pg_tables where schemaname = 'public' and tablename = 'lot_notes')       as migration_4,
  exists (select 1 from pg_tables where schemaname = 'public' and tablename = 'programme_notes') as migration_5,
  (select string_agg(m.nom || ' (' || u.email || ')', ', ') from public.membres m join auth.users u on u.id = m.id where m.role = 'super_admin') as super_admin;
