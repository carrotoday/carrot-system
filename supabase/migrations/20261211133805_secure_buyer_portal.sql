-- carrot-system secure schema and RPC migration
-- Based on Group-Buy-Management-System upstream snapshot c237f00b4720a4ff69aeb6bc13abe1d90dd6fabc
create table if not exists public.leader_data (
  user_id uuid primary key references auth.users(id) on delete cascade,
  query_key text unique,
  group_data jsonb not null default '[]'::jsonb,
  image_data jsonb not null default '{}'::jsonb,
  revision bigint not null default 1,
  updated_at timestamptz not null default now(),
  constraint leader_data_group_array check (jsonb_typeof(group_data) = 'array'),
  constraint leader_data_image_object check (jsonb_typeof(image_data) = 'object')
);
alter table public.leader_data enable row level security;
revoke all on table public.leader_data from anon, public;
grant select, insert, update, delete on table public.leader_data to authenticated;
drop policy if exists leader_owner_select on public.leader_data;
drop policy if exists leader_owner_insert on public.leader_data;
drop policy if exists leader_owner_update on public.leader_data;
drop policy if exists leader_owner_delete on public.leader_data;
create policy leader_owner_select on public.leader_data for select to authenticated using ((select auth.uid()) = user_id);
create policy leader_owner_insert on public.leader_data for insert to authenticated with check ((select auth.uid()) = user_id);
create policy leader_owner_update on public.leader_data for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy leader_owner_delete on public.leader_data for delete to authenticated using ((select auth.uid()) = user_id);
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated;
alter default privileges for role postgres revoke execute on functions from public;
alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated;
alter default privileges for role postgres in schema private revoke execute on functions from anon, authenticated;

[object Object]

revoke execute on function private._buyer_portal_read(text,text) from public;
revoke execute on function private._buyer_rank(text,text) from public;
revoke execute on function private._buyer_portal_write(text,text,text,jsonb) from public;
revoke execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
revoke execute on function private._leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function private._buyer_portal_read(text,text) to anon, authenticated;
grant execute on function private._buyer_rank(text,text) to anon, authenticated;
grant execute on function private._buyer_portal_write(text,text,text,jsonb) to anon, authenticated;
grant execute on function private._leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
grant execute on function private._leader_manage_shipping_request(text,text,text,text) to authenticated;
revoke execute on function public.buyer_portal_read(text,text) from public;
revoke execute on function public.buyer_rank_read(text,text) from public;
revoke execute on function public.buyer_portal_write(text,text,text,jsonb) from public;
revoke execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) from public, anon;
revoke execute on function public.leader_manage_shipping_request(text,text,text,text) from public, anon;
grant execute on function public.buyer_portal_read(text,text) to anon, authenticated;
grant execute on function public.buyer_rank_read(text,text) to anon, authenticated;
grant execute on function public.buyer_portal_write(text,text,text,jsonb) to anon, authenticated;
grant execute on function public.leader_save_data(jsonb,jsonb,boolean,boolean,bigint) to authenticated;
grant execute on function public.leader_manage_shipping_request(text,text,text,text) to authenticated;
