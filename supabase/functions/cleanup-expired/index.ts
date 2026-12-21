// ============================================================================
// WidgetSketch (Nouvella) - Edge Function: cleanup-expired
// ============================================================================
// Deletes expired rows from `encrypted_messages` (where expires_at <= now())
// and removes any linked encrypted blob objects from the private
// `encrypted-blobs` Storage bucket.
//
// Intended to be triggered periodically via Supabase Scheduled Functions /
// pg_cron / external cron with a shared `x-cron-secret` header.
// ============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { corsHeaders, jsonResponse } from "../_shared/cors.ts";

interface ExpiredMessageRow {
  id: string;
  storage_path: string | null;
}

const MAX_BATCH_SIZE = 500;

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const supabaseServiceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const expectedCronSecret = Deno.env.get("CLEANUP_CRON_SECRET");

  if (!supabaseUrl || !supabaseServiceRoleKey) {
    return jsonResponse({ error: "Server environment misconfigured" }, 500);
  }

  // Constant-time-like authorization check via shared secret or service role key
  const providedCronSecret = req.headers.get("x-cron-secret");
  const authHeader = req.headers.get("Authorization");
  const hasValidCronSecret =
    Boolean(expectedCronSecret) && providedCronSecret === expectedCronSecret;
  const hasServiceRoleBearer =
    authHeader === `Bearer ${supabaseServiceRoleKey}`;

  if (!hasValidCronSecret && !hasServiceRoleBearer) {
    return jsonResponse({ error: "Unauthorized cleanup invocation" }, 401);
  }

  const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey);
  const nowIso = new Date().toISOString();

  // 1. Fetch a bounded batch of expired messages
  const { data: expiredRows, error: fetchError } = await adminClient
    .from("encrypted_messages")
    .select("id, storage_path")
    .lte("expires_at", nowIso)
    .limit(MAX_BATCH_SIZE);

  if (fetchError) {
    return jsonResponse(
      { error: "Failed to query expired messages", detail: fetchError.message },
      500,
    );
  }

  const rows = (expiredRows ?? []) as ExpiredMessageRow[];
  if (rows.length === 0) {
    return jsonResponse({
      ok: true,
      deleted_messages: 0,
      deleted_blobs: 0,
      checked_at: nowIso,
    });
  }

  // 2. Remove associated encrypted blobs from private storage bucket
  const storagePaths = rows
    .map((r) => r.storage_path)
    .filter((p): p is string => Boolean(p));

  let deletedBlobs = 0;
  if (storagePaths.length > 0) {
    const { data: removed, error: storageError } = await adminClient.storage
      .from("encrypted-blobs")
      .remove(storagePaths);

    if (storageError) {
      // Log and continue only if safe; better to abort DB deletion so blobs aren't orphaned.
      return jsonResponse(
        {
          error: "Failed to remove expired storage blobs",
          detail: storageError.message,
        },
        500,
      );
    }
    deletedBlobs = removed?.length ?? storagePaths.length;
  }

  // 3. Delete expired database rows
  const idsToDelete = rows.map((r) => r.id);
  const { error: deleteError } = await adminClient
    .from("encrypted_messages")
    .delete()
    .in("id", idsToDelete);

  if (deleteError) {
    return jsonResponse(
      {
        error: "Failed to delete expired message rows",
        detail: deleteError.message,
      },
      500,
    );
  }

  return jsonResponse({
    ok: true,
    deleted_messages: idsToDelete.length,
    deleted_blobs: deletedBlobs,
    has_more: rows.length === MAX_BATCH_SIZE,
    checked_at: nowIso,
  });
});
