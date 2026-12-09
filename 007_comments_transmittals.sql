-- Run after 006_reminders.sql. Comments sheet (CRS), transmittal register, reviewer dropdown, close-out rule BR-09.
create table comments(id bigint generated always as identity primary key, doc_id bigint not null references documents, project text not null, ref text not null,
 source text not null check (source in('STSPL','CLIENT','DEC')), body text not null, visibility text not null check (visibility in('INTERNAL','RELEASED')),
 status text not null default 'OPEN' check (status in('OPEN','RESPONDED','REJECTED','CLOSED','SUPERSEDED')), response text, created_by uuid, created_at timestamptz not null default now(),
 closed_by uuid, closed_at timestamptz, unique(project,ref));
create table transmittals(id bigint generated always as identity primary key, project text not null, number text not null, doc_id bigint not null references documents,
 working_rev text, client_rev int, file_path text, file_name text, purpose text not null default 'For client review', issued_by uuid, issued_at timestamptz not null default now(), unique(project,number));
alter table comments enable row level security; alter table transmittals enable row level security;
revoke all on comments, transmittals from anon, authenticated;

create function _addc(d documents,src text,txt text,vis text,uid uuid) returns void language sql security definer set search_path=public as $$
insert into comments(doc_id,project,ref,source,body,visibility,created_by) values(d.id,d.project,'C-'||lpad(((select count(*) from comments where project=d.project)+1)::text,4,'0'),src,txt,vis,uid) $$;

-- Issue creates a transmittal that freezes the approved file and revision.
create function _transmit(d documents,u profiles,cr int) returns void language sql security definer set search_path=public as $$
insert into transmittals(project,number,doc_id,working_rev,client_rev,file_path,file_name,issued_by)
select d.project,'TR-'||d.project||'-'||lpad(((select count(*) from transmittals where project=d.project)+1)::text,4,'0'),d.id,d.rev,cr,
 (select file_path from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1),
 (select file_name from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1),u.id $$;

