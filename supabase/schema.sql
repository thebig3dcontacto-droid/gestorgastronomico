-- ============================================================
-- Tanda — esquema Supabase (Postgres)
-- Correr una sola vez en el SQL editor del proyecto Supabase.
-- Cada tabla tiene RLS habilitada: un usuario solo puede leer/
-- escribir sus propias filas (user_id = auth.uid()).
-- ============================================================

-- ------------------------------------------------------------
-- 1. TABLAS
-- ------------------------------------------------------------

create table if not exists ingredientes (
  id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  nombre text not null,
  unidad text not null,
  costo numeric not null default 0,
  costo_anterior numeric,
  fecha_anterior date,
  primary key (id, user_id)
);

create table if not exists costos_indirectos (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  energia numeric not null default 0,
  equipamiento numeric not null default 0,
  mano_obra numeric not null default 0,
  limpieza numeric not null default 0,
  presentacion numeric not null default 0
);

create table if not exists productos (
  id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  nombre text not null,
  categoria text,
  tipo text not null check (tipo in ('receta','manual')),
  multiplicador numeric not null default 1,
  precio_publicado numeric not null default 0,
  costo_manual numeric,
  primary key (id, user_id)
);

create table if not exists producto_ingredientes (
  producto_id text not null,
  ingrediente_id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cantidad numeric not null,
  orden int not null default 0,
  primary key (producto_id, ingrediente_id, user_id)
);

create table if not exists tandas (
  id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  nombre text not null,
  estado text not null,
  fecha_apertura date,
  fecha_cierre date,
  primary key (id, user_id)
);

create table if not exists pedidos (
  id uuid primary key default gen_random_uuid(),
  tanda_id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  cliente text not null,
  producto_id text not null,
  cantidad int not null default 1,
  precio numeric not null default 0,
  pagado boolean not null default false,
  entregado boolean not null default false,
  orden int not null default 0
);

create table if not exists stock_productos (
  producto_id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  hecho int not null default 0,
  reservado int not null default 0,
  primary key (producto_id, user_id)
);

create table if not exists caja (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha date not null,
  detalle text not null,
  categoria text,
  tipo text not null check (tipo in ('ingreso','egreso')),
  monto numeric not null default 0,
  orden int not null default 0
);

create table if not exists tickets (
  id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  fecha date,
  comercio text,
  total numeric not null default 0,
  primary key (id, user_id)
);

create table if not exists ticket_lineas (
  id uuid primary key default gen_random_uuid(),
  ticket_id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  ing_id text,
  nombre text,
  cantidad numeric,
  unidad text,
  precio_total numeric
);

-- ------------------------------------------------------------
-- 2. ROW LEVEL SECURITY — un usuario solo ve/edita lo suyo
-- ------------------------------------------------------------

do $$
declare
  t text;
begin
  for t in select unnest(array[
    'ingredientes','costos_indirectos','productos','producto_ingredientes',
    'tandas','pedidos','stock_productos','caja','tickets','ticket_lineas'
  ])
  loop
    execute format('alter table %I enable row level security;', t);
    execute format('drop policy if exists "propio_usuario" on %I;', t);
    execute format(
      'create policy "propio_usuario" on %I for all using (user_id = auth.uid()) with check (user_id = auth.uid());',
      t
    );
  end loop;
end $$;

-- ------------------------------------------------------------
-- 3. RPC — reemplazo completo del estado del usuario en una
--    sola transacción (mismo patrón que hoy hace guardarEstado()
--    contra localStorage, pero atómico y server-side).
-- ------------------------------------------------------------

