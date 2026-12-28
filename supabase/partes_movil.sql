-- =====================================================================
-- PARTES DESDE EL MÓVIL — tablas y funciones
-- Pegar entero en Supabase > SQL Editor > New query > Run.
-- Se puede ejecutar más de una vez sin romper nada.
-- =====================================================================

create extension if not exists pgcrypto;

-- Trabajadores que usan la app del móvil (cada uno con su enlace personal)
create table if not exists public.trabajadores_app (
  id         uuid primary key default gen_random_uuid(),
  nombre     text not null,
  tipo       text not null default 'contratado' check (tipo in ('contratado','autonomo')),
  token      text not null unique default encode(gen_random_bytes(12), 'hex'),
  activo     boolean not null default true,
  creado     timestamptz not null default now()
);

-- Partes que envían los trabajadores. Quedan "pendiente" hasta que Daniela los revisa.
create table if not exists public.partes_trabajadores (
  id            bigint generated always as identity primary key,
  trabajador_id uuid not null references public.trabajadores_app(id) on delete cascade,
  trabajador    text not null,
  fecha         date not null,
  obra          text not null,
  hora_entrada  time not null,
  hora_salida   time not null,
  pausa_min     int  not null default 0,
  horas         numeric(5,2) not null,
  tareas        text,
  estado        text not null default 'pendiente' check (estado in ('pendiente','aprobado','descartado')),
  creado        timestamptz not null default now(),
  actualizado   timestamptz not null default now(),
  unique (trabajador_id, fecha, obra)
);
create index if not exists partes_trabajadores_fecha_idx on public.partes_trabajadores (fecha);

-- Móviles suscritos a los avisos
create table if not exists public.push_suscripciones (
  endpoint      text primary key,
  trabajador_id uuid not null references public.trabajadores_app(id) on delete cascade,
  p256dh        text not null,
  auth          text not null,
  creado        timestamptz not null default now()
);

-- Obras del panel. El panel guarda sus obras en el navegador de Daniela;
-- cada vez que se abre, copia aquí la lista para que el móvil la vea.
-- mostrar: null = automático (sale si tuvo partes en los últimos 4 meses o
-- aún no tiene ninguno), true = siempre, false = nunca (obra terminada).
create table if not exists public.obras_app (
  nombre        text primary key,
  tipo          text,
  ultima_fecha  date,
  mostrar       boolean,
  actualizado   timestamptz not null default now()
);

-- Ajustes internos (claves de los avisos). Sin políticas: solo el servidor
-- puede leerla. Las claves las genera la propia base de datos / la función,
-- así nadie tiene que copiarlas a mano.
create table if not exists public.ajustes_app (
  clave text primary key,
  valor text not null
);
insert into public.ajustes_app (clave, valor)
values ('cron_secret', encode(gen_random_bytes(16), 'hex'))
on conflict (clave) do nothing;

-- ---------------------------------------------------------------------
-- Permisos. El panel de Daniela usa la misma clave pública que ya usa
-- para partes_diarios, así que puede leer y gestionar estas tablas.
-- El móvil del trabajador NO toca las tablas directamente: solo usa las
-- funciones de abajo, que comprueban su enlace personal.
-- ---------------------------------------------------------------------
alter table public.trabajadores_app    enable row level security;
alter table public.partes_trabajadores enable row level security;
alter table public.push_suscripciones  enable row level security;
alter table public.obras_app           enable row level security;
alter table public.ajustes_app         enable row level security;

drop policy if exists panel_todo on public.trabajadores_app;
create policy panel_todo on public.trabajadores_app for all to anon, authenticated using (true) with check (true);
drop policy if exists panel_todo on public.partes_trabajadores;
create policy panel_todo on public.partes_trabajadores for all to anon, authenticated using (true) with check (true);
drop policy if exists panel_todo on public.obras_app;
create policy panel_todo on public.obras_app for all to anon, authenticated using (true) with check (true);
drop policy if exists panel_leer on public.push_suscripciones;
create policy panel_leer on public.push_suscripciones for select to anon, authenticated using (true);
drop policy if exists panel_borrar on public.push_suscripciones;
create policy panel_borrar on public.push_suscripciones for delete to anon, authenticated using (true);

-- ---------------------------------------------------------------------
-- Funciones que usa el móvil
-- ---------------------------------------------------------------------

