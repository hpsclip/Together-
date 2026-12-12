import * as webpush from "jsr:@negrel/webpush@0.5.0";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "https://hpsclip.github.io",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405, headers: cors });

  try {
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token) return new Response(JSON.stringify({ error: "Authentication required" }), { status: 401, headers: { ...cors, "Content-Type": "application/json" } });

    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const userClient = createClient(url, anon, { global: { headers: { Authorization: "Bearer " + token } }, auth: { persistSession: false } });
    const { data: userData, error: userError } = await userClient.auth.getUser(token);
    if (userError || !userData.user) return new Response(JSON.stringify({ error: "Invalid session" }), { status: 401, headers: { ...cors, "Content-Type": "application/json" } });

    const { event_id } = await req.json();
    if (!Number.isSafeInteger(Number(event_id))) throw new Error("Invalid activity id");
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    const { data: activity, error: activityError } = await admin
      .from("together_activity").select("id,relationship_id,actor_id,actor_name,message")
      .eq("id", Number(event_id)).maybeSingle();
    if (activityError || !activity) throw new Error("Activity not found");
    if (activity.actor_id !== userData.user.id) return new Response(JSON.stringify({ error: "Not allowed" }), { status: 403, headers: { ...cors, "Content-Type": "application/json" } });

    const rawKeys = Deno.env.get("VAPID_KEYS_JSON");
    const subject = Deno.env.get("VAPID_SUBJECT");
    if (!rawKeys || !subject) throw new Error("Push server secrets are not configured");
    const vapidKeys = await webpush.importVapidKeys(JSON.parse(rawKeys), { extractable: false });
    const appServer = await webpush.ApplicationServer.new({ contactInformation: subject, vapidKeys });

    const { data: devices, error: devicesError } = await admin
      .from("together_push_subscriptions").select("id,user_id,endpoint,subscription")
      .eq("relationship_id", activity.relationship_id).neq("user_id", activity.actor_id);
    if (devicesError) throw devicesError;

    let sent = 0, expired = 0, failed = 0;
    for (const device of devices || []) {
      try {
        await appServer.subscribe(device.subscription).pushTextMessage(JSON.stringify({
          title: "Together update",
          body: activity.actor_name + " " + activity.message,
          url: "./",
          tag: "together-" + activity.id
        }), { urgency: webpush.Urgency.High, ttl: 86400, topic: "together-" + activity.id });
        sent++;
      } catch (error) {
        const status = error?.response?.status;
        if (status === 404 || status === 410) {
          await admin.from("together_push_subscriptions").delete().eq("id", device.id);
          expired++;
        } else failed++;
      }
    }
    return new Response(JSON.stringify({ ok: true, sent, expired, failed }), { headers: { ...cors, "Content-Type": "application/json" } });
  } catch (error) {
    return new Response(JSON.stringify({ error: error?.message || "Push failed" }), { status: 400, headers: { ...cors, "Content-Type": "application/json" } });
  }
});
