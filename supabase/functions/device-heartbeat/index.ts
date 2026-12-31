import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-device-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const VALID_STATUSES = new Set(["online", "offline", "error"]);

async function sha256Hex(value: string): Promise<string> {
  const data = new TextEncoder().encode(value);
  const hash = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(hash))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function timingSafeEqualHex(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return new Response(
      JSON.stringify({ error: "Method not allowed" }),
      { status: 405, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !serviceRoleKey) {
      return new Response(
        JSON.stringify({ error: "Server configuration missing" }),
        { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const deviceKey = (req.headers.get("x-device-key") ?? "").trim();
    if (deviceKey.length < 16) {
      return new Response(
        JSON.stringify({ error: "Missing or invalid X-Device-Key header" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const supabaseClient = createClient(supabaseUrl, serviceRoleKey);
    const keyPrefix = deviceKey.slice(0, 12);
    const providedHash = await sha256Hex(deviceKey);

    const { data: cred, error: credErr } = await supabaseClient
      .from("device_credential")
      .select("credential_id, device_id, token_hash, is_active, revoked_at, expires_at, device(device_code)")
      .eq("key_prefix", keyPrefix)
      .maybeSingle();

    if (credErr || !cred || !cred.is_active || cred.revoked_at) {
      return new Response(
        JSON.stringify({ error: "Unauthorized device credential" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (cred.expires_at && new Date(cred.expires_at).getTime() <= Date.now()) {
      return new Response(
        JSON.stringify({ error: "Device credential expired" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (!timingSafeEqualHex(providedHash, String(cred.token_hash))) {
      return new Response(
        JSON.stringify({ error: "Unauthorized device credential" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const body = await req.json();
    const { device_code, firmware_version, status, fault, dropped_events } = body ?? {};
    const boundDeviceCode = (cred.device as { device_code?: string } | null)?.device_code;

    if (!device_code || typeof device_code !== "string") {
      return new Response(
        JSON.stringify({ error: "device_code is required" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }
    if (!boundDeviceCode || device_code !== boundDeviceCode) {
      return new Response(
        JSON.stringify({ error: "Forbidden: credential does not match device_code" }),
        { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const normalizedStatus = typeof status === "string" ? status : "online";
    if (!VALID_STATUSES.has(normalizedStatus)) {
      return new Response(
        JSON.stringify({ error: "Invalid status value" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    const nowIso = new Date().toISOString();
    await supabaseClient
      .from("device_credential")
      .update({ last_used_at: nowIso })
      .eq("credential_id", cred.credential_id);

    const safeFirmware =
      typeof firmware_version === "string" && firmware_version.length <= 20
        ? firmware_version
        : undefined;

    const { data, error } = await supabaseClient
      .from("device")
      .update({
        last_seen_at: nowIso,
        status: normalizedStatus,
        firmware_version: safeFirmware,
        updated_at: nowIso,
      })
      .eq("device_id", cred.device_id)
      .select("device_id, device_code, status, firmware_version, last_seen_at");

    if (error || !data || data.length === 0) {
      return new Response(
        JSON.stringify({ error: "Failed to update device heartbeat" }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    return new Response(
      JSON.stringify({
        success: true,
        message: "Heartbeat acknowledged",
        device: data[0],
        telemetry_persisted: false,
        received_fault: fault ?? null,
        dropped_events: typeof dropped_events === "number" ? dropped_events : 0,
      }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  } catch {
    return new Response(
      JSON.stringify({ error: "Internal server error" }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