-- Quién soy + mis partes de los últimos 7 días
create or replace function public.parte_identificar(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare t trabajadores_app;
begin
  select * into t from trabajadores_app where token = p_token and activo;
  if not found then return null; end if;
  return json_build_object(
    'nombre', t.nombre,
    'tipo', t.tipo,
    'partes', coalesce((
      select json_agg(json_build_object(
        'fecha', fecha, 'obra', obra,
        'entrada', to_char(hora_entrada, 'HH24:MI'), 'salida', to_char(hora_salida, 'HH24:MI'),
        'pausa', pausa_min, 'horas', horas, 'tareas', tareas, 'estado', estado)
        order by fecha desc, hora_entrada desc)
      from partes_trabajadores
      where trabajador_id = t.id and fecha >= current_date - 7), '[]'::json)
  );
end $$;

-- Lista de obras para el desplegable: las obras del panel (tabla obras_app)
-- que estén a la vista, las más recientes primero.
drop function if exists public.parte_obras();
create or replace function public.parte_obras()
returns setof text language sql security definer set search_path = public as $$
  select nombre from obras_app
  where coalesce(mostrar, ultima_fecha is null or ultima_fecha >= current_date - 120)
  order by ultima_fecha desc nulls first, nombre;
$$;

-- Enviar (o corregir) un parte
create or replace function public.parte_enviar(
  p_token text, p_fecha date, p_obra text,
  p_entrada time, p_salida time, p_pausa int, p_tareas text)
returns json language plpgsql security definer set search_path = public as $$
declare t trabajadores_app; v_horas numeric; v_estado text;
begin
  select * into t from trabajadores_app where token = p_token and activo;
  if not found then raise exception 'Enlace no válido. Pide uno nuevo a la oficina.'; end if;
  if p_fecha > current_date + 1 or p_fecha < current_date - 7 then
    raise exception 'Solo se pueden enviar partes de los últimos 7 días.';
  end if;
  if coalesce(trim(p_obra), '') = '' then raise exception 'Indica la obra.'; end if;
  if p_salida <= p_entrada then raise exception 'La hora de salida tiene que ser posterior a la de entrada.'; end if;
  v_horas := round((extract(epoch from (p_salida - p_entrada)) / 3600.0 - coalesce(p_pausa, 0) / 60.0)::numeric, 2);
  if v_horas <= 0 or v_horas > 16 then raise exception 'Las horas no cuadran (% h). Revisa entrada, salida y pausa.', v_horas; end if;

  select estado into v_estado from partes_trabajadores
    where trabajador_id = t.id and fecha = p_fecha and obra = trim(p_obra);
  if v_estado = 'aprobado' then
    raise exception 'Ese parte ya está revisado por la oficina. Si hay que cambiarlo, avisa a Daniela.';
  end if;

  insert into partes_trabajadores (trabajador_id, trabajador, fecha, obra, hora_entrada, hora_salida, pausa_min, horas, tareas)
  values (t.id, t.nombre, p_fecha, trim(p_obra), p_entrada, p_salida, coalesce(p_pausa, 0), v_horas, nullif(trim(p_tareas), ''))
  on conflict (trabajador_id, fecha, obra) do update set
    hora_entrada = excluded.hora_entrada, hora_salida = excluded.hora_salida,
    pausa_min = excluded.pausa_min, horas = excluded.horas, tareas = excluded.tareas,
    estado = 'pendiente', actualizado = now();
  return json_build_object('ok', true, 'horas', v_horas);
end $$;

-- Guardar el móvil para recibir avisos
create or replace function public.parte_suscribir(p_token text, p_endpoint text, p_p256dh text, p_auth text)
returns boolean language plpgsql security definer set search_path = public as $$
declare t trabajadores_app;
begin
  select * into t from trabajadores_app where token = p_token and activo;
  if not found then return false; end if;
  insert into push_suscripciones (endpoint, trabajador_id, p256dh, auth)
  values (p_endpoint, t.id, p_p256dh, p_auth)
  on conflict (endpoint) do update set trabajador_id = excluded.trabajador_id,
    p256dh = excluded.p256dh, auth = excluded.auth;
  return true;
end $$;

-- Clave pública de los avisos (la necesita el móvil para suscribirse)
create or replace function public.parte_clave_avisos()
returns text language sql security definer set search_path = public as $$
  select valor from ajustes_app where clave = 'vapid_publica';
$$;

grant execute on function public.parte_identificar(text) to anon, authenticated;
grant execute on function public.parte_clave_avisos() to anon, authenticated;
grant execute on function public.parte_obras() to anon, authenticated;
grant execute on function public.parte_enviar(text, date, text, time, time, int, text) to anon, authenticated;
grant execute on function public.parte_suscribir(text, text, text, text) to anon, authenticated;
