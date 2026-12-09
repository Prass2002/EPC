import { createClient } from "npm:@supabase/supabase-js@2.45.4";
const esc = (s: string) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]!));
Deno.serve(async (req) => {
  if (req.headers.get("x-webhook-secret") !== Deno.env.get("WEBHOOK_SECRET")) return new Response("forbidden", { status: 403 });
  const body = await req.json(); const record = body.record; const fn = body.table === "reminders" ? "reminder_plan" : "email_plan";
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: p, error } = await sb.rpc(fn, { eid: record.id });
  if (error) { console.error(error.message); return new Response("plan failed", { status: 500 }); }
  if (!p || !p.to.length) return new Response("no recipients");
  const site = Deno.env.get("SITE_URL")!;
  // Body carries no remarks, files or status, so it is safe for every recipient on the CC list.
  const html = `<p>${esc(p.ev)}</p><p><b>${esc(p.num)}</b> - ${esc(p.title)}</p><p><a href="${esc(site)}">Open the portal</a> to see details.</p><p style="color:#666;font-size:12px">This message has no document content. Sign in to the portal to see remarks and files.</p>`;
  const r = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${Deno.env.get("RESEND_API_KEY")}`, "Content-Type": "application/json" },
    body: JSON.stringify({ from: p.from ?? Deno.env.get("MAIL_FROM"), reply_to: p.reply_to ?? undefined, to: p.to, cc: p.cc, subject: p.subject, html }),
  });
  if (!r.ok) { console.error(await r.text()); return new Response("send failed", { status: 502 }); }
  return new Response("sent");
});