create or replace function sync_estado(payload jsonb)
returns void
language plpgsql
security invoker
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'no autenticado';
  end if;

  delete from ingredientes where user_id = uid;
  insert into ingredientes (id, user_id, nombre, unidad, costo, costo_anterior, fecha_anterior)
  select x.id, uid, x.nombre, x.unidad, x.costo, x.costo_anterior, x.fecha_anterior
  from jsonb_to_recordset(coalesce(payload->'ingredientes','[]'::jsonb)) as x(
    id text, nombre text, unidad text, costo numeric, costo_anterior numeric, fecha_anterior date
  );

  delete from costos_indirectos where user_id = uid;
  insert into costos_indirectos (user_id, energia, equipamiento, mano_obra, limpieza, presentacion)
  select uid, x.energia, x.equipamiento, x.mano_obra, x.limpieza, x.presentacion
  from jsonb_to_record(coalesce(payload->'costos_indirectos','{}'::jsonb)) as x(
    energia numeric, equipamiento numeric, mano_obra numeric, limpieza numeric, presentacion numeric
  );

  delete from productos where user_id = uid;
  insert into productos (id, user_id, nombre, categoria, tipo, multiplicador, precio_publicado, costo_manual)
  select x.id, uid, x.nombre, x.categoria, x.tipo, x.multiplicador, x.precio_publicado, x.costo_manual
  from jsonb_to_recordset(coalesce(payload->'productos','[]'::jsonb)) as x(
    id text, nombre text, categoria text, tipo text, multiplicador numeric, precio_publicado numeric, costo_manual numeric
  );

  delete from producto_ingredientes where user_id = uid;
  insert into producto_ingredientes (producto_id, ingrediente_id, user_id, cantidad, orden)
  select x.producto_id, x.ingrediente_id, uid, x.cantidad, x.orden
  from jsonb_to_recordset(coalesce(payload->'producto_ingredientes','[]'::jsonb)) as x(
    producto_id text, ingrediente_id text, cantidad numeric, orden int
  );

  delete from tandas where user_id = uid;
  insert into tandas (id, user_id, nombre, estado, fecha_apertura, fecha_cierre)
  select x.id, uid, x.nombre, x.estado, x.fecha_apertura, x.fecha_cierre
  from jsonb_to_recordset(coalesce(payload->'tandas','[]'::jsonb)) as x(
    id text, nombre text, estado text, fecha_apertura date, fecha_cierre date
  );

  delete from pedidos where user_id = uid;
  insert into pedidos (tanda_id, user_id, cliente, producto_id, cantidad, precio, pagado, entregado, orden)
  select x.tanda_id, uid, x.cliente, x.producto_id, x.cantidad, x.precio, x.pagado, x.entregado, x.orden
  from jsonb_to_recordset(coalesce(payload->'pedidos','[]'::jsonb)) as x(
    tanda_id text, cliente text, producto_id text, cantidad int, precio numeric, pagado boolean, entregado boolean, orden int
  );

  delete from stock_productos where user_id = uid;
  insert into stock_productos (producto_id, user_id, hecho, reservado)
  select x.producto_id, uid, x.hecho, x.reservado
  from jsonb_to_recordset(coalesce(payload->'stock_productos','[]'::jsonb)) as x(
    producto_id text, hecho int, reservado int
  );

  delete from caja where user_id = uid;
  insert into caja (user_id, fecha, detalle, categoria, tipo, monto, orden)
  select uid, x.fecha, x.detalle, x.categoria, x.tipo, x.monto, x.orden
  from jsonb_to_recordset(coalesce(payload->'caja','[]'::jsonb)) as x(
    fecha date, detalle text, categoria text, tipo text, monto numeric, orden int
  );

  delete from tickets where user_id = uid;
  insert into tickets (id, user_id, fecha, comercio, total)
  select x.id, uid, x.fecha, x.comercio, x.total
  from jsonb_to_recordset(coalesce(payload->'tickets','[]'::jsonb)) as x(
    id text, fecha date, comercio text, total numeric
  );

  delete from ticket_lineas where user_id = uid;
  insert into ticket_lineas (ticket_id, user_id, ing_id, nombre, cantidad, unidad, precio_total)
  select x.ticket_id, uid, x.ing_id, x.nombre, x.cantidad, x.unidad, x.precio_total
  from jsonb_to_recordset(coalesce(payload->'ticket_lineas','[]'::jsonb)) as x(
    ticket_id text, ing_id text, nombre text, cantidad numeric, unidad text, precio_total numeric
  );
end;
$$;

grant execute on function sync_estado(jsonb) to authenticated;