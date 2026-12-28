// Edge Function "aviso-partes"
// La llama cada hora el cron de Supabase. Solo hace algo a las 19:00 y 21:00
// (hora de Madrid), de lunes a viernes:
//   19:00 -> aviso a todos los que aún no han enviado el parte de hoy
//   21:00 -> segundo aviso solo a los que siguen sin enviarlo
// Para probar a mano: añadir ?probar=1 (manda el aviso ya, sin mirar la hora).
//
// No necesita secretos a mano: SUPABASE_URL y la clave secreta del servidor los
// pone Supabase; la clave del cron y las claves de los avisos (VAPID) se
// guardan en la tabla ajustes_app (las VAPID se crean solas la primera vez).
// Al desplegarla, desactivar "Verify JWT": se protege con x-cron-secret.

import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const HORAS_AVISO: Record<number, string> = {
  19: "¿Qué tal el día? Rellena tu parte: obra, horas y qué has hecho.",
  21: "Te falta el parte de hoy. Son 30 segundos 🙂",
};

function ahoraMadrid() {
  const partes = new Intl.DateTimeFormat("en-GB", {
    timeZone: "Europe/Madrid", year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", hour12: false, weekday: "short",
  }).formatToParts(new Date());
  const v = (t: string) => partes.find((p) => p.type === t)!.value;
  return {
    fecha: `${v("year")}-${v("month")}-${v("day")}`,
    hora: parseInt(v("hour"), 10) % 24,
    finde: ["Sat", "Sun"].includes(v("weekday")),
  };
}

Deno.serve(async (req) => {
  let claveServidor = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  try { claveServidor = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default || claveServidor; } catch (_) { /* usa la antigua */ }
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, claveServidor);
  const { data: filas } = await sb.from("ajustes_app").select("clave, valor");
  const aj = Object.fromEntries((filas ?? []).map((f) => [f.clave, f.valor]));
  if (!aj.cron_secret || req.headers.get("x-cron-secret") !== aj.cron_secret) {
    return new Response("No autorizado", { status: 401 });
  }
  if (!aj.vapid_publica || !aj.vapid_privada) {
    const k = webpush.generateVAPIDKeys();
    await sb.from("ajustes_app").upsert([
      { clave: "vapid_publica", valor: k.publicKey },
      { clave: "vapid_privada", valor: k.privateKey },
    ]);
    aj.vapid_publica = k.publicKey; aj.vapid_privada = k.privateKey;
  }

  const url = new URL(req.url);
  const probar = url.searchParams.get("probar") === "1";
  const { fecha, hora, finde } = ahoraMadrid();

  if (!probar && (finde || !HORAS_AVISO[hora])) {
    return Response.json({ enviado: 0, motivo: "fuera de horario", fecha, hora });
  }
  const texto = HORAS_AVISO[hora] ?? HORAS_AVISO[19];
  webpush.setVapidDetails("mailto:avisos@example.com", aj.vapid_publica, aj.vapid_privada);

  const { data: subs, error } = await sb
    .from("push_suscripciones")
    .select("endpoint, p256dh, auth, trabajador_id, trabajadores_app!inner(nombre, activo)")
    .eq("trabajadores_app.activo", true);
  if (error) return Response.json({ error: error.message }, { status: 500 });

  const { data: hechos } = await sb.from("partes_trabajadores").select("trabajador_id").eq("fecha", fecha);
  const yaEnviaron = new Set((hechos ?? []).map((h) => h.trabajador_id));

  let enviado = 0, borrados = 0;
  for (const s of subs ?? []) {
    if (yaEnviaron.has(s.trabajador_id)) continue;
    // deno-lint-ignore no-explicit-any
    const nombre = (s as any).trabajadores_app?.nombre?.split(" ")[0] ?? "";
    const payload = JSON.stringify({
      title: nombre ? `${nombre}, parte de hoy` : "Parte de hoy",
      body: texto,
    });
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3 * 3600 });
      enviado++;
    } catch (e) {
      // 404/410 = el móvil ya no acepta avisos (app borrada o permiso quitado)
      // deno-lint-ignore no-explicit-any
      const code = (e as any)?.statusCode;
      if (code === 404 || code === 410) {
        await sb.from("push_suscripciones").delete().eq("endpoint", s.endpoint);
        borrados++;
      } else console.error("push error", code, String(e));
    }
  }
  return Response.json({ enviado, borrados, fecha, hora });
});
