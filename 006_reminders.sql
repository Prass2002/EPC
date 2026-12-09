-- Run after 005_admin.sql. Review due reminders and overdue escalation (spec 3.5): reminder 2 working days before due,
-- escalation to the Engineering Manager 1 working day after, to the Project Manager 3 working days after.
-- Working days are Monday to Friday (no holiday calendar yet). "Today" is the India date.
alter table project_mail add column remind_days int not null default 2, add column escalate_em_days int not null default 1, add column escalate_pm_days int not null default 3;
create table reminders(id bigint generated always as identity primary key, doc_id bigint not null references documents, project text not null,
 kind text not null check (kind in('due_soon','overdue_em','overdue_pm')), due date not null, created_at timestamptz not null default now(), unique(doc_id,kind,due));
alter table reminders enable row level security; revoke all on reminders from anon, authenticated;

create function _wd_add(d date,n int) returns date language plpgsql immutable as $$
declare k int:=0; s int:=case when n<0 then -1 else 1 end; begin
 while k<abs(n) loop d:=d+s; if extract(isodow from d)<6 then k:=k+1; end if; end loop; return d; end $$;

-- Queues each reminder once per document and due date. Each new row triggers the email through the webhook.
create function run_reminders() returns int language plpgsql security definer set search_path=public as $$
declare t date:=(now() at time zone 'Asia/Kolkata')::date; n int; begin
 insert into reminders(doc_id,project,kind,due)
 select d.id,d.project,k.kind,d.due from documents d left join project_mail pm on pm.project=d.project
 cross join lateral (values('due_soon',_wd_add(d.due,-coalesce(pm.remind_days,2))),('overdue_em',_wd_add(d.due,coalesce(pm.escalate_em_days,1))),
   ('overdue_pm',_wd_add(d.due,coalesce(pm.escalate_pm_days,3)))) k(kind,fire)
 where d.status='UNDER_STSPL_REVIEW' and d.due is not null and t>=k.fire and (k.kind<>'due_soon' or t<=d.due)
 on conflict do nothing;
 get diagnostics n=row_count; return n; end $$;

create function reminder_plan(eid bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare r reminders; d documents; pm project_mail; tos text[]; ccs text[]; tor text[]; ev text; begin
 select * into r from reminders where id=eid; if not found then return null; end if;
 select * into d from documents where id=r.doc_id;
 if d.status<>'UNDER_STSPL_REVIEW' then return null; end if; -- already reviewed or on hold since it was queued
 select * into pm from project_mail where project=r.project; if found and not pm.enabled then return null; end if;
 ev:=case r.kind when 'due_soon' then 'Review due on '||to_char(r.due,'DD Mon YYYY') when 'overdue_em' then 'Review overdue (due '||to_char(r.due,'DD Mon YYYY')||')'
  else 'Review overdue, escalated to Project Manager (due '||to_char(r.due,'DD Mon YYYY')||')' end;
 tor:=case r.kind when 'due_soon' then array['EN'] when 'overdue_em' then array['EM'] else array['PM'] end;
 with mem as (select p.role,lower(p.full_name) fname,lower(a.email) email from members m join profiles p on p.id=m.user_id and p.active
   join auth.users a on a.id=p.id where m.project=r.project and p.role in('DC','EM','EN','PM')),
 rv as (select *,(fname=lower(coalesce(d.reviewer,'')) and role in('EN','EM')) is_rev from mem)
 select coalesce(array_agg(email) filter (where case r.kind when 'due_soon' then is_rev when 'overdue_em' then role='EM' else role='PM' end),'{}'),
  coalesce(array_agg(email) filter (where case r.kind when 'due_soon' then role='DC' when 'overdue_em' then (role='DC' or is_rev) else (role in('DC','EM') or is_rev) end),'{}')
 into tos,ccs from rv;
 if cardinality(tos)=0 and r.kind='due_soon' then
  select coalesce(array_agg(lower(a.email)),'{}') into tos from members m join profiles p on p.id=m.user_id and p.active join auth.users a on a.id=p.id where m.project=r.project and p.role='EM'; end if;
 if pm.project is not null then ccs:=ccs||array(select lower(x) from unnest(pm.cc_stspl) x); end if;
 ccs:=array(select distinct x from unnest(ccs) x where x<>all(tos));
 if cardinality(tos)=0 then tos:=ccs; ccs:='{}'; end if;
 return jsonb_build_object('to',to_jsonb(tos),'cc',to_jsonb(ccs),'subject','['||r.project||'] '||d.num||' - '||ev,'num',d.num,'title',d.title,'ev',ev,
  'from',case when pm.from_email is not null then coalesce(pm.from_name||' ','')||'<'||pm.from_email||'>' end,'reply_to',pm.reply_to);
end $$;
revoke execute on function _wd_add(date,int),run_reminders(),reminder_plan(bigint) from public,anon,authenticated;
grant execute on function reminder_plan(bigint) to service_role;

-- Daily run at 09:00 India time (03:30 UTC). If this line fails, enable pg_cron in Dashboard > Database > Extensions and run it again.
create extension if not exists pg_cron;
select cron.schedule('portal-reminders','30 3 * * *','select public.run_reminders()');