create or replace function email_plan(eid bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare e events; d documents; pm project_mail; rr mail_routes; k text; tor text[]; tos text[]; ccs text[]; begin
 select * into e from events where id=eid; if not found then return null; end if;
 select * into d from documents where id=e.doc_id;
 if e.ev in('Comment added','Comment closed','Comment superseded') then return null; end if;
 select * into pm from project_mail where project=e.project; if found and not pm.enabled then return null; end if;
 k:=case when e.ev like 'Submitted%' then 'submitted' when e.ev like 'Routed%' then 'routed' when e.ev like 'Resubmitted%' then 'resubmitted'
  when e.ev in('Administrative return','Comment released','Comment rejected') or e.ev like 'STSPL review: code 2%' or e.ev like 'STSPL review: code 3%' then 'returned'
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

create or replace function do_action(doc_id bigint, act text, pl jsonb) returns jsonb language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; rem text:=nullif(trim(pl->>'remarks'),''); f text:=nullif(trim(pl->>'file'),''); c int; ns text; lbl text; begin
 select * into d from documents where id=doc_id for update; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role='CL' and d.crev is null then raise exception 'Not found'; end if;
 if not (act=any(_actions(d,u.role))) then raise exception 'Action not allowed in this status'; end if;
 if act in('admin_return','hold','cancel') and rem is null then raise exception 'Reason is mandatory'; end if;
 if act in('review','resubmit') and (rem is null or f is null) then raise exception 'File and remarks are required'; end if; if f is not null then perform _chkfile(d.project,f); end if;
 if act='route' and (nullif(pl->>'reviewer','') is null or nullif(pl->>'due','') is null) then raise exception 'Reviewer and due date are required'; end if;
 if act='review' then c:=nullif(pl->>'code','')::int; if c is null or c not between 1 and 5 then raise exception 'A valid review code is required'; end if;
  lbl:=(array['Approved','Approved with comments','Not approved, revise and resubmit','For information only','Cancelled / superseded'])[c]; end if;
 if act='route' then
  update documents set status='UNDER_STSPL_REVIEW',ball='STSPL_REVIEWER',reviewer=pl->>'reviewer',due=(pl->>'due')::date where id=d.id;
  perform _ev(d,u,'Routed to '||(pl->>'reviewer'),rem,true,false,false);
 elsif act='admin_return' then
  update documents set status='RETURNED_TO_DEC',origin='ADMIN',ball='DEC' where id=d.id; perform _ev(d,u,'Administrative return',rem,false,false,false);
 elsif act='review' and u.role='CL' then
  ns:=case when c in(1,4) then 'APPROVED' when c=5 then 'CANCELLED' else 'RETURNED_TO_DEC' end;
  update documents set status=ns,origin=case when c in(2,3) then 'CLIENT' else origin end,ball=case when c in(2,3) then 'DEC' when c=5 then '' else 'STSPL_DC' end where id=d.id;
  perform _ev(d,u,'Client review: code '||c||' '||lbl,rem,false,false,true,f,_fname(f)); if c in(2,3) then perform _addc(d,'CLIENT',rem,'RELEASED',u.id); end if;
 elsif act='review' then
  ns:=case when c in(1,4) then 'APPROVED_FOR_ISSUE' when c=5 then 'CANCELLED' else 'RETURNED_TO_DEC' end;
  update documents set status=ns,origin=case when c in(2,3) then 'STSPL' else origin end,ball=case when c in(2,3) then 'DEC' when c=5 then '' else 'STSPL_DC' end where id=d.id;
  perform _ev(d,u,'STSPL review: code '||c||' '||lbl,rem,c in(1,4),false,false,f,_fname(f)); if c in(2,3) then update comments set visibility='RELEASED' where doc_id=d.id and visibility='INTERNAL'; perform _addc(d,'STSPL',rem,'RELEASED',u.id); end if;
 elsif act='resubmit' then
  if d.origin='STSPL' then update documents set cycle=cycle+1,status='UNDER_STSPL_REVIEW',ball='STSPL_REVIEWER' where id=d.id;
  elsif d.origin='CLIENT' then update documents set rev=chr(ascii(rev)+1),cycle=1,status='SUBMITTED',ball='STSPL_DC' where id=d.id;
  else update documents set status='SUBMITTED',ball='STSPL_DC' where id=d.id; end if;
  perform _ev(d,u,'Resubmitted ('||coalesce(d.origin,'')||' return)',rem,false,false,false,f,_fname(f));
 elsif act='issue' then
  update documents set crev=coalesce(crev+1,0),status='UNDER_CLIENT_REVIEW',ball='CLIENT' where id=d.id; perform _transmit(d,u,coalesce(d.crev+1,0));
  perform _ev(d,u,'Issued to client as revision '||coalesce(d.crev+1,0),null,false,true,false,(select file_path from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1),(select file_name from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1));
 elsif act='close' then if exists(select 1 from comments where doc_id=d.id and status not in('CLOSED','SUPERSEDED')) then raise exception 'All comments must be closed or superseded before close-out'; end if; update documents set status='CLOSED',ball='' where id=d.id; perform _ev(d,u,'Closed out',null,false,true,false);
 elsif act='hold' then update documents set prev=status,status='ON_HOLD' where id=d.id; perform _ev(d,u,'Put on hold',rem,true,false,false);
 elsif act='cancel' then update documents set status='CANCELLED',ball='' where id=d.id; perform _ev(d,u,'Cancelled',rem,true,false,false);
 elsif act='resume' then update documents set status=coalesce(prev,'SUBMITTED') where id=d.id; perform _ev(d,u,'Resumed',null,true,false,false);
 end if;
 return get_doc(doc_id); end $$;

create function list_comments(did bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; begin
 select * into d from documents where id=did; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role='CL' and d.crev is null then raise exception 'Not found'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'ref',c.ref,'source',c.source,'text',c.body,'visibility',c.visibility,'status',c.status,'response',c.response) order by c.id)
  from comments c where c.doc_id=did and (u.role in('AD','DC','EM','EN','PM') or (u.role='DEC' and c.visibility='RELEASED') or (u.role='CL' and c.source='CLIENT'))),'[]'::jsonb); end $$;

create function add_comment(did bigint,txt text) returns void language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; begin
 select * into d from documents where id=did; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role not in('DC','EM','EN') then raise exception 'Action not allowed'; end if;
 if nullif(trim(txt),'') is null then raise exception 'Comment text is required'; end if;
 perform _addc(d,'STSPL',trim(txt),'INTERNAL',u.id); perform _ev(d,u,'Comment added',null,true,false,false); end $$;

