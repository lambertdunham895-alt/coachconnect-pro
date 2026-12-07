-- ============================================================================
-- Verify a coach deletion actually tore everything down
--
-- Run PART 1 before deleting the throwaway coach, save what it prints,
-- then run PART 2 afterwards with those ids pasted in.
--
-- Nothing here changes any data. Both parts are read-only.
-- ============================================================================


-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ PART 1 — BEFORE the deletion                                             ║
-- ║ Replace the email, run it, and keep the output.                          ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

with coach as (
  select p.id as coach_id, p.team_id, au.email
  from public.profiles p
  join auth.users au on au.id::text = p.id::text
  where au.email = 'PASTE_THROWAWAY_EMAIL_HERE'
)
select
  c.coach_id,
  c.team_id,
  c.email,
  (select t.name from public.teams t where t.id::text = c.team_id::text) as team_name,
  (select coalesce(array_agg(pl.id::text), '{}')
     from public.players pl where pl.team_id::text = c.team_id::text) as player_ids,
  (select coalesce(array_agg(pr.id::text), '{}')
     from public.profiles pr
     where pr.team_id::text = c.team_id::text and pr.id::text <> c.coach_id::text) as parent_ids,
  (select count(*) from storage.objects o
     where o.name like c.team_id::text || '%') as storage_files_under_team
from coach c;


-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ PART 2 — AFTER the deletion                                              ║
-- ║ Paste the team_id from Part 1 into the one place marked below.           ║
-- ║ Every row it returns is something that should have been deleted.         ║
-- ║ An empty result is a clean pass.                                         ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

do $$
declare
  v_team text := 'PASTE_TEAM_ID_HERE';
  r      record;
  n      bigint;
  leaks  int := 0;
begin
  raise notice '--- checking every table that references a team ---';

  for r in
    select c.table_name, c.column_name
    from information_schema.columns c
    join information_schema.tables t
      on t.table_schema = c.table_schema and t.table_name = c.table_name
    where c.table_schema = 'public'
      and c.column_name  = 'team_id'
      and t.table_type   = 'BASE TABLE'
      and c.table_name  <> 'deleted_accounts_audit'
    order by c.table_name
  loop
    execute format('select count(*) from public.%I where %I::text = $1', r.table_name, r.column_name)
      into n using v_team;
    if n > 0 then
      leaks := leaks + 1;
      raise notice 'LEFTOVER  %.% -> % row(s)', r.table_name, r.column_name, n;
    end if;
  end loop;

  -- the team row itself
  execute 'select count(*) from public.teams where id::text = $1' into n using v_team;
  if n > 0 then leaks := leaks + 1; raise notice 'LEFTOVER  teams -> % row(s)', n; end if;

  -- files still sitting in storage under this team's prefix
  execute 'select count(*) from storage.objects where name like $1' into n using v_team || '%';
  if n > 0 then leaks := leaks + 1; raise notice 'LEFTOVER  storage.objects -> % file(s)', n; end if;

  if leaks = 0 then
    raise notice 'CLEAN — nothing left for team %', v_team;
  else
    raise notice 'FAILED — % place(s) still hold data', leaks;
  end if;
end $$;


-- ── The audit row: did the cleanup outside Postgres succeed? ────────────────
-- stripe_cancelled false with a subscription id means someone may still be
-- getting charged. notes holds anything that failed after the teardown.

select deleted_at, user_email, team_name,
       players_deleted, parents_deleted,
       stripe_subscription_id, stripe_cancelled,
       storage_files_removed, auth_users_removed,
       notes
from public.deleted_accounts_audit
order by deleted_at desc
limit 3;


-- ── Did the sign-ins actually go? ───────────────────────────────────────────
-- Paste the coach_id and any parent_ids from Part 1. Expect zero rows.

select id, email, 'STILL EXISTS — auth user was not removed' as problem
from auth.users
where id::text = any(array['PASTE_COACH_ID_HERE'
                           -- ,'PASTE_PARENT_ID_HERE'
                          ]);


-- ── Orphan sweep: rows pointing at players or events that no longer exist ───
-- Catches anything the teardown missed by a column it did not know about.

select 'player_game_stats' as tbl, count(*) as orphans
from public.player_game_stats s
where not exists (select 1 from public.players p where p.id::text = s.player_id::text)
union all
select 'parent_players', count(*)
from public.parent_players pp
where not exists (select 1 from public.players p where p.id::text = pp.player_id::text)
union all
select 'game_scores', count(*)
from public.game_scores g
where not exists (select 1 from public.events e where e.id::text = g.event_id::text);


-- ── Cleanup when you are done testing ───────────────────────────────────────
-- The audit rows from test deletions can stay, they are harmless, or:
--   delete from public.deleted_accounts_audit
--   where user_email = 'PASTE_THROWAWAY_EMAIL_HERE';
