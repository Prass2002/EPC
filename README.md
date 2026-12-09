# Zetwerk Document Control Portal (Supabase + GitHub Pages)

Workflow rules, role filtering (information barrier) and audit run in the database. Browsers can only call six functions; tables are not directly readable.

## Setup (about 20 minutes)
1. Create a project at supabase.com.
2. SQL Editor: run the files in the `sql` folder in this order: `schema.sql`, `002_files.sql` (file storage), `003_email.sql`, `004_project_mail.sql`, `005_admin.sql` (admin screen), `006_reminders.sql` (due reminders), `007_comments_transmittals.sql` (comments and transmittals). Email setup is in EMAIL_SETUP.md. Free Supabase plan allows files up to 50 MB.
3. Authentication > Providers > Email: turn OFF "Allow new users to sign up". Authentication > Users > Add user (tick Auto confirm) for each person.
4. Edit the emails in `sql/seed.sql` to match, then run it in the SQL Editor.
5. Project Settings > API: copy the Project URL and the anon public key. Paste them into the top of the script in `index.html` (SB_URL, SB_KEY).
6. Upload `index.html` and `README.md` to a GitHub repo, then Settings > Pages > Deploy from branch `main` / root.
7. Authentication > URL Configuration: set Site URL to your GitHub Pages address.

## Test before the client sees it
Create a DEC user and a client user. Walk one document through submit, route, review code 3, resubmit, code 1, issue, client result. Attach a real file at each step and download it as each role. Confirm the client never sees working revision, cycle, ball in court, or internal events.

## Not built yet
Notifications and SLA reminders, comments sheet, transmittals, timesheets, tasks, Excel import, AI assistant, forced password change, MFA.
