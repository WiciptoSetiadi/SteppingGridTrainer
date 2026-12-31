import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-webhook-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function timingSafeEqual(a: string, b: string): boolean {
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
    const webhookSecret = (Deno.env.get("WEBHOOK_SECRET") ?? "").trim();
    const aiServiceUrl = (Deno.env.get("AI_SERVICE_URL") ?? "").trim().replace(/\/+$/, "");

    // Fail-closed: refuse forwarding when server secrets/target are unset
    if (!webhookSecret || !aiServiceUrl) {
      return new Response(JSON.stringify({ error: "Webhook forwarding not configured" }), {
        status: 503,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const inboundSecret = (req.headers.get("x-webhook-secret") ?? "").trim();
    if (!inboundSecret || !timingSafeEqual(inboundSecret, webhookSecret)) {
      return new Response(JSON.stringify({ error: "Unauthorized webhook caller" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const payload = await req.json();
    const record = payload?.record;
    const sessionId = record?.session_id;
    const sessionStatus = record?.session_status;

    if (!record || typeof sessionId !== "number" || !Number.isInteger(sessionId) || sessionId <= 0) {
      return new Response(JSON.stringify({ forwarded: false, reason: "Invalid webhook payload" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (sessionStatus !== "completed") {
      return new Response(JSON.stringify({ forwarded: false, reason: "Session not completed" }), {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const response = await fetch(`${aiServiceUrl}/webhook/session-completed`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Webhook-Secret": webhookSecret,
      },
      body: JSON.stringify({
        type: payload.type ?? "UPDATE",
        table: payload.table ?? "training_session",
        record: {
          session_id: sessionId,
          user_id: record.user_id,
          session_status: sessionStatus,
          created_at: record.created_at,
          started_at: record.started_at,
          ended_at: record.ended_at,
        },
      }),
    });

    const result = await response.json().catch(() => ({}));
    return new Response(
      JSON.stringify({ forwarded: response.ok, upstream_status: response.status, ai_response: result }),
      {
        status: response.ok ? 200 : 502,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      }
    );
  } catch {
    return new Response(JSON.stringify({ error: "Internal server error" }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
