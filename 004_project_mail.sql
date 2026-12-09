-- Run after 003_email.sql. Per-project sender, reply-to, extra CC and per-event recipient rules.
create table project_mail(project text primary key references projects, from_name text, from_email text, reply_to text,
 cc_stspl text[] not null default '{}',     -- extra internal addresses, copied on every event
 cc_external text[] not null default '{}',  -- extra outside addresses, copied ONLY on issue and client events (never internal ones)
 enabled boolean not null default true);
create table mail_routes(project text references projects, event_key text, to_roles text[] not null, enabled boolean not null default true, primary key(project,event_key));
alter table project_mail enable row level security; alter table mail_routes enable row level security;
revoke all on project_mail, mail_routes from anon, authenticated;
-- event_key values: submitted, routed, resubmitted, returned, approved, issued, client_result, closed, other
-- role codes: DC, EM, EN (reviewer), PM, DEC, CL

create or replace function email_plan(eid bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare e events; d documents; pm project_mail; rr mail_routes; k text; tor text[]; tos text[]; ccs text[]; begin
 select * into e from events where id=eid; if not found then return null; end if;
 select * into d from documents where id=e.doc_id;
 select * into pm from project_mail where project=e.project; if found and not pm.enabled then return null; end if;
 k:=case when e.ev like 'Submitted%' then 'submitted' when e.ev like 'Routed%' then 'routed' when e.ev like 'Resubmitted%' then 'resubmitted'
  when e.ev='Administrative return' or e.ev like 'STSPL review: code 2%' or e.ev like 'STSPL review: code 3%' then 'returned'
  when e.ev like 'STSPL review: code 1%' or e.ev like 'STSPL review: code 4%' then 'approved'
  when e.ev like 'Issued%' then 'issued' when e.ev like 'Client review%' then 'client_result' when e.ev in('Closed out','Cancelled') then 'closed' else 'other' end;
 tor:=case k when 'submitted' then array['DC'] when 'routed' then array['EN']
  when 'resubmitted' then case when d.status='UNDER_STSPL_REVIEW' then array['EN'] else array['DC'] end
  when 'returned' then array['DEC'] when 'issued' then array['CL'] when 'closed' then array['DEC'] else array['DC'] end;
 select * into rr from mail_routes where project=e.project and event_key=k;
 if found then if not rr.enabled then return null; end if; tor:=rr.to_roles; end if;
 with mem as (select p.role,p.full_name,lower(a.email) email from members m join profiles p on p.id=m.user_id and p.active
   join auth.users a on a.id=p.id where m.project=e.project and p.id is distinct from e.actor),
 vis as (select * from mem where role in('EM','DC','EN','PM') or (role='DEC' and not e.internal) or (role='CL' and (e.issued or e.client)))
 select coalesce(array_agg(email) filter (where
   case when tor=array['EN'] then (role in('EN','EM') and lower(full_name)=lower(coalesce(d.reviewer,''))) else role=any(tor) end),'{}'),
  coalesce(array_agg(email),'{}') into tos,ccs from vis;
 if cardinality(tos)=0 and tor=array['EN'] then
  select coalesce(array_agg(lower(a.email)),'{}') into tos from members m join profiles p on p.id=m.user_id and p.active join auth.users a on a.id=p.id where m.project=e.project and p.role='EM';
 end if;
 if pm.project is not null then
  ccs:=ccs||array(select lower(x) from unnest(pm.cc_stspl) x);
  if e.issued or e.client then ccs:=ccs||array(select lower(x) from unnest(pm.cc_external) x); end if;
 end if;
 ccs:=array(select distinct x from unnest(ccs) x where x<>all(tos));
 if cardinality(tos)=0 then tos:=ccs; ccs:='{}'; end if;
 return jsonb_build_object('to',to_jsonb(tos),'cc',to_jsonb(ccs),'subject','['||e.project||'] '||d.num||' - '||e.ev,'num',d.num,'title',d.title,'ev',e.ev,
  'from',case when pm.from_email is not null then coalesce(pm.from_name||' ','')||'<'||pm.from_email||'>' end,'reply_to',pm.reply_to);
end $$;

-- Example (edit, then run). Sender addresses must be on a domain verified in Resend.
-- insert into project_mail(project,from_name,from_email,reply_to,cc_stspl,cc_external)
--  values('PRJ1','Zetwerk PRJ1 Document Control','prj1-dc@yourcompany.com','prj1-dc@yourcompany.com',array['projectlead@yourcompany.com'],array['pmc@client.com']);
-- Send routed-for-review mails to the Engineering Manager instead of the reviewer, for PRJ2 only:
-- insert into mail_routes values('PRJ2','routed',array['EM']);
-- Mute a notification for one project:
-- insert into mail_routes values('PRJ2','approved',array['DC'],false);
