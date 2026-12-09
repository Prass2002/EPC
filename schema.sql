-- Zetwerk Document Control Portal: Supabase schema. Run once in SQL Editor.
create table profiles(id uuid primary key references auth.users on delete cascade, full_name text not null,
 role text not null check (role in ('AD','DC','EM','EN','PM','DEC','CL')), active boolean not null default true);
create table projects(code text primary key, name text not null);
create table members(project text references projects, user_id uuid references profiles, primary key(project,user_id));
create table documents(id bigint generated always as identity primary key, project text not null references projects,
 num text not null, title text not null, discipline text not null, status text not null default 'SUBMITTED',
 prev text, rev text not null default 'A', cycle int not null default 1, crev int, origin text,
 ball text not null default 'STSPL_DC', reviewer text, due date, created_by uuid, created_at timestamptz not null default now(),
 unique(project,num));
create table events(id bigint generated always as identity primary key, doc_id bigint references documents, project text,
 at timestamptz not null default now(), actor uuid, actor_name text, role text, ev text not null, remarks text,
 internal boolean not null default false, issued boolean not null default false, client boolean not null default false);
-- RLS on with NO policies: browser clients cannot read or write tables directly. All access is via the functions below.
alter table profiles enable row level security; alter table projects enable row level security;
alter table members enable row level security; alter table documents enable row level security; alter table events enable row level security;
revoke all on all tables in schema public from anon, authenticated;

create function _auth(p text) returns profiles language plpgsql security definer set search_path=public as $$
declare u profiles; begin
 select * into u from profiles where id=auth.uid() and active;
 if not found then raise exception 'Not authorised'; end if;
 if u.role<>'AD' and not exists(select 1 from members where project=p and user_id=u.id) then raise exception 'No access to this project'; end if;
 return u; end $$;

create function _actions(d documents, r text) returns text[] language sql immutable as $$
select array_remove(array[
 case when d.status='SUBMITTED' and r='DC' then 'route' end,
 case when d.status='SUBMITTED' and r='DC' then 'admin_return' end,
 case when d.status='UNDER_STSPL_REVIEW' and r in('EN','EM','PM') then 'review' end,
 case when d.status='UNDER_CLIENT_REVIEW' and r='CL' then 'review' end,
 case when d.status='RETURNED_TO_DEC' and r='DEC' then 'resubmit' end,
 case when d.status='APPROVED_FOR_ISSUE' and r='DC' then 'issue' end,
 case when d.status='APPROVED' and r='DC' then 'close' end,
 case when d.status not in('CLOSED','CANCELLED','SUPERSEDED','ON_HOLD') and r in('DC','PM') then 'hold' end,
 case when d.status not in('CLOSED','CANCELLED','SUPERSEDED','ON_HOLD') and r in('DC','PM') then 'cancel' end,
 case when d.status='ON_HOLD' and r in('DC','PM') then 'resume' end],null) $$;

-- Role mapper: the information barrier. Entities are never returned directly.
create function _map(d documents, r text) returns jsonb language sql immutable as $$
select case
 when r='CL' then jsonb_build_object('id',d.id,'num',d.num,'title',d.title,'discipline',d.discipline,'crev',d.crev,
  'status',case d.status when 'UNDER_CLIENT_REVIEW' then 'Under Client Review' when 'APPROVED' then 'Approved' when 'CLOSED' then 'Closed'
   when 'CANCELLED' then 'Cancelled' when 'SUPERSEDED' then 'Cancelled' else 'Returned - awaiting resubmission' end)
 when r='DEC' then jsonb_build_object('id',d.id,'num',d.num,'title',d.title,'discipline',d.discipline,'crev',d.crev,'rev',d.rev,'cycle',d.cycle,
  'status',case d.status when 'APPROVED_FOR_ISSUE' then 'UNDER_STSPL_REVIEW' else d.status end)
 else jsonb_build_object('id',d.id,'num',d.num,'title',d.title,'discipline',d.discipline,'crev',d.crev,'rev',d.rev,'cycle',d.cycle,
  'status',d.status,'ball',d.ball,'reviewer',d.reviewer,'due',d.due) end $$;

create function _ev(d documents,u profiles,ev text,rem text,i boolean,iss boolean,cl boolean) returns void language sql security definer set search_path=public as $$
insert into events(doc_id,project,actor,actor_name,role,ev,remarks,internal,issued,client) values(d.id,d.project,u.id,u.full_name,u.role,ev,rem,i,iss,cl) $$;

create function me() returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles; begin
 select * into u from profiles where id=auth.uid() and active;
 if not found then raise exception 'Not authorised'; end if;
 return jsonb_build_object('name',u.full_name,'role',u.role,'projects',coalesce((select jsonb_agg(jsonb_build_object('code',p.code,'name',p.name) order by p.code)
  from projects p where u.role='AD' or exists(select 1 from members m where m.project=p.code and m.user_id=u.id)),'[]'::jsonb)); end $$;

