-- Recycle bin (zonicme), applied to the live database on 21 Dec 2026.
-- Anything an admin removes is copied here first and kept for 30 days.
-- The app calls recycle_put(table, ids) just before a removal; recycle_restore(id)
-- puts the record back exactly as it was; recycle_list() feeds the admin screen.
-- An hourly job sends the super admin a note 3 days before a copy expires.
-- This file is the record of what was applied. The notice key is not kept in the repo.
create schema if not exists recycle;
create sequence if not exists recycle.batch_seq;
create table if not exists recycle.settings (
id boolean primary key default true check (id),
app text not null,
admin_url text not null,
retention_days integer not null default 30,
notice_days integer not null default 3,
notice_url text,
notice_key text,
member_scope text,
tables text[] not null default '{}'
);
create table if not exists recycle.bin (
id bigint generated always as identity primary key,
source_table text not null,
record_id text,
label text,
record jsonb not null,
relinks jsonb,
direct boolean not null default true,
batch bigint not null,
scope_id text,
removed_by uuid,
removed_by_role text,
removed_at timestamptz not null default now(),
purge_after timestamptz not null,
owner_notified_at timestamptz,
notice_request_id bigint,
notice_requested_at timestamptz,
restored_at timestamptz,
restored_by uuid,
cancelled_at timestamptz,
expired_at timestamptz
);
create index if not exists bin_open_idx on recycle.bin (removed_at desc) where restored_at is null and cancelled_at is null and expired_at is null;
create index if not exists bin_batch_idx on recycle.bin (batch);
create table if not exists recycle.selftest (at timestamptz not null default now(), report text);
alter table recycle.settings enable row level security;
alter table recycle.bin enable row level security;
alter table recycle.selftest enable row level security;
create or replace function recycle.put_row(p_rel regclass, j jsonb, p_direct boolean, p_batch bigint, p_by uuid, p_role text, p_scope text, p_days int, p_depth int) returns int
language plpgsql security definer set search_path = public, recycle as $fn$
declare fk record; v_ids jsonb; v_rel jsonb := null; kid jsonb; n int := 1; v_n int;
begin
if p_depth > 6 then return 0; end if;
v_n := coalesce(nullif(current_setting('recycle.n', true), ''), '0')::int + 1;
perform set_config('recycle.n', v_n::text, true);
if v_n > 20000 then raise exception 'too many records to copy at once'; end if;
if p_direct then
for fk in
select c.conrelid::regclass::text as child, a.attname::text as col, ra.attname::text as refcol
from pg_constraint c
join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
join pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
where c.contype = 'f' and c.confrelid = p_rel and c.confdeltype = 'n' and array_length(c.conkey, 1) = 1
and exists (select 1 from pg_attribute i where i.attrelid = c.conrelid and i.attname = 'id' and i.atttypid <> 0)
loop
execute format('select jsonb_agg(x.id::text) from %s x where x.%I::text = $1', fk.child, fk.col) into v_ids using j->>fk.refcol;
if v_ids is not null then
v_rel := coalesce(v_rel, '[]'::jsonb) || jsonb_build_object('t', fk.child, 'c', fk.col, 'k', fk.refcol, 'ids', v_ids);
end if;
end loop;
end if;
insert into recycle.bin (source_table, record_id, label, record, relinks, direct, batch, scope_id, removed_by, removed_by_role, purge_after)
values ((select relname::text from pg_class where oid = p_rel), j->>'id',
left(coalesce(nullif(j->>'title', ''), nullif(j->>'name', ''), nullif(j->>'business_name', ''), nullif(j->>'full_name', ''), nullif(j->>'artist_name', ''),
nullif(j->>'display_name', ''), nullif(j->>'label', ''), nullif(j->>'headline', ''), nullif(j->>'question', ''), nullif(j->>'email', ''), nullif(j->>'slug', ''),
nullif(j->>'code', ''), j->>'id', 'Record'), 200),
j, v_rel, p_direct, p_batch, p_scope, p_by, p_role, now() + make_interval(days => p_days));
for fk in
select c.conrelid as rel, c.conrelid::regclass::text as child, a.attname::text as col, ra.attname::text as refcol
from pg_constraint c
join pg_class k on k.oid = c.conrelid and k.relnamespace = 'public'::regnamespace
join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
join pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
where c.contype = 'f' and c.confrelid = p_rel and c.confdeltype = 'c' and array_length(c.conkey, 1) = 1
loop
for kid in execute format('select to_jsonb(x) from %s x where x.%I::text = $1', fk.child, fk.col) using j->>fk.refcol loop
n := n + recycle.put_row(fk.rel, kid, false, p_batch, p_by, p_role, p_scope, p_days, p_depth + 1);
end loop;
end loop;
return n;
end $fn$;
create or replace function recycle.put(p_table text, p_ids text[], p_by uuid, p_role text, p_member boolean) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare s recycle.settings; rel regclass; j jsonb; v_batch bigint; n int := 0; m int := 0; v_scope text;
begin
select * into s from recycle.settings limit 1;
if s.app is null or not (p_table = any (s.tables)) then return jsonb_build_object('ok', false, 'message', 'This kind of record is not covered by the recycle bin.'); end if;
rel := to_regclass(format('public.%I', p_table));
if rel is null or not exists (select 1 from pg_attribute i where i.attrelid = rel and i.attname = 'id' and i.atttypid <> 0) then
return jsonb_build_object('ok', false, 'message', 'This kind of record is not covered by the recycle bin.');
end if;
v_batch := nextval('recycle.batch_seq');
for j in execute format('select to_jsonb(x) from %s x where $1 is null or x.id::text = any ($1)', rel) using p_ids loop
v_scope := case when s.member_scope is not null then public.recycle_scope(p_table, j) end;
if p_member and not (v_scope is not null and public.recycle_member_can(v_scope)) then continue; end if;
n := n + recycle.put_row(rel, j, true, v_batch, p_by, p_role, v_scope, s.retention_days, 0);
m := m + 1;
end loop;
return jsonb_build_object('ok', m > 0 or p_ids is null or cardinality(p_ids) = 0, 'batch', v_batch, 'records', m, 'copied', n);
end $fn$;
create or replace function recycle.restore_one(p_id bigint, p_by uuid) returns text
language plpgsql security definer set search_path = public, recycle as $fn$
declare x recycle.bin; cols text; rl jsonb; t regclass; held boolean := false;
begin
select * into x from recycle.bin where id = p_id and restored_at is null and cancelled_at is null and expired_at is null for update;
if x.id is null then return 'gone'; end if;
t := to_regclass(format('public.%I', x.source_table));
if t is null then return 'The place this record lived no longer exists.'; end if;
begin
select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into cols
from pg_attribute a where a.attrelid = t and a.attnum > 0 and a.atttypid <> 0 and a.attgenerated = '';
perform set_config('lock_timeout', '4s', true);
begin execute format('alter table %s disable trigger user', t); held := true; exception when others then held := false; end;
execute format('insert into %s (%s) overriding system value select %s from jsonb_populate_record(null::%s, $1)', t, cols, cols, t) using x.record;
if held then execute format('alter table %s enable trigger user', t); end if;
if x.relinks is not null then
for rl in select * from jsonb_array_elements(x.relinks) loop
begin
execute format('update %s c set %I = (select (jsonb_populate_record(null::%s, $1)).%I) where c.id::text in (select jsonb_array_elements_text($2)) and c.%I is null',
rl->>'t', rl->>'c', t, rl->>'k', rl->>'c') using x.record, rl->'ids';
exception when others then null;
end;
end loop;
end if;
update recycle.bin set restored_at = now(), restored_by = p_by where id = x.id;
return 'ok';
exception
when unique_violation then return 'This record is still there, or another one has taken its place, so it was not put back.';
when foreign_key_violation then return 'This belongs to something else that was removed. Restore that first.';
when lock_not_available then return 'The site is busy. Please try again in a moment.';
when others then return 'This record could not be put back as it was.';
end;
end $fn$;
create or replace function recycle.restore_batch(p_id bigint, p_all boolean, p_by uuid) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare r recycle.bin; x record; n int := 0; msg text := null; res text;
begin
select * into r from recycle.bin where id = p_id and restored_at is null and cancelled_at is null and expired_at is null;
if r.id is null then return jsonb_build_object('ok', false, 'restored', 0, 'message', 'That item is no longer in the recycle bin.'); end if;
for x in select b.id from recycle.bin b
where b.restored_at is null and b.cancelled_at is null and b.expired_at is null and b.batch = r.batch and (b.id = r.id or not b.direct or p_all)
order by (b.id = r.id) desc, b.id
loop
res := recycle.restore_one(x.id, p_by);
if res = 'ok' then n := n + 1;
elsif x.id = r.id then msg := res; exit;
end if;
end loop;
return jsonb_build_object('ok', msg is null and n > 0, 'restored', n, 'message', msg);
end $fn$;
create or replace function recycle.list_internal(p_admin boolean, p_owner boolean) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare s recycle.settings; v_items jsonb; c record; v_there boolean;
begin
select * into s from recycle.settings limit 1;
for c in select b.id, b.batch, b.source_table, b.record_id from recycle.bin b
where b.restored_at is null and b.cancelled_at is null and b.expired_at is null and b.direct and b.removed_at < now() - interval '40 seconds' and b.record_id is not null
order by b.removed_at desc limit 400 loop
begin
execute format('select exists (select 1 from public.%I x where x.id::text = $1)', c.source_table) into v_there using c.record_id;
exception when others then v_there := false;
end;
if v_there then
update recycle.bin set cancelled_at = now() where id = c.id;
update recycle.bin set cancelled_at = now() where batch = c.batch and not direct and cancelled_at is null
and not exists (select 1 from recycle.bin o where o.batch = c.batch and o.direct and o.cancelled_at is null and o.restored_at is null);
end if;
end loop;
if p_owner then
update recycle.bin set owner_notified_at = now()
where restored_at is null and cancelled_at is null and expired_at is null and owner_notified_at is null and purge_after <= now() + make_interval(days => s.notice_days);
end if;
select coalesce(jsonb_agg(to_jsonb(q) order by q.removed_at desc, q.id desc), '[]'::jsonb) into v_items from (
select b.id, b.source_table, b.label, b.removed_at, b.purge_after,
greatest(0, ceil(extract(epoch from (b.purge_after - now())) / 86400.0))::int as days_left,
(b.purge_after <= now() + make_interval(days => s.notice_days)) as due,
(select u.email::text from auth.users u where u.id = b.removed_by) as removed_by_email,
b.removed_by_role,
(select count(*) from recycle.bin k where k.batch = b.batch and k.restored_at is null and k.cancelled_at is null and k.expired_at is null and not k.direct)::int as linked,
(select count(*) from recycle.bin k where k.batch = b.batch and k.restored_at is null and k.cancelled_at is null and k.expired_at is null and k.direct and k.id <> b.id)::int as together
from recycle.bin b
where b.restored_at is null and b.cancelled_at is null and b.expired_at is null and b.direct
and (p_admin or (b.scope_id is not null and public.recycle_member_can(b.scope_id)))
order by b.removed_at desc, b.id desc limit 300) q;
return jsonb_build_object('ok', true, 'retention_days', s.retention_days, 'notice_days', s.notice_days, 'is_owner', p_owner, 'is_admin', p_admin, 'items', v_items);
end $fn$;
create or replace function recycle.keep_internal(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare r recycle.bin; s recycle.settings;
begin
select * into s from recycle.settings limit 1;
select * into r from recycle.bin where id = p_id and restored_at is null and cancelled_at is null and expired_at is null;
if r.id is null then return jsonb_build_object('ok', false, 'message', 'That item is no longer in the recycle bin.'); end if;
update recycle.bin set purge_after = now() + make_interval(days => s.retention_days), owner_notified_at = null, notice_request_id = null, notice_requested_at = null
where restored_at is null and cancelled_at is null and expired_at is null and batch = r.batch and (id = r.id or not direct);
return jsonb_build_object('ok', true, 'days', s.retention_days);
end $fn$;
create or replace function recycle.tick() returns void
language plpgsql security definer set search_path = public, recycle as $fn$
declare s recycle.settings; n int; first_due timestamptz; rid bigint; q record;
begin
select * into s from recycle.settings limit 1;
if s.app is null then return; end if;
if to_regclass('net._http_response') is not null then
for q in select distinct b.notice_request_id as rid from recycle.bin b
where b.restored_at is null and b.cancelled_at is null and b.expired_at is null and b.owner_notified_at is null and b.notice_request_id is not null loop
if exists (select 1 from net._http_response r where r.id = q.rid and r.status_code = 200 and r.content like '%"ok":true%') then
update recycle.bin set owner_notified_at = now() where notice_request_id = q.rid and owner_notified_at is null;
elsif exists (select 1 from net._http_response r where r.id = q.rid)
or exists (select 1 from recycle.bin b2 where b2.notice_request_id = q.rid and b2.notice_requested_at < now() - interval '3 hours') then
update recycle.bin set notice_request_id = null where notice_request_id = q.rid and owner_notified_at is null;
end if;
end loop;
if s.notice_url is not null then
select count(*) filter (where direct), min(purge_after) into n, first_due from recycle.bin
where restored_at is null and cancelled_at is null and expired_at is null and owner_notified_at is null and notice_request_id is null
and purge_after <= now() + make_interval(days => s.notice_days)
and (notice_requested_at is null or notice_requested_at < now() - interval '20 hours');
if n > 0 then
execute 'select net.http_post(url := $1, headers := $2, body := $3, timeout_milliseconds := 15000)' into rid
using s.notice_url, jsonb_build_object('Content-Type', 'application/json', 'x-notice-key', s.notice_key),
jsonb_build_object('app', s.app, 'count', n, 'first_date', to_char(greatest(first_due, now() + make_interval(days => s.notice_days)) at time zone 'Africa/Lagos', 'FMDD Mon YYYY'), 'admin_url', s.admin_url);
update recycle.bin set notice_request_id = rid, notice_requested_at = now()
where restored_at is null and cancelled_at is null and expired_at is null and owner_notified_at is null and notice_request_id is null
and purge_after <= now() + make_interval(days => s.notice_days)
and (notice_requested_at is null or notice_requested_at < now() - interval '20 hours');
end if;
end if;
end if;
update recycle.bin set expired_at = now(), record = '{}'::jsonb, relinks = null, label = null
where restored_at is null and cancelled_at is null and expired_at is null and purge_after <= now()
and owner_notified_at is not null and owner_notified_at <= now() - make_interval(days => s.notice_days);
update recycle.bin set record = '{}'::jsonb, relinks = null, label = null
where record <> '{}'::jsonb and (restored_at < now() - interval '30 days' or cancelled_at < now() - interval '1 day');
end $fn$;
create or replace function public.recycle_put(p_table text, p_ids text[], p_actor uuid default null) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare v_role text := coalesce(nullif(auth.role(), ''), session_user::text); s recycle.settings;
begin
if v_role not in ('authenticated', 'anon') then return recycle.put(p_table, p_ids, p_actor, v_role, false); end if;
if auth.uid() is null then return jsonb_build_object('ok', false, 'message', 'Please sign in first.'); end if;
select * into s from recycle.settings limit 1;
if coalesce(public.recycle_is_admin(), false) then
if p_ids is null and not coalesce(public.recycle_is_owner(), false) then return jsonb_build_object('ok', false, 'message', 'Only the super admin can remove everything at once.'); end if;
return recycle.put(p_table, p_ids, auth.uid(), v_role, false);
end if;
if s.member_scope is not null and p_ids is not null then return recycle.put(p_table, p_ids, auth.uid(), v_role, true); end if;
return jsonb_build_object('ok', false, 'message', 'Only an administrator can do this.');
end $fn$;
create or replace function public.recycle_list() returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare v_admin boolean := coalesce(public.recycle_is_admin(), false); s recycle.settings;
begin
select * into s from recycle.settings limit 1;
if auth.uid() is null or (not v_admin and s.member_scope is null) then return jsonb_build_object('ok', false, 'items', '[]'::jsonb); end if;
return recycle.list_internal(v_admin, v_admin and coalesce(public.recycle_is_owner(), false));
end $fn$;
create or replace function public.recycle_restore(p_id bigint, p_all boolean default false) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare r recycle.bin;
begin
select * into r from recycle.bin where id = p_id and restored_at is null and cancelled_at is null and expired_at is null;
if r.id is null then return jsonb_build_object('ok', false, 'message', 'That item is no longer in the recycle bin.'); end if;
if auth.uid() is null or not (coalesce(public.recycle_is_admin(), false) or (r.scope_id is not null and public.recycle_member_can(r.scope_id))) then
return jsonb_build_object('ok', false, 'message', 'Only an administrator can restore this.');
end if;
return recycle.restore_batch(p_id, coalesce(p_all, false), auth.uid());
end $fn$;
create or replace function public.recycle_keep(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public, recycle as $fn$
declare r recycle.bin;
begin
select * into r from recycle.bin where id = p_id and restored_at is null and cancelled_at is null and expired_at is null;
if r.id is null then return jsonb_build_object('ok', false, 'message', 'That item is no longer in the recycle bin.'); end if;
if auth.uid() is null or not (coalesce(public.recycle_is_admin(), false) or (r.scope_id is not null and public.recycle_member_can(r.scope_id))) then
return jsonb_build_object('ok', false, 'message', 'Only an administrator can do this.');
end if;
return recycle.keep_internal(p_id);
end $fn$;
insert into recycle.settings (id, app, admin_url, notice_url, notice_key, member_scope, tables)
values (true, 'ZonicMe', 'https://zonicme.com.ng/admin.html', 'https://xmsglatdkdypnalvhevx.supabase.co/functions/v1/recycle-notice', '<kept in the database only>', null, array['reward_brands', 'reward_campaigns', 'reward_rules', 'reward_gifts', 'reward_badges', 'reward_apps', 'reward_brand_members', 'reward_brand_app_links', 'outreach_campaigns', 'outreach_campaign_targets', 'outreach_leads', 'outreach_contexts', 'outreach_suppressions', 'desk_items', 'desk_notebook', 'hub_people'])
on conflict (id) do update set app = excluded.app, admin_url = excluded.admin_url, notice_url = excluded.notice_url, notice_key = excluded.notice_key, member_scope = excluded.member_scope, tables = excluded.tables;
create or replace function public.recycle_is_admin() returns boolean language sql stable security definer set search_path = public as $fn$ select coalesce((public.is_owner_or_super() or coalesce((select (to_jsonb(p)->'roles') ?| array['admin','super_admin','owner'] from public.profiles p where p.id = auth.uid()), false)), false) $fn$;
create or replace function public.recycle_is_owner() returns boolean language sql stable security definer set search_path = public as $fn$ select coalesce((public.is_owner_or_super()), false) $fn$;
create or replace function public.recycle_member_can(p_scope text) returns boolean language sql stable security definer set search_path = public as $fn$ select false $fn$;
create or replace function public.recycle_scope(p_table text, j jsonb) returns text language sql stable security definer set search_path = public as $fn$ select null::text $fn$;
select cron.schedule('recycle-bin-hourly', '23 * * * *', 'select recycle.tick()');
