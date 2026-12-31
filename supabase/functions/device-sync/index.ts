import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-device-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const VALID_EVENT_TYPES = new Set(["target_hit", "wrong_step", "timeout"]);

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
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !serviceRoleKey) {
      return new Response(JSON.stringify({ error: "Server configuration missing" }), {
        status: 503,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const deviceKey = (req.headers.get("x-device-key") ?? "").trim();
    if (deviceKey.length < 16) {
      return new Response(JSON.stringify({ error: "Missing or invalid X-Device-Key" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const supabase = createClient(supabaseUrl, serviceRoleKey);
    const keyPrefix = deviceKey.slice(0, 12);
    const providedHash = await sha256Hex(deviceKey);

    const { data: cred, error: credErr } = await supabase
      .from("device_credential")
      .select("credential_id, device_id, token_hash, is_active, revoked_at, expires_at")
      .eq("key_prefix", keyPrefix)
      .maybeSingle();

    if (credErr || !cred || !cred.is_active || cred.revoked_at) {
      return new Response(JSON.stringify({ error: "Unauthorized device credential" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (cred.expires_at && new Date(cred.expires_at).getTime() <= Date.now()) {
      return new Response(JSON.stringify({ error: "Device credential expired" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (!timingSafeEqualHex(providedHash, String(cred.token_hash))) {
      return new Response(JSON.stringify({ error: "Unauthorized device credential" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    await supabase
      .from("device_credential")
      .update({ last_used_at: new Date().toISOString() })
      .eq("credential_id", cred.credential_id);

    const body = await req.json();
    const action = body?.action;

    if (action === "poll_session") {
      const { data, error } = await supabase
        .from("training_session")
        .select("session_id, user_id, device_id, mode_id, session_status, created_at, training_mode(mode_name), session_config(*, layout(*, tile_position(*)))")
        .eq("device_id", cred.device_id)
        .eq("session_status", "waiting")
        .order("created_at", { ascending: true })
        .limit(1)
        .maybeSingle();

      if (error) {
        return new Response(JSON.stringify({ error: "Failed to poll session" }), {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      return new Response(JSON.stringify({ session: data ?? null }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const sessionId = body?.session_id;
    if (typeof sessionId !== "number" || !Number.isInteger(sessionId) || sessionId <= 0) {
      return new Response(JSON.stringify({ error: "Valid session_id is required" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const { data: session, error: sessErr } = await supabase
      .from("training_session")
      .select("session_id, device_id, session_status, session_config(layout_id)")
      .eq("session_id", sessionId)
      .maybeSingle();

    if (sessErr || !session) {
      return new Response(JSON.stringify({ error: "Session not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (session.device_id !== cred.device_id) {
      return new Response(JSON.stringify({ error: "Forbidden: session belongs to another device" }), {
        status: 403,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (action === "start_session") {
      if (session.session_status !== "waiting") {
        return new Response(JSON.stringify({ error: "Session cannot be started from current state" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      const { error } = await supabase
        .from("training_session")
        .update({ session_status: "running", started_at: new Date().toISOString() })
        .eq("session_id", sessionId)
        .eq("device_id", cred.device_id)
        .eq("session_status", "waiting");
      if (error) {
        return new Response(JSON.stringify({ error: "Failed to start session" }), {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      return new Response(JSON.stringify({ success: true, session_status: "running" }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (action === "record_step") {
      if (session.session_status !== "running") {
        return new Response(JSON.stringify({ error: "Session is not running" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      const { position_id, step_number, event_type, is_correct, reaction_time_ms, event_at } = body;
      if (
        !Number.isInteger(position_id) ||
        !Number.isInteger(step_number) ||
        step_number <= 0 ||
        !VALID_EVENT_TYPES.has(event_type) ||
        typeof is_correct !== "boolean"
      ) {
        return new Response(JSON.stringify({ error: "Invalid step payload" }), {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const layoutId = (session.session_config as { layout_id?: number } | null)?.layout_id;
      if (layoutId) {
        const { data: pos } = await supabase
          .from("tile_position")
          .select("position_id")
          .eq("position_id", position_id)
          .eq("layout_id", layoutId)
          .maybeSingle();
        if (!pos) {
          return new Response(JSON.stringify({ error: "position_id does not belong to session layout" }), {
            status: 400,
            headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
      }

      const { error } = await supabase.from("step_log").upsert(
        {
          session_id: sessionId,
          position_id,
          step_number,
          event_type,
          is_correct,
          reaction_time_ms: typeof reaction_time_ms === "number" && reaction_time_ms >= 0 ? Math.round(reaction_time_ms) : null,
          event_at: typeof event_at === "string" ? event_at : new Date().toISOString(),
        },
        { onConflict: "session_id,step_number", ignoreDuplicates: true }
      );
      if (error) {
        return new Response(JSON.stringify({ error: "Failed to record step" }), {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      return new Response(JSON.stringify({ success: true, session_id: sessionId, step_number }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (action === "complete_session" || action === "stop_session") {
      const targetStatus = action === "complete_session" ? "completed" : "stopped";
      if (targetStatus === "completed" && session.session_status !== "running") {
        return new Response(JSON.stringify({ error: "Only running sessions can be completed" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      if (targetStatus === "stopped" && !["waiting", "running"].includes(session.session_status)) {
        return new Response(JSON.stringify({ error: "Session already finalized" }), {
          status: 409,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      const { error } = await supabase
        .from("training_session")
        .update({ session_status: targetStatus, ended_at: new Date().toISOString() })
        .eq("session_id", sessionId)
        .eq("device_id", cred.device_id);
      if (error) {
        return new Response(JSON.stringify({ error: "Failed to finalize session" }), {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      return new Response(JSON.stringify({ success: true, session_status: targetStatus }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    return new Response(JSON.stringify({ error: "Unsupported action" }), {
      status: 400,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch {
    return new Response(JSON.stringify({ error: "Internal server error" }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
