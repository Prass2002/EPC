-- Run after 002_files.sql. Works out who receives the email for each workflow event.
-- TO = the party who must act next. CC = every other project member who is allowed to see that event
-- (internal events never reach DEC or client; client only sees issue and client events).
create or replace function email_plan(eid bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare e events; d documents; tor text[]; tos text[]; ccs text[]; begin
 select * into e from events where id=eid; if not found then return null; end if;
 select * into d from documents where id=e.doc_id;
 tor:=case
  when e.ev like 'Submitted%' then array['DC']
  when e.ev like 'Routed%' then array['EN']
  when e.ev like 'Resubmitted%' then case when d.status='UNDER_STSPL_REVIEW' then array['EN'] else array['DC'] end
  when e.ev='Administrative return' or e.ev like 'STSPL review: code 2%' or e.ev like 'STSPL review: code 3%' or e.ev in('Closed out','Cancelled') then array['DEC']
  when e.ev like 'Issued%' then array['CL']
  else array['DC'] end;
 with mem as (select p.role,p.full_name,lower(a.email) email from members m join profiles p on p.id=m.user_id and p.active
   join auth.users a on a.id=p.id where m.project=e.project and p.id is distinct from e.actor),
 vis as (select * from mem where role in('EM','DC','EN','PM') or (role='DEC' and not e.internal) or (role='CL' and (e.issued or e.client)))
 select coalesce(array_agg(email) filter (where
   case when tor=array['EN'] then (role in('EN','EM') and lower(full_name)=lower(coalesce(d.reviewer,'')))
        else role=any(tor) end),'{}'),
  coalesce(array_agg(email),'{}') into tos,ccs from vis;
 if cardinality(tos)=0 and tor=array['EN'] then
  select coalesce(array_agg(lower(a.email)),'{}') into tos from members m join profiles p on p.id=m.user_id and p.active join auth.users a on a.id=p.id where m.project=e.project and p.role='EM';
 end if;
 ccs:=array(select x from unnest(ccs) x where x<>all(tos));
 if cardinality(tos)=0 then tos:=ccs; ccs:='{}'; end if;
 return jsonb_build_object('to',to_jsonb(tos),'cc',to_jsonb(ccs),'subject','['||e.project||'] '||d.num||' - '||e.ev,'num',d.num,'title',d.title,'ev',e.ev);
end $$;
revoke execute on function email_plan(bigint) from public,anon,authenticated;
grant execute on function email_plan(bigint) to service_role;
