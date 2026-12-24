// ============================================================================
// WidgetSketch (Nouvella) - Edge Function: push-notify
// ============================================================================
// Triggers silent/content-free push notifications (APNs / FCM) after an
// encrypted envelope has been uploaded to `encrypted_messages`.
//
// E2EE GUARANTEE:
// Push payloads MUST NEVER contain plaintext messages, drawing previews, or
// sender display names. Only minimal wakeup metadata (e.g. circle_id, message_id)
// is transmitted so the client fetches & decrypts locally.
// ============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { corsHeaders, jsonResponse } from "../_shared/cors.ts";

interface PushNotifyRequest {
  circle_id: string;
  message_id: string;
  sender_device_id: string;
}

interface DeviceRow {
  id: string;
  user_id: string;
  platform: "ios" | "android";
  push_provider: "apns" | "fcm" | null;
  push_token: string | null;
}

interface FanoutResult {
  device_id: string;
  platform: "ios" | "android";
  status: "stubbed" | "skipped_no_token" | "failed";
  detail?: string;
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const supabaseServiceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!supabaseUrl || !supabaseAnonKey || !supabaseServiceRoleKey) {
    return jsonResponse({ error: "Server environment misconfigured" }, 500);
  }

  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) {
    return jsonResponse({ error: "Missing or invalid Authorization header" }, 401);
  }

  let payload: PushNotifyRequest;
  try {
    payload = await req.json();
  } catch {
    return jsonResponse({ error: "Invalid JSON payload" }, 400);
  }

  if (
    !UUID_REGEX.test(payload.circle_id ?? "") ||
    !UUID_REGEX.test(payload.message_id ?? "") ||
    !UUID_REGEX.test(payload.sender_device_id ?? "")
  ) {
    return jsonResponse(
      { error: "circle_id, message_id, and sender_device_id must be valid UUIDs" },
      400,
    );
  }

  // 1. Verify caller identity using their JWT (respects RLS)
  const userClient = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: authHeader } },
  });

  const {
    data: { user },
    error: authError,
  } = await userClient.auth.getUser();

  if (authError || !user) {
    return jsonResponse({ error: "Unauthorized" }, 401);
  }

  // 2. Verify caller owns sender_device_id and belongs to circle_id
  const { data: senderDevice, error: deviceError } = await userClient
    .from("devices")
    .select("id")
    .eq("id", payload.sender_device_id)
    .eq("user_id", user.id)
    .maybeSingle();

  if (deviceError || !senderDevice) {
    return jsonResponse({ error: "Forbidden: sender device not owned by caller" }, 403);
  }

  const { data: membership, error: memberError } = await userClient
    .from("circle_members")
    .select("circle_id")
    .eq("circle_id", payload.circle_id)
    .eq("user_id", user.id)
    .maybeSingle();

  if (memberError || !membership) {
    return jsonResponse({ error: "Forbidden: caller is not a member of circle" }, 403);
  }

  // Verify the referenced encrypted envelope actually exists, is non-expired
  // (enforced via RLS SELECT policy), and was sent by caller's device in this circle.
  const { data: messageRow, error: messageError } = await userClient
    .from("encrypted_messages")
    .select("id")
    .eq("id", payload.message_id)
    .eq("circle_id", payload.circle_id)
    .eq("sender_device_id", payload.sender_device_id)
    .maybeSingle();

  if (messageError || !messageRow) {
    return jsonResponse(
      { error: "Forbidden: message not found or not sent by caller device" },
      403,
    );
  }

  // 3. Use service_role client to resolve recipient devices (devices table is owner-only under RLS)
  const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey);

  const { data: members, error: membersErr } = await adminClient
    .from("circle_members")
    .select("user_id")
    .eq("circle_id", payload.circle_id);

  if (membersErr || !members) {
    return jsonResponse({ error: "Failed to load circle members" }, 500);
  }

  const memberUserIds = members.map((m: { user_id: string }) => m.user_id);

  const { data: targetDevices, error: devicesErr } = await adminClient
    .from("devices")
    .select("id, user_id, platform, push_provider, push_token")
    .in("user_id", memberUserIds)
    .neq("id", payload.sender_device_id);

  if (devicesErr) {
    return jsonResponse({ error: "Failed to load recipient devices" }, 500);
  }

  const results: FanoutResult[] = [];
  for (const device of (targetDevices ?? []) as DeviceRow[]) {
    if (!device.push_token || !device.push_provider) {
      results.push({
        device_id: device.id,
        platform: device.platform,
        status: "skipped_no_token",
      });
      continue;
    }

    if (device.push_provider === "apns") {
      const res = await sendApnsSilentPushStub(device.push_token, payload);
      results.push({
        device_id: device.id,
        platform: device.platform,
        ...res,
      });
    } else if (device.push_provider === "fcm") {
      const res = await sendFcmDataPushStub(device.push_token, payload);
      results.push({
        device_id: device.id,
        platform: device.platform,
        ...res,
      });
    }
  }

  return jsonResponse({
    ok: true,
    notified_count: results.filter((r) => r.status === "stubbed").length,
    results,
  });
});

async function sendApnsSilentPushStub(
  _deviceToken: string,
  _payload: PushNotifyRequest,
): Promise<{ status: "stubbed" | "failed"; detail: string }> {
  // TODO(apns): Implement HTTP/2 APNs delivery using an ES256-signed JWT.
  // Required secrets (set via `supabase secrets set`):
  //   - APNS_TEAM_ID
  //   - APNS_KEY_ID
  //   - APNS_BUNDLE_ID (e.g. de.konradstrg.nouvella)
  //   - APNS_PRIVATE_KEY_P8 (PEM-encoded .p8 key)
  //   - APNS_USE_SANDBOX ("true" | "false")
  //
  // IMPORTANT:
  // - Use `apns-push-type: background` and `apns-priority: 5` with
  //   `{ "aps": { "content-available": 1 }, "circle_id": ..., "message_id": ... }`
  //   (or a Notification Service Extension for encrypted alerts).
  // - Never include plaintext message content in the APNs payload.
  // - Account for iOS silent push throttling (max ~2-3/hour in background).
  const configured = Boolean(
    Deno.env.get("APNS_TEAM_ID") &&
      Deno.env.get("APNS_KEY_ID") &&
      Deno.env.get("APNS_PRIVATE_KEY_P8"),
  );
  return {
    status: "stubbed",
    detail: configured
      ? "APNs secrets present; HTTP/2 JWT sender TODO"
      : "APNs secrets not configured (stub mode)",
  };
}

async function sendFcmDataPushStub(
  _fcmToken: string,
  _payload: PushNotifyRequest,
): Promise<{ status: "stubbed" | "failed"; detail: string }> {
  // TODO(fcm): Implement FCM HTTP v1 API delivery using a Google OAuth2
  // service account access token.
  // Required secrets (set via `supabase secrets set`):
  //   - FCM_PROJECT_ID
  //   - FCM_SERVICE_ACCOUNT_JSON (or client_email + private_key)
  //
  // IMPORTANT:
  // - Send a data-only message (`message.data`) with `circle_id` & `message_id`
  //   so Android wakes a background worker to fetch, decrypt, and update the
  //   Glance widget without leaking plaintext through Google servers.
  const configured = Boolean(
    Deno.env.get("FCM_PROJECT_ID") && Deno.env.get("FCM_SERVICE_ACCOUNT_JSON"),
  );
  return {
    status: "stubbed",
    detail: configured
      ? "FCM v1 secrets present; OAuth2 sender TODO"
      : "FCM v1 secrets not configured (stub mode)",
  };
}
