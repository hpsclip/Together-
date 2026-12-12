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
function decodeB64Url(value: string): Uint8Array {
  const normalized = value.trim().replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - normalized.length % 4) % 4);
  return Uint8Array.from(atob(padded), c => c.charCodeAt(0));
}
function importSeparateVapidSecrets(publicValue: string, privateValue: string) {
  const publicBytes = decodeB64Url(publicValue);
  const privateBytes = decodeB64Url(privateValue);
  if (publicBytes.length !== 65 || publicBytes[0] !== 4) {
    throw new Error("VAPID_PUBLIC_KEY must be a base64url-encoded uncompressed P-256 public key");
  }
  if (privateBytes.length !== 32) {
    throw new Error("VAPID_PRIVATE_KEY must be a base64url-encoded 32-byte P-256 private key");
  }
  const x = b64url(publicBytes.slice(1, 33));
  const y = b64url(publicBytes.slice(33, 65));
  const d = b64url(privateBytes);
  return {
    publicKey: { kty: "EC", crv: "P-256", x, y, ext: true },
    privateKey: { kty: "EC", crv: "P-256", x, y, d, ext: true, key_ops: ["sign"] },
  };
}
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

    const { event_id } = await req.json();
    if (!Number.isSafeInteger(Number(event_id))) throw new Error("Invalid activity id");
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    const { data: activity, error: activityError } = await admin
      .from("together_activity").select("id,relationship_id,actor_id,actor_name,message")
      .eq("id", Number(event_id)).maybeSingle();
    if (activityError || !activity) throw new Error("Activity not found");
    if (activity.actor_id !== userData.user.id) return json({ error: "Not allowed" }, 403);

    let webSent = 0, webExpired = 0, webFailed = 0;
    const rawKeys = Deno.env.get("VAPID_KEYS_JSON");
    const publicVapidKey = Deno.env.get("VAPID_PUBLIC_KEY");
    const privateVapidKey = Deno.env.get("VAPID_PRIVATE_KEY");
    const subject = Deno.env.get("VAPID_SUBJECT");
    if (subject && (rawKeys || (publicVapidKey && privateVapidKey))) {
      // Prefer the existing JSON format when present; otherwise use the separate
      // public/private secrets already configured in Supabase.
      const exportedKeys = rawKeys
        ? JSON.parse(rawKeys)
        : importSeparateVapidSecrets(publicVapidKey!, privateVapidKey!);
      const vapidKeys = await webpush.importVapidKeys(exportedKeys, { extractable: false });
      const appServer = await webpush.ApplicationServer.new({ contactInformation: subject, vapidKeys });
      const { data: devices, error } = await admin.from("together_push_subscriptions")
        .select("id,user_id,subscription").eq("relationship_id", activity.relationship_id).neq("user_id", activity.actor_id);
      if (error) throw error;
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

    let fcmSent = 0, fcmExpired = 0, fcmFailed = 0;
    const rawService = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
    if (rawService) {
      const service = JSON.parse(rawService);
      const projectId = service.project_id;
      if (!projectId || !service.client_email || !service.private_key) throw new Error("Firebase service account secret is incomplete");
      const { data: devices, error } = await admin.from("together_fcm_tokens")
        .select("id,token").eq("relationship_id", activity.relationship_id).neq("user_id", activity.actor_id);
      if (error) throw error;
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
    return json({ ok: true, web: { sent: webSent, expired: webExpired, failed: webFailed }, fcm: { sent: fcmSent, expired: fcmExpired, failed: fcmFailed } });
  } catch (error) {
    return json({ error: (error as any)?.message || "Push failed" }, 400);
  }
});
