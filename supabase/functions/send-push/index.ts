import * as webpush from "jsr:@negrel/webpush@0.5.0";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
function b64url(bytes: Uint8Array) {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}
function enc(value: string) { return b64url(new TextEncoder().encode(value)); }
async function firebaseAccessToken(service: any) {
  const now = Math.floor(Date.now() / 1000);
  const header = enc(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = enc(JSON.stringify({
    iss: service.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now, exp: now + 3600,
  }));
  const unsigned = header + "." + claims;
  const pem = String(service.private_key).replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
  const keyBytes = Uint8Array.from(atob(pem), c => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", keyBytes, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned)));
  const assertion = unsigned + "." + b64url(signature);
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }),
  });
  const result = await response.json();
  if (!response.ok || !result.access_token) throw new Error("Firebase OAuth token request failed");
  return result.access_token as string;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "Authentication required" }, 401);
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const userClient = createClient(url, anon, { global: { headers: { Authorization: "Bearer " + token } }, auth: { persistSession: false } });
    const { data: userData, error: userError } = await userClient.auth.getUser(token);
    if (userError || !userData.user) return json({ error: "Invalid session" }, 401);

    const body = await req.json();
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    let activity: any = null;

    if (body.event_id !== undefined && body.event_id !== null) {
      if (!Number.isSafeInteger(Number(body.event_id))) throw new Error("Invalid activity id");
      const { data, error } = await admin
        .from("together_activity").select("id,relationship_id,actor_id,actor_name,message")
        .eq("id", Number(body.event_id)).maybeSingle();
      if (error || !data) throw new Error("Activity not found");
      if (data.actor_id !== userData.user.id) return json({ error: "Not allowed" }, 403);
      activity = data;
    } else {
      const eventType = String(body.event_type || "");
      const message = String(body.message || "updated Together").slice(0, 160);
      if (!["banner_changed", "relationship_updated"].includes(eventType)) {
        throw new Error("Unsupported Together notification event");
      }
      const { data: member, error: memberError } = await admin
        .from("together_members").select("relationship_id,display_name")
        .eq("user_id", userData.user.id).maybeSingle();
      if (memberError || !member?.relationship_id) throw new Error("Connect this phone to your shared relationship first");
      const { data: created, error: insertError } = await admin
        .from("together_activity")
        .insert({
          relationship_id: member.relationship_id,
          actor_id: userData.user.id,
          actor_name: member.display_name || "Your partner",
          event_type: eventType,
          message,
        })
        .select("id,relationship_id,actor_id,actor_name,message")
        .single();
      if (insertError || !created) throw new Error("Could not record the partner update: " + (insertError?.message || "database insert failed"));
      activity = created;
    }

    let webSent = 0, webExpired = 0, webFailed = 0, webDevicesCount = 0;
    const rawKeys = Deno.env.get("VAPID_KEYS_JSON");
    const subject = Deno.env.get("VAPID_SUBJECT");
    if (rawKeys && subject) {
      const vapidKeys = await webpush.importVapidKeys(JSON.parse(rawKeys), { extractable: false });
      const appServer = await webpush.ApplicationServer.new({ contactInformation: subject, vapidKeys });
      const { data: devices, error } = await admin.from("together_push_subscriptions")
        .select("id,user_id,subscription").eq("relationship_id", activity.relationship_id).neq("user_id", activity.actor_id);
      if (error) throw error;
      webDevicesCount = (devices || []).length;
      for (const device of devices || []) {
        try {
          await appServer.subscribe(device.subscription).pushTextMessage(JSON.stringify({
            title: "Together update", body: activity.actor_name + " " + activity.message,
            url: "./", tag: "together-" + activity.id,
          }), { urgency: webpush.Urgency.High, ttl: 86400, topic: "together-" + activity.id });
          webSent++;
        } catch (error) {
          const status = (error as any)?.response?.status;
          if (status === 404 || status === 410) {
            await admin.from("together_push_subscriptions").delete().eq("id", device.id);
            webExpired++;
          } else webFailed++;
        }
      }
    }

    let fcmSent = 0, fcmExpired = 0, fcmFailed = 0, fcmDevicesCount = 0;
    const rawService = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
    if (rawService) {
      const service = JSON.parse(rawService);
      const projectId = service.project_id;
      if (!projectId || !service.client_email || !service.private_key) throw new Error("Firebase service account secret is incomplete");
      const { data: devices, error } = await admin.from("together_fcm_tokens")
        .select("id,token").eq("relationship_id", activity.relationship_id).neq("user_id", activity.actor_id);
      if (error) throw error;
      fcmDevicesCount = (devices || []).length;
      if ((devices || []).length) {
        const accessToken = await firebaseAccessToken(service);
        for (const device of devices || []) {
          const response = await fetch("https://fcm.googleapis.com/v1/projects/" + encodeURIComponent(projectId) + "/messages:send", {
            method: "POST",
            headers: { "Authorization": "Bearer " + accessToken, "Content-Type": "application/json" },
            body: JSON.stringify({ message: {
              token: device.token,
              notification: { title: "Together update", body: activity.actor_name + " " + activity.message },
              data: { url: "./", activity_id: String(activity.id) },
              android: { priority: "HIGH", notification: { channel_id: "default", tag: "together-" + activity.id } },
            } }),
          });
          if (response.ok) fcmSent++;
          else {
            const detail = await response.text();
            if (detail.includes("UNREGISTERED") || detail.includes("NOT_FOUND")) {
              await admin.from("together_fcm_tokens").delete().eq("id", device.id);
              fcmExpired++;
            } else fcmFailed++;
          }
        }
      }
    }
    return json({
      ok: true,
      activity_id: activity.id,
      devices: { web: webDevicesCount, fcm: fcmDevicesCount },
      web: { sent: webSent, expired: webExpired, failed: webFailed },
      fcm: { sent: fcmSent, expired: fcmExpired, failed: fcmFailed },
    });
  } catch (error) {
    return json({ error: (error as any)?.message || "Push failed" }, 400);
  }
});
