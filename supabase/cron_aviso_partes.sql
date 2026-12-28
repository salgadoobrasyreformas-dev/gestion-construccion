-- =====================================================================
-- AVISO DE LAS 19:00 — programa la llamada a la función "aviso-partes"
-- Antes: Database > Extensions > activar "pg_cron" y "pg_net".
-- Se llama cada hora en punto; la función solo avisa a las 19:00 y 21:00
-- (hora de Madrid, de lunes a viernes), así no hay que tocar nada con el
-- cambio de hora. La clave secreta se lee de ajustes_app, no se escribe aquí.
-- =====================================================================
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.unschedule('aviso-partes') where exists (select 1 from cron.job where jobname = 'aviso-partes');
select cron.schedule('aviso-partes', '0 * * * *', $$
  select net.http_post(
    url := 'https://avfwftpcbclojjhmrilp.supabase.co/functions/v1/aviso-partes',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-cron-secret', (select valor from public.ajustes_app where clave = 'cron_secret')),
    body := '{}'::jsonb
  );
$$);

-- Primera llamada ahora: crea las claves de los avisos (no manda nada fuera de horario)
select net.http_post(
  url := 'https://avfwftpcbclojjhmrilp.supabase.co/functions/v1/aviso-partes',
  headers := jsonb_build_object('Content-Type', 'application/json',
    'x-cron-secret', (select valor from public.ajustes_app where clave = 'cron_secret')),
  body := '{}'::jsonb
);
