create table if not exists public.plant_events (
  id bigserial primary key,
  tenant_id uuid not null,
  block_id text not null check (block_id ~ '^bloque-(0[1-9]|1[0-9]|20)$'),
  os_surface text not null default 'NEXCODE OS',
  payload jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.plant_events enable row level security;
create policy tenant_isolation on public.plant_events
  for all using (tenant_id = (auth.jwt() ->> 'tenant_id')::uuid)
  with check (tenant_id = (auth.jwt() ->> 'tenant_id')::uuid);
