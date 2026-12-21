-- =====================================================================
-- AVISO DE LAS 19:00 — programa la llamada a la función "aviso-partes"
-- Antes: Database > Extensions > activar "pg_cron" y "pg_net".
-- Cambia PON_AQUI_EL_CRON_SECRET por el mismo valor que guardaste en
-- Edge Functions > Secrets > CRON_SECRET. Luego Run.
-- Se llama cada hora en punto; la función solo avisa a las 19:00 y 21:00
-- (hora de Madrid, de lunes a viernes), así no hay que tocar nada con el
-- cambio de hora.
-- =====================================================================
select cron.unschedule('aviso-partes') where exists (select 1 from cron.job where jobname = 'aviso-partes');
select cron.schedule('aviso-partes', '0 * * * *', $$
  select net.http_post(
    url := 'https://avfwftpcbclojjhmrilp.supabase.co/functions/v1/aviso-partes',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', 'PON_AQUI_EL_CRON_SECRET'),
    body := '{}'::jsonb
  );
$$);