create function release_comment(cid bigint) returns void language plpgsql security definer set search_path=public as $$
declare c comments; d documents; u profiles; begin
 select * into c from comments where id=cid; if not found then raise exception 'Not found'; end if;
 select * into d from documents where id=c.doc_id; u:=_auth(d.project);
 if u.role not in('DC','EM') then raise exception 'Only DC or EM can release comments'; end if;
 if c.visibility<>'INTERNAL' or c.status in('CLOSED','SUPERSEDED') then raise exception 'Comment cannot be released'; end if;
 update comments set visibility='RELEASED' where id=cid; perform _ev(d,u,'Comment released',c.ref,false,false,false); end $$;

create function respond_comment(cid bigint,txt text) returns void language plpgsql security definer set search_path=public as $$
declare c comments; d documents; u profiles; begin
 select * into c from comments where id=cid; if not found then raise exception 'Not found'; end if;
 select * into d from documents where id=c.doc_id; u:=_auth(d.project);
 if u.role<>'DEC' or c.visibility<>'RELEASED' or c.status not in('OPEN','REJECTED') then raise exception 'Action not allowed'; end if;
 if nullif(trim(txt),'') is null then raise exception 'Response is required'; end if;
 update comments set status='RESPONDED',response=trim(txt) where id=cid; perform _ev(d,u,'Comment responded',c.ref,false,false,false); end $$;

create function review_comment(cid bigint,verdict text) returns void language plpgsql security definer set search_path=public as $$
declare c comments; d documents; u profiles; begin
 select * into c from comments where id=cid; if not found then raise exception 'Not found'; end if;
 select * into d from documents where id=c.doc_id; u:=_auth(d.project);
 if u.role not in('DC','EM') or c.status in('CLOSED','SUPERSEDED') then raise exception 'Action not allowed'; end if;
 if verdict='close' and c.visibility='RELEASED' then update comments set status='CLOSED',closed_by=u.id,closed_at=now() where id=cid; perform _ev(d,u,'Comment closed',c.ref,false,false,false);
 elsif verdict='reject' and c.status='RESPONDED' then update comments set status='REJECTED' where id=cid; perform _ev(d,u,'Comment rejected',c.ref,false,false,false);
 elsif verdict='supersede' then update comments set status='SUPERSEDED',closed_by=u.id,closed_at=now() where id=cid; perform _ev(d,u,'Comment superseded',c.ref,c.visibility='INTERNAL',false,false);
 else raise exception 'Action not allowed'; end if; end $$;

create function list_transmittals(pj text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(pj); begin
 return coalesce((select jsonb_agg(jsonb_build_object('number',t.number,'doc',d.num,'title',d.title,'crev',t.client_rev,'at',t.issued_at,'purpose',t.purpose,
  'file',case when u.role<>'DEC' then t.file_path end,'file_name',case when u.role<>'DEC' then t.file_name end,
  'by',case when u.role in('AD','DC','EM','EN','PM') then p.full_name else 'Document Control' end) order by t.id desc)
  from transmittals t join documents d on d.id=t.doc_id left join profiles p on p.id=t.issued_by where t.project=pj),'[]'::jsonb); end $$;

create function list_reviewers(pj text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(pj); begin
 if u.role<>'DC' then raise exception 'Action not allowed'; end if;
 return coalesce((select jsonb_agg(pr.full_name order by pr.full_name) from members m join profiles pr on pr.id=m.user_id and pr.active where m.project=pj and pr.role in('EN','EM')),'[]'::jsonb); end $$;

revoke execute on function _addc(documents,text,text,text,uuid),_transmit(documents,profiles,int),list_comments(bigint),add_comment(bigint,text),release_comment(bigint),respond_comment(bigint,text),review_comment(bigint,text),list_transmittals(text),list_reviewers(text) from public,anon;
revoke execute on function _addc(documents,text,text,text,uuid),_transmit(documents,profiles,int) from authenticated;
grant execute on function list_comments(bigint),add_comment(bigint,text),release_comment(bigint),respond_comment(bigint,text),review_comment(bigint,text),list_transmittals(text),list_reviewers(text) to authenticated;
