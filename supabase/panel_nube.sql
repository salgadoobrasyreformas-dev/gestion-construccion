-- =====================================================================
-- DATOS DEL PANEL EN LA NUBE — obras, tarifas, cobros, pagos, facturas y banco
-- Pegar entero en Supabase > SQL Editor > New query > Run.
-- Se puede ejecutar más de una vez sin romper nada ni borrar datos.
--
-- A diferencia de partes_diarios, aquí NO basta con la clave pública de la
-- web: hay que entrar con correo y contraseña, y además la cuenta tiene que
-- estar en panel_usuarios (aunque alguien se registre por su cuenta, no ve nada).
-- =====================================================================

-- Cuentas con permiso. Solo se cambia desde el SQL Editor (ver el final).
create table if not exists public.panel_usuarios (
  user_id uuid primary key references auth.users(id) on delete cascade,
  creado  timestamptz not null default now()
);

-- Una fila por bloque: cada mes ("2026-12"), "config" y "trabajadores_extra".
-- version sube en cada guardado, para que dos equipos no se pisen.
create table if not exists public.panel_datos (
  clave       text primary key check (clave ~ '^[0-9]{4}-[0-9]{2}$' or clave in ('config','trabajadores_extra')),
  datos       jsonb not null check (jsonb_typeof(datos) = 'object'),
  version     int not null default 1,
  actualizado timestamptz not null default now()
);

-- Copias anteriores, por si hay que volver atrás.
create table if not exists public.panel_datos_historial (
  id       bigint generated always as identity primary key,
  clave    text not null,
  version  int not null,
  datos    jsonb not null,
  guardado timestamptz not null,             -- cuándo se había guardado esa versión
  archivado timestamptz not null default now()
);
create index if not exists panel_historial_idx on public.panel_datos_historial (clave, id desc);

alter table public.panel_usuarios        enable row level security;
alter table public.panel_datos           enable row level security;
alter table public.panel_datos_historial enable row level security;
revoke all on public.panel_usuarios, public.panel_datos, public.panel_datos_historial from public, anon, authenticated;

-- ¿La cuenta que ha entrado tiene permiso?
create or replace function public.panel_permitido()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.panel_usuarios where user_id = (select auth.uid()));
$$;

-- Leer: solo cuentas con permiso. Escribir: solo con las funciones de abajo.
grant select on public.panel_datos to authenticated;
drop policy if exists panel_leer on public.panel_datos;
create policy panel_leer on public.panel_datos for select to authenticated using ((select public.panel_permitido()));

-- Cada vez que una fila cambia o se borra, la versión anterior va al historial.
-- Se conservan las 50 últimas de cada bloque y, más atrás, una por día durante un año.
create or replace function public.panel_archivar()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.panel_datos_historial (clave, version, datos, guardado)
  values (old.clave, old.version, old.datos, old.actualizado);
  delete from public.panel_datos_historial h
  where h.clave = old.clave
    and h.id not in (select id from public.panel_datos_historial where clave = old.clave order by id desc limit 50)
    and (h.archivado < now() - interval '1 year'
      or h.id not in (select min(id) from public.panel_datos_historial where clave = old.clave group by archivado::date));
  return null;
end $$;
drop trigger if exists panel_archivar on public.panel_datos;
create trigger panel_archivar after update or delete on public.panel_datos
  for each row execute function public.panel_archivar();

-- Guardar un bloque. p_version es la versión que el panel tenía (0 = no existía).
-- Si otro equipo guardó entretanto devuelve ok=false y no toca nada.
create or replace function public.panel_guardar(p_clave text, p_datos jsonb, p_version int)
returns json language plpgsql security definer set search_path = '' as $$
declare v int;
begin
  if not public.panel_permitido() then raise exception 'Esta cuenta no tiene permiso.' using errcode = '42501'; end if;
  if p_version = 0 then
    insert into public.panel_datos (clave, datos) values (p_clave, p_datos)
    on conflict (clave) do nothing returning version into v;
  else
    update public.panel_datos set datos = p_datos, version = version + 1, actualizado = now()
    where clave = p_clave and version = p_version returning version into v;
  end if;
  return json_build_object('ok', v is not null, 'version', v);
end $$;

-- Primer traspaso: sube todo de una vez (o todo o nada).
-- Si ya hay datos solo sigue con p_reemplazar = true, y lo que había va al historial.
create or replace function public.panel_importar(p_datos jsonb, p_reemplazar boolean)
returns json language plpgsql security definer set search_path = '' as $$
begin
  if not public.panel_permitido() then raise exception 'Esta cuenta no tiene permiso.' using errcode = '42501'; end if;
  if jsonb_typeof(p_datos) is distinct from 'object' or p_datos = '{}'::jsonb then raise exception 'No hay datos que subir.'; end if;
  lock table public.panel_datos in exclusive mode;
  if exists (select 1 from public.panel_datos) and p_reemplazar is not true then
    return json_build_object('ok', false);
  end if;
  delete from public.panel_datos where not (p_datos ? clave);
  insert into public.panel_datos as d (clave, datos)
  select key, value from jsonb_each(p_datos)
  on conflict (clave) do update set datos = excluded.datos, version = d.version + 1, actualizado = now();
  return json_build_object('ok', true);
end $$;

revoke all on function public.panel_permitido(), public.panel_archivar(),
  public.panel_guardar(text, jsonb, int), public.panel_importar(jsonb, boolean) from public, anon, authenticated;
grant execute on function public.panel_permitido(), public.panel_guardar(text, jsonb, int),
  public.panel_importar(jsonb, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- DAR PERMISO A LA CUENTA (una sola vez, después de crear el usuario en
-- Authentication > Users > Add user). Escribe el correo y ejecútalo aparte:
--
--   insert into public.panel_usuarios (user_id)
--   select id from auth.users where lower(email) = lower('CORREO')
--   on conflict do nothing;
--
-- VER O RECUPERAR una copia anterior de un mes:
--   select id, version, guardado from public.panel_datos_historial where clave = '2026-12' order by id desc;
--   update public.panel_datos set version = version + 1, actualizado = now(),
--     datos = (select datos from public.panel_datos_historial where id = 123) where clave = '2026-12';
-- ---------------------------------------------------------------------