create function list_docs(p text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(p); begin
 return coalesce((select jsonb_agg(_map(d,u.role) order by d.id) from documents d where d.project=p and (u.role<>'CL' or d.crev is not null)),'[]'::jsonb); end $$;

create function get_doc(doc_id bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; begin
 select * into d from documents where id=doc_id; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role='CL' and d.crev is null then raise exception 'Not found'; end if;
 return jsonb_build_object('doc',_map(d,u.role),'actions',to_jsonb(_actions(d,u.role)),'history',coalesce((
  select jsonb_agg(jsonb_build_object('at',e.at,'ev',e.ev,'remarks',e.remarks,'internal',e.internal,
   'actor',case when u.role in('AD','DC','EM','EN','PM') or e.role=u.role then e.actor_name when e.role='CL' then 'Client' when e.role='DEC' then 'DEC' else 'STSPL' end)
   order by e.at desc,e.id desc) from events e where e.doc_id=d.id and (u.role in('AD','DC','EM','EN','PM')
   or (u.role='DEC' and not e.internal) or (u.role='CL' and (e.issued or e.client)))),'[]'::jsonb)); end $$;

create function create_doc(pj text,n text,t text,dis text,f text,rem text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(pj); d documents; begin
 if u.role not in('DEC','DC') then raise exception 'Action not allowed'; end if;
 if nullif(trim(n),'') is null or nullif(trim(t),'') is null or nullif(trim(f),'') is null or nullif(trim(rem),'') is null then raise exception 'Number, title, file and remarks are required'; end if;
 if exists(select 1 from documents where project=pj and num=pj||'-'||trim(n)) then raise exception 'Document number already exists in this project'; end if;
 insert into documents(project,num,title,discipline,created_by) values(pj,pj||'-'||trim(n),trim(t),dis,u.id) returning * into d;
 perform _ev(d,u,'Submitted rev A cycle 1',rem||' [file: '||f||']',false,false,false);
 return jsonb_build_object('id',d.id); end $$;

create function do_action(doc_id bigint, act text, pl jsonb) returns jsonb language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; rem text:=nullif(trim(pl->>'remarks'),''); f text:=nullif(trim(pl->>'file'),''); c int; ns text; lbl text; begin
 select * into d from documents where id=doc_id for update; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role='CL' and d.crev is null then raise exception 'Not found'; end if;
 if not (act=any(_actions(d,u.role))) then raise exception 'Action not allowed in this status'; end if;
 if act in('admin_return','hold','cancel') and rem is null then raise exception 'Reason is mandatory'; end if;
 if act in('review','resubmit') and (rem is null or f is null) then raise exception 'File and remarks are required'; end if;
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
  perform _ev(d,u,'Client review: code '||c||' '||lbl,rem||' [file: '||f||']',false,false,true);
 elsif act='review' then
  ns:=case when c in(1,4) then 'APPROVED_FOR_ISSUE' when c=5 then 'CANCELLED' else 'RETURNED_TO_DEC' end;
  update documents set status=ns,origin=case when c in(2,3) then 'STSPL' else origin end,ball=case when c in(2,3) then 'DEC' when c=5 then '' else 'STSPL_DC' end where id=d.id;
  perform _ev(d,u,'STSPL review: code '||c||' '||lbl,rem||' [file: '||f||']',c in(1,4),false,false);
 elsif act='resubmit' then
  if d.origin='STSPL' then update documents set cycle=cycle+1,status='UNDER_STSPL_REVIEW',ball='STSPL_REVIEWER' where id=d.id;
  elsif d.origin='CLIENT' then update documents set rev=chr(ascii(rev)+1),cycle=1,status='SUBMITTED',ball='STSPL_DC' where id=d.id;
  else update documents set status='SUBMITTED',ball='STSPL_DC' where id=d.id; end if;
  perform _ev(d,u,'Resubmitted ('||coalesce(d.origin,'')||' return)',rem||' [file: '||f||']',false,false,false);
 elsif act='issue' then
  update documents set crev=coalesce(crev+1,0),status='UNDER_CLIENT_REVIEW',ball='CLIENT' where id=d.id;
  perform _ev(d,u,'Issued to client as revision '||coalesce(d.crev+1,0),null,false,true,false);
 elsif act='close' then update documents set status='CLOSED',ball='' where id=d.id; perform _ev(d,u,'Closed out',null,false,true,false);
 elsif act='hold' then update documents set prev=status,status='ON_HOLD' where id=d.id; perform _ev(d,u,'Put on hold',rem,true,false,false);
 elsif act='cancel' then update documents set status='CANCELLED',ball='' where id=d.id; perform _ev(d,u,'Cancelled',rem,true,false,false);
 elsif act='resume' then update documents set status=coalesce(prev,'SUBMITTED') where id=d.id; perform _ev(d,u,'Resumed',null,true,false,false);
 end if;
 return get_doc(doc_id); end $$;

create function list_audit(p text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(p); begin
 if u.role not in('AD','DC','EM','PM') then raise exception 'Not allowed'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object('at',x.at,'actor',x.actor_name,'role',x.role,'doc',d.num,'ev',x.ev) order by x.at desc)
  from (select * from events where project=p order by at desc limit 300) x join documents d on d.id=x.doc_id),'[]'::jsonb); end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function me(), list_docs(text), get_doc(bigint), create_doc(text,text,text,text,text,text), do_action(bigint,text,jsonb), list_audit(text) to authenticated;
