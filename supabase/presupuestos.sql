-- =====================================================================
-- PRESUPUESTOS — banco de precios, presupuestos y datos de la empresa
-- Pegar entero en Supabase > SQL Editor > New query > Run.
-- Antes tiene que estar puesto panel_nube.sql: usa su lista de cuentas con permiso.
-- Se puede ejecutar más de una vez sin romper nada ni borrar datos.
--
-- Lleva precios, costes y datos de clientes: solo se ve entrando con correo y
-- contraseña, y con una cuenta que esté en panel_usuarios.
-- =====================================================================

-- Una fila por ficha: 'partida' (banco de precios), 'presupuesto' o 'ajustes'.
-- version sube en cada guardado, para que dos equipos no se pisen.
create table if not exists public.panel_fichas (
  tipo        text not null check (tipo in ('partida','presupuesto','ajustes')),
  id          text not null check (length(id) between 1 and 64),
  datos       jsonb not null check (jsonb_typeof(datos) = 'object'),
  version     int not null default 1,
  borrado     boolean not null default false,   -- no se borra nada de verdad
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  primary key (tipo, id)
);
-- Un número de presupuesto no se repite nunca, ni aunque se elimine el que lo tenía
create unique index if not exists panel_fichas_numero on public.panel_fichas ((datos->>'numero')) where tipo = 'presupuesto';
create unique index if not exists panel_fichas_codigo on public.panel_fichas ((datos->>'codigo')) where tipo = 'partida' and not borrado;

-- Todas las versiones anteriores, por si hay que volver atrás.
create table if not exists public.panel_fichas_historial (
  id        bigint generated always as identity primary key,
  tipo      text not null,
  ficha     text not null,
  version   int not null,
  datos     jsonb not null,
  borrado   boolean not null,
  guardado  timestamptz not null,
  archivado timestamptz not null default now()
);
create index if not exists panel_fichas_historial_idx on public.panel_fichas_historial (tipo, ficha, id desc);

alter table public.panel_fichas           enable row level security;
alter table public.panel_fichas_historial enable row level security;
revoke all on public.panel_fichas, public.panel_fichas_historial from public, anon, authenticated;

-- Leer: solo cuentas con permiso. Escribir: solo con la función de abajo.
grant select on public.panel_fichas to authenticated;
drop policy if exists panel_fichas_leer on public.panel_fichas;
create policy panel_fichas_leer on public.panel_fichas for select to authenticated using ((select public.panel_permitido()));

-- Mientras se escribe, el panel guarda cada pocos segundos: de cada ficha se
-- conservan las 30 últimas versiones y, más atrás, la primera de cada día.
create or replace function public.panel_fichas_archivar()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.panel_fichas_historial (tipo, ficha, version, datos, borrado, guardado)
  values (old.tipo, old.id, old.version, old.datos, old.borrado, old.actualizado);
  delete from public.panel_fichas_historial h
  where h.tipo = old.tipo and h.ficha = old.id
    and h.id not in (select id from public.panel_fichas_historial where tipo = old.tipo and ficha = old.id order by id desc limit 30)
    and h.id not in (select min(id) from public.panel_fichas_historial where tipo = old.tipo and ficha = old.id group by guardado::date);
  return null;
end $$;
drop trigger if exists panel_fichas_archivar on public.panel_fichas;
create trigger panel_fichas_archivar after update or delete on public.panel_fichas
  for each row execute function public.panel_fichas_archivar();

-- Guardar una ficha. p_version es la versión que el panel tenía (0 = nueva).
-- ok=false y motivo: 'repetido' (ese número o código ya existe) o
-- 'cambiado' (otro equipo guardó entretanto); en los dos casos no toca nada.
create or replace function public.panel_ficha_guardar(p_tipo text, p_id text, p_datos jsonb, p_version int, p_borrado boolean default false)
returns json language plpgsql security definer set search_path = '' as $$
declare v int;
begin
  if not public.panel_permitido() then raise exception 'Esta cuenta no tiene permiso.' using errcode = '42501'; end if;
  begin
    if p_version = 0 then
      insert into public.panel_fichas (tipo, id, datos, borrado) values (p_tipo, p_id, p_datos, p_borrado)
      on conflict (tipo, id) do nothing returning version into v;
    else
      update public.panel_fichas set datos = p_datos, borrado = p_borrado, version = version + 1, actualizado = now()
      where tipo = p_tipo and id = p_id and version = p_version returning version into v;
    end if;
  exception when unique_violation then
    return json_build_object('ok', false, 'motivo', 'repetido');
  end;
  if v is null then
    -- Puede ser este mismo guardado, que llegó pero cuya respuesta se perdió
    select version into v from public.panel_fichas
    where tipo = p_tipo and id = p_id and version = p_version + 1 and datos = p_datos and borrado = p_borrado;
  end if;
  if v is null then return json_build_object('ok', false, 'motivo', 'cambiado'); end if;
  return json_build_object('ok', true, 'version', v);
end $$;

revoke all on function public.panel_fichas_archivar(), public.panel_ficha_guardar(text, text, jsonb, int, boolean) from public, anon, authenticated;
grant execute on function public.panel_ficha_guardar(text, text, jsonb, int, boolean) to authenticated;

-- Último número de presupuesto usado en un año (2026-014 -> 14), contando los
-- eliminados, para que el siguiente no repita.
create or replace function public.panel_presupuesto_ultimo(p_anio text)
returns int language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.panel_permitido() then raise exception 'Esta cuenta no tiene permiso.' using errcode = '42501'; end if;
  return (select coalesce(max(substring(datos->>'numero' from '^[0-9]{4}-([0-9]{1,6})$')::int), 0)
    from public.panel_fichas where tipo = 'presupuesto' and datos->>'numero' like p_anio || '-%');
end $$;
revoke all on function public.panel_presupuesto_ultimo(text) from public, anon, authenticated;
grant execute on function public.panel_presupuesto_ultimo(text) to authenticated;
