// ============================================================================
// WidgetSketch (Nouvella) - Edge Function: cleanup-expired
// ============================================================================
// Deletes expired rows from `encrypted_messages` and `circle_invites`
// (where expires_at <= now()) and safely removes unreferenced encrypted blob
// objects from the private `encrypted-blobs` Storage bucket.
//
// Intended to be triggered periodically via Supabase Scheduled Functions /
// pg_cron / external cron with a shared `x-cron-secret` header.
// ============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

interface ExpiredMessageRow {
  id: string;
  storage_path: string | null;
}

const MAX_BATCH_SIZE = 500;

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });
}

/**
 * Constant-time string comparison via SHA-256 hashing + full-buffer XOR
 * (avoids both length leaks and early-exit timing leaks).
 */
async function timingSafeEqualString(a: string, b: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [hashA, hashB] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  const bytesA = new Uint8Array(hashA);
  const bytesB = new Uint8Array(hashB);
  let diff = 0;
  for (let i = 0; i < bytesA.length; i++) {
    diff |= bytesA[i] ^ bytesB[i];
  }
  return diff === 0;
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const supabaseServiceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const expectedCronSecret = Deno.env.get("CLEANUP_CRON_SECRET");

  if (!supabaseUrl || !supabaseServiceRoleKey) {
    return jsonResponse({ error: "Server environment misconfigured" }, 500);
  }

  const providedCronSecret = req.headers.get("x-cron-secret");
  const authHeader = req.headers.get("Authorization");

  const hasValidCronSecret =
    Boolean(expectedCronSecret && providedCronSecret) &&
    (await timingSafeEqualString(providedCronSecret!, expectedCronSecret!));
  const hasServiceRoleBearer =
    Boolean(authHeader) &&
    (await timingSafeEqualString(authHeader!, `Bearer ${supabaseServiceRoleKey}`));

  if (!hasValidCronSecret && !hasServiceRoleBearer) {
    return jsonResponse({ error: "Unauthorized cleanup invocation" }, 401);
  }

  const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey);
  const nowIso = new Date().toISOString();

  // 1. Delete expired circle invites
  const { data: deletedInviteRows, error: invitesError } = await adminClient
    .from("circle_invites")
    .delete()
    .lte("expires_at", nowIso)
    .select("id");

  if (invitesError) {
    return jsonResponse(
      { error: "Failed to clean expired invites", detail: invitesError.message },
      500,
    );
  }
  const deletedInvites = deletedInviteRows?.length ?? 0;

  // 2. Fetch a bounded batch of expired messages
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
      deleted_invites: deletedInvites,
      has_more: false,
      checked_at: nowIso,
    });
  }

  // 3. Delete expired database rows first so remaining-reference checks below
  //    accurately detect shared blobs still referenced by other envelopes.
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

  // 4. Deduplicate storage paths and remove ONLY blobs no longer referenced
  //    by any remaining envelope (multiple recipients share one blob path).
  const candidatePaths = Array.from(
    new Set(
      rows
        .map((r) => r.storage_path)
        .filter((p): p is string => Boolean(p)),
    ),
  );

  let deletedBlobs = 0;
  if (candidatePaths.length > 0) {
    const { data: stillReferencedRows, error: refError } = await adminClient
      .from("encrypted_messages")
      .select("storage_path")
      .in("storage_path", candidatePaths);

    if (refError) {
      return jsonResponse(
        {
          error: "Deleted expired rows, but failed to verify shared blob references",
          detail: refError.message,
          deleted_messages: idsToDelete.length,
          deleted_invites: deletedInvites,
        },
        500,
      );
    }

    const stillReferenced = new Set(
      (stillReferencedRows ?? [])
        .map((r: { storage_path: string | null }) => r.storage_path)
        .filter((p): p is string => Boolean(p)),
    );
    const unreferencedPaths = candidatePaths.filter((p) => !stillReferenced.has(p));

    if (unreferencedPaths.length > 0) {
      const { data: removed, error: storageError } = await adminClient.storage
        .from("encrypted-blobs")
        .remove(unreferencedPaths);

      if (storageError) {
        return jsonResponse(
          {
            error: "Deleted expired rows, but failed to remove storage blobs",
            detail: storageError.message,
            deleted_messages: idsToDelete.length,
            deleted_invites: deletedInvites,
          },
          500,
        );
      }
      deletedBlobs = removed?.length ?? unreferencedPaths.length;
    }
  }

  return jsonResponse({
    ok: true,
    deleted_messages: idsToDelete.length,
    deleted_blobs: deletedBlobs,
    deleted_invites: deletedInvites,
    has_more: rows.length === MAX_BATCH_SIZE,
    checked_at: nowIso,
  });
});
