-- Run AFTER schema.sql. Adds real file upload, private storage and role-aware download.
alter table events add column file_path text, add column file_name text;
drop function _ev(documents,profiles,text,text,boolean,boolean,boolean);
create function _fname(f text) returns text language sql immutable as $$ select case when strpos(f,'__')>0 then substr(f,strpos(f,'__')+2) else f end $$;
create function _chkfile(p text,f text) returns void language plpgsql security definer set search_path=public,storage as $$ begin
 if left(f,length(p)+1)<>p||'/' or not exists(select 1 from storage.objects where bucket_id='docs' and name=f and (owner=auth.uid() or owner_id=auth.uid()::text)) then
  raise exception 'File upload not found. Please attach the file again.'; end if; end $$;
create function _ev(d documents,u profiles,ev text,rem text,i boolean,iss boolean,cl boolean,fp text default null,fn text default null) returns void language sql security definer set search_path=public as $$
insert into events(doc_id,project,actor,actor_name,role,ev,remarks,internal,issued,client,file_path,file_name) values(d.id,d.project,u.id,u.full_name,u.role,ev,rem,i,iss,cl,fp,fn) $$;
create or replace function get_doc(doc_id bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare d documents; u profiles; begin
 select * into d from documents where id=doc_id; if not found then raise exception 'Not found'; end if;
 u:=_auth(d.project); if u.role='CL' and d.crev is null then raise exception 'Not found'; end if;
 return jsonb_build_object('doc',_map(d,u.role),'actions',to_jsonb(_actions(d,u.role)),'history',coalesce((
  select jsonb_agg(jsonb_build_object('at',e.at,'ev',e.ev,'remarks',e.remarks,'file',e.file_path,'file_name',e.file_name,'internal',e.internal,
   'actor',case when u.role in('AD','DC','EM','EN','PM') or e.role=u.role then e.actor_name when e.role='CL' then 'Client' when e.role='DEC' then 'DEC' else 'STSPL' end)
   order by e.at desc,e.id desc) from events e where e.doc_id=d.id and (u.role in('AD','DC','EM','EN','PM')
   or (u.role='DEC' and not e.internal) or (u.role='CL' and (e.issued or e.client)))),'[]'::jsonb)); end $$;
create or replace function create_doc(pj text,n text,t text,dis text,f text,rem text) returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_auth(pj); d documents; begin
 if u.role not in('DEC','DC') then raise exception 'Action not allowed'; end if;
 if nullif(trim(n),'') is null or nullif(trim(t),'') is null or nullif(trim(f),'') is null or nullif(trim(rem),'') is null then raise exception 'Number, title, file and remarks are required'; end if; perform _chkfile(pj,f);
 if exists(select 1 from documents where project=pj and num=pj||'-'||trim(n)) then raise exception 'Document number already exists in this project'; end if;
 insert into documents(project,num,title,discipline,created_by) values(pj,pj||'-'||trim(n),trim(t),dis,u.id) returning * into d;
 perform _ev(d,u,'Submitted rev A cycle 1',rem,false,false,false,f,_fname(f));
 return jsonb_build_object('id',d.id); end $$;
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
  perform _ev(d,u,'Client review: code '||c||' '||lbl,rem,false,false,true,f,_fname(f));
 elsif act='review' then
  ns:=case when c in(1,4) then 'APPROVED_FOR_ISSUE' when c=5 then 'CANCELLED' else 'RETURNED_TO_DEC' end;
  update documents set status=ns,origin=case when c in(2,3) then 'STSPL' else origin end,ball=case when c in(2,3) then 'DEC' when c=5 then '' else 'STSPL_DC' end where id=d.id;
  perform _ev(d,u,'STSPL review: code '||c||' '||lbl,rem,c in(1,4),false,false,f,_fname(f));
 elsif act='resubmit' then
  if d.origin='STSPL' then update documents set cycle=cycle+1,status='UNDER_STSPL_REVIEW',ball='STSPL_REVIEWER' where id=d.id;
  elsif d.origin='CLIENT' then update documents set rev=chr(ascii(rev)+1),cycle=1,status='SUBMITTED',ball='STSPL_DC' where id=d.id;
  else update documents set status='SUBMITTED',ball='STSPL_DC' where id=d.id; end if;
  perform _ev(d,u,'Resubmitted ('||coalesce(d.origin,'')||' return)',rem,false,false,false,f,_fname(f));
 elsif act='issue' then
  update documents set crev=coalesce(crev+1,0),status='UNDER_CLIENT_REVIEW',ball='CLIENT' where id=d.id;
  perform _ev(d,u,'Issued to client as revision '||coalesce(d.crev+1,0),null,false,true,false,(select file_path from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1),(select file_name from events where doc_id=d.id and internal and file_path is not null order by id desc limit 1));
 elsif act='close' then update documents set status='CLOSED',ball='' where id=d.id; perform _ev(d,u,'Closed out',null,false,true,false);
 elsif act='hold' then update documents set prev=status,status='ON_HOLD' where id=d.id; perform _ev(d,u,'Put on hold',rem,true,false,false);
 elsif act='cancel' then update documents set status='CANCELLED',ball='' where id=d.id; perform _ev(d,u,'Cancelled',rem,true,false,false);
 elsif act='resume' then update documents set status=coalesce(prev,'SUBMITTED') where id=d.id; perform _ev(d,u,'Resumed',null,true,false,false);
 end if;
 return get_doc(doc_id); end $$;
-- Download rule: the same information barrier as the history (internal files never reach DEC or client; client gets only the issued file and its own review files).
create function can_read_file(n text) returns boolean language plpgsql security definer stable set search_path=public as $$
declare u profiles; begin
 select * into u from profiles where id=auth.uid() and active; if not found then return false; end if;
 return exists(select 1 from events e where e.file_path=n
  and (u.role='AD' or exists(select 1 from members m where m.project=e.project and m.user_id=u.id))
  and (u.role in('AD','DC','EM','EN','PM') or (u.role='DEC' and not e.internal) or (u.role='CL' and (e.issued or e.client)))); end $$;
revoke execute on function _fname(text),_chkfile(text,text),_ev(documents,profiles,text,text,boolean,boolean,boolean,text,text) from public,anon,authenticated;
grant execute on function can_read_file(text) to authenticated;
insert into storage.buckets(id,name,public,file_size_limit) values('docs','docs',false,52428800) on conflict (id) do nothing;
create policy docs_up on storage.objects for insert to authenticated with check(bucket_id='docs' and exists(select 1 from public.profiles where id=auth.uid() and active and role in('DEC','DC','EN','EM','PM','CL')));
create policy docs_dl on storage.objects for select to authenticated using(bucket_id='docs' and public.can_read_file(name));
