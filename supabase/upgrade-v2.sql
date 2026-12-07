-- ─────────────────────────────────────────────────────────────────────────────
-- SqueveTrack: reminder server, part 2          run ONCE in Supabase → SQL Editor, AFTER setup.sql
-- Safe to run again. This file was missing from the repo: the app and sw.js call push_status and
-- push_snooze, and the live project already has them, but a fresh setup from the repo did not.
-- (Copied from the live project's definitions on 2026-12-07.)
-- ─────────────────────────────────────────────────────────────────────────────

-- Last time the sender ran (the app's Diagnostics screen reads this)
create table if not exists public.push_health (
  id       integer primary key,
  last_run timestamptz not null default now()
);
alter table public.push_health enable row level security;

-- Diagnostics: when did the sender last run, and when was this agent last sent something?
create or replace function public.push_status(p_agent text, p_endpoint text)
returns json language plpgsql security definer set search_path = public as $$
declare v_run timestamptz; v_sent timestamptz;
begin
  if not exists (select 1 from public.push_subscriptions where endpoint = p_endpoint and agent_id = p_agent) then
    raise exception 'unknown device';
  end if;
  select last_run into v_run from public.push_health where id = 1;
  select max(sent_at) into v_sent from public.push_sent where left(key, length(p_agent) + 1) = p_agent || '|';
  return json_build_object('last_run', v_run, 'last_sent', v_sent);
end $$;

-- "Snooze 15m" button on a notification (called from sw.js with the app closed)
create or replace function public.push_snooze(
  p_endpoint text, p_title text, p_body text, p_tag text, p_url text, p_mins integer default 15
) returns void language plpgsql security definer set search_path = public as $$
declare v_agent text; v_at bigint; v_item jsonb;
begin
  select agent_id into v_agent from public.push_subscriptions where endpoint = p_endpoint;
  if v_agent is null then raise exception 'unknown device'; end if;
  p_mins := least(greatest(coalesce(p_mins, 15), 1), 120);
  v_at   := (extract(epoch from now()) * 1000)::bigint + p_mins * 60000;
  v_item := jsonb_build_object(
    'k',     'sz-' || left(coalesce(p_tag, 'x'), 40) || '-' || v_at,
    'at',    v_at,
    'title', left(chr(9200) || ' ' || regexp_replace(coalesce(p_title, 'Reminder'), '^' || chr(9200) || ' ?', ''), 120),
    'body',  left(coalesce(p_body, ''), 300),
    'tag',   coalesce(p_tag, 'sq-reminder'),
    'url',   coalesce(p_url, '')
  );
  insert into public.push_schedule (agent_id, items, updated_at) values (v_agent, jsonb_build_array(v_item), now())
  on conflict (agent_id) do update
    set items = coalesce(public.push_schedule.items, '[]'::jsonb) || v_item, updated_at = now();
end $$;

revoke all on function public.push_status(text, text)                          from public;
revoke all on function public.push_snooze(text, text, text, text, text, integer) from public;
grant execute on function public.push_status(text, text)                          to anon, authenticated;
grant execute on function public.push_snooze(text, text, text, text, text, integer) to anon, authenticated;
