# Email notifications setup

1. Create an account at resend.com, add and verify your company domain (DNS records), and create an API key.
2. Supabase SQL Editor: run `003_email.sql`.
3. Deploy the function. With the Supabase CLI, from the repo folder:
   supabase secrets set RESEND_API_KEY=... MAIL_FROM="Zetwerk Portal <portal@yourcompany.com>" SITE_URL=https://<user>.github.io/<repo>/ WEBHOOK_SECRET=<long random text>
   supabase functions deploy notify
   (No CLI: Dashboard > Edge Functions > Create function "notify", paste `supabase/functions/notify/index.ts`, then add the same four secrets under Edge Functions > Secrets.)
4. Dashboard > Database > Webhooks > Create: table `events`, event Insert, type "Supabase Edge Functions", function `notify`, add HTTP header `x-webhook-secret` with the same secret.
5. Test: submit a document as DEC. The DC gets the email and the other project members who may see that event are on CC.

Notes
- When routing, type the reviewer's name exactly as in their profile, otherwise the Engineering Managers get the email.
- Emails carry the document number, event and a portal link only, never remarks, files or status.
- Internal events (routing, internal approval, hold) go only to STSPL members. DEC is copied only on events DEC may see. The client is copied only on issue and client-review events.

## Per-project mail settings (004_project_mail.sql)
Run `004_project_mail.sql`, then redeploy the `notify` function (it now reads the sender and reply-to from the project).
- Sender and reply-to per project: `project_mail` (from_name, from_email, reply_to). Falls back to MAIL_FROM when empty. Every sender address must be on a domain verified in Resend.
- Extra CC per project: `cc_stspl` is copied on every event; `cc_external` is copied only on issue and client-review events, so outside addresses never receive internal events.
- Change who an event goes to, or mute it: `mail_routes` (event keys: submitted, routed, resubmitted, returned, approved, issued, client_result, closed, other). The visibility rules still apply, so an override cannot send internal events to DEC or the client.
- Examples are at the bottom of the SQL file. Turn a project's mail off with `enabled=false` in `project_mail`.

## Admin screen (005_admin.sql)
Sign in as an administrator and open the Admin tab. Create each person's login in Supabase > Authentication first; they then appear as "Not set up" so you can give them a name, role and project access. Project mail settings above can also be edited there. Admin changes are written to the `admin_log` table.

## Reminders and escalation (006_reminders.sql)
1. Run `006_reminders.sql` (it also schedules the daily job at 09:00 India time; if the last line fails, enable the pg_cron extension in Dashboard > Database > Extensions and run that line again).
2. Redeploy the `notify` function (it now handles reminders too).
3. Add a second webhook: Dashboard > Database > Webhooks > Create, table `reminders`, event Insert, type "Supabase Edge Functions", function `notify`, same `x-webhook-secret` header.
4. Test: route a document with a due date of tomorrow, then run `select run_reminders();` in the SQL Editor. The reviewer gets the reminder.

Who gets what: reminder 2 working days before the due date goes to the reviewer (DC copied); 1 working day after, the Engineering Manager (DC and reviewer copied); 3 working days after, the Project Manager (EM, DC and reviewer copied). Each is sent once per document and due date, and stops when the review is submitted or the document is put on hold. Change the day counts per project in `project_mail` (remind_days, escalate_em_days, escalate_pm_days). Working days are Monday to Friday; there is no holiday calendar yet.
