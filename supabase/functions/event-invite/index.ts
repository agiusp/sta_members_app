// Leagues and Tournaments: a developer has the app email members an
// invitation to sign up for a league or tournament. The database
// (dev_event_invite) checks the request as that developer, records who is
// emailed, and says what to put in the emails; this sends them straight away
// (to the Demo inbox in the demo).
//
// Body: { event_id, players: number[] | null, preview?: boolean }
//   players null: every member who uses the app and hasn't signed up yet.
//   preview: returns how many would be emailed and the email as the
//   developer would get it, without sending or recording anything.
// deno-lint-ignore-file no-explicit-any
import { createClient } from "npm:@supabase/supabase-js@2.117.2";
import * as E from "../_shared/emails.ts";
import { sendEmail, sendDelayMs } from "../_shared/send-email.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  const url = Deno.env.get("SUPABASE_URL")!;
  const caller = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
  });
  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  const { event_id, players, preview } = await req.json().catch(() => ({}));
  const { data: invite, error } = await caller.rpc("dev_event_invite", {
    p_event: event_id, p_players: players ?? null, p_preview: preview === true,
  });
  if (error) return reply({ error: error.message }, 400);

  const [templates, { data: settings }] = await Promise.all([
    E.loadTemplates(admin),
    admin.from("settings").select("program_name").maybeSingle(),
  ]);
  const programName: string = settings?.program_name ?? "STA - STA Members App";
  const appUrl = Deno.env.get("APP_URL") ?? "http://127.0.0.1:3000/app/";
  const ev = invite.event;
  const emailFor = (firstName: string) => E.render(templates, "event_invite", {
    program_name: programName,
    first_name: firstName,
    event_type: ev.kind,
    event_name: ev.name,
    description: ev.description,
    play_dates: E.eventDates(ev.play_starts_on, ev.play_ends_on),
    play_time: ev.play_time,
    location: ev.location,
    rules: ev.rules || "See the link below.",
    signups_open: E.eventTime(ev.signups_open_at),
    signups_close: E.eventTime(ev.signups_close_at),
    link: `${appUrl}events.html?kind=${ev.kind}&event=${ev.id}`,
  });

  if (preview === true) return reply({ count: invite.count, email: emailFor(invite.first_name ?? "Alex") });

  let sent = 0;
  const failed: string[] = [];
  for (const r of invite.recipients ?? []) {
    const email = emailFor(r.first_name);
    let err: string | null = null;
    try {
      await sendEmail(r.email, email.subject, email.text, programName);
      sent++;
    } catch (e) {
      err = String(e instanceof Error ? e.message : e);
      failed.push(err);
      await admin.from("event_invites").update({ error: err }).eq("id", r.invite_id);
    }
    await admin.from("email_log").insert({ kind: "event_invite", to_email: r.email, subject: email.subject, error: err });
    if (sendDelayMs) await new Promise(res => setTimeout(res, sendDelayMs));
  }
  if (failed.length) return reply({ error: `${failed.length} email(s) failed: ${failed[0]}`, sent }, 502);
  return reply({ sent });
});
