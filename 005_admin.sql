-- Run after 004_project_mail.sql. Administrator screen: users, project access, projects, project mail settings.
create table admin_log(id bigint generated always as identity primary key, at timestamptz not null default now(), actor uuid, action text, detail jsonb);
alter table admin_log enable row level security; revoke all on admin_log from anon, authenticated;

create function _admin() returns profiles language plpgsql security definer set search_path=public as $$
declare u profiles; begin select * into u from profiles where id=auth.uid() and active and role='AD';
 if not found then raise exception 'Administrators only'; end if; return u; end $$;

create function admin_overview() returns jsonb language plpgsql security definer set search_path=public as $$
declare u profiles:=_admin(); begin return jsonb_build_object(
 'projects',coalesce((select jsonb_agg(jsonb_build_object('code',code,'name',name) order by code) from projects),'[]'::jsonb),
 'users',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'email',a.email,'name',p.full_name,'role',p.role,'active',coalesce(p.active,false),
   'projects',coalesce((select jsonb_agg(m.project order by m.project) from members m where m.user_id=a.id),'[]'::jsonb)) order by a.email)
   from auth.users a left join profiles p on p.id=a.id),'[]'::jsonb),
 'mail',coalesce((select jsonb_agg(to_jsonb(x)) from project_mail x),'[]'::jsonb)); end $$;

create function admin_save_user(uid uuid,nm text,rl text,act boolean,projs text[]) returns void language plpgsql security definer set search_path=public as $$
declare u profiles:=_admin(); begin
 if nullif(trim(nm),'') is null then raise exception 'Name is required'; end if;
 if rl not in('AD','DC','EM','EN','PM','DEC','CL') then raise exception 'Invalid role'; end if;
 if uid=u.id and (rl<>'AD' or not act) then raise exception 'You cannot remove your own administrator access'; end if;
 if not exists(select 1 from auth.users where id=uid) then raise exception 'User not found'; end if;
 insert into profiles(id,full_name,role,active) values(uid,trim(nm),rl,act)
  on conflict(id) do update set full_name=excluded.full_name,role=excluded.role,active=excluded.active;
 delete from members where user_id=uid;
 insert into members select p,uid from unnest(coalesce(projs,'{}')) p where exists(select 1 from projects where code=p);
 insert into admin_log(actor,action,detail) values(u.id,'save_user',jsonb_build_object('user',uid,'name',nm,'role',rl,'active',act,'projects',projs)); end $$;

create function admin_add_project(c text,n text) returns void language plpgsql security definer set search_path=public as $$
declare u profiles:=_admin(); begin
 if c !~ '^[A-Z0-9-]{2,12}$' then raise exception 'Project code: 2 to 12 capital letters, numbers or dashes'; end if;
 if nullif(trim(n),'') is null then raise exception 'Project name is required'; end if;
 insert into projects values(c,trim(n));
 insert into admin_log(actor,action,detail) values(u.id,'add_project',jsonb_build_object('code',c,'name',n)); end $$;

create function admin_save_mail(pj text,fn text,fe text,rt text,cs text[],ce text[],en boolean) returns void language plpgsql security definer set search_path=public as $$
declare u profiles:=_admin(); x text; begin
 if not exists(select 1 from projects where code=pj) then raise exception 'Project not found'; end if;
 foreach x in array array_cat(array_cat(coalesce(cs,'{}'),coalesce(ce,'{}')),array[nullif(fe,''),nullif(rt,'')]) loop
  if x is not null and x !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Not a valid email address: %',x; end if; end loop;
 insert into project_mail(project,from_name,from_email,reply_to,cc_stspl,cc_external,enabled)
  values(pj,nullif(trim(fn),''),lower(nullif(trim(fe),'')),lower(nullif(trim(rt),'')),coalesce(cs,'{}'),coalesce(ce,'{}'),en)
  on conflict(project) do update set from_name=excluded.from_name,from_email=excluded.from_email,reply_to=excluded.reply_to,cc_stspl=excluded.cc_stspl,cc_external=excluded.cc_external,enabled=excluded.enabled;
 insert into admin_log(actor,action,detail) values(u.id,'save_mail',jsonb_build_object('project',pj,'from',fe,'reply_to',rt,'cc_stspl',cs,'cc_external',ce,'enabled',en)); end $$;

revoke execute on function _admin(),admin_overview(),admin_save_user(uuid,text,text,boolean,text[]),admin_add_project(text,text),admin_save_mail(text,text,text,text,text[],text[],boolean) from public,anon;
revoke execute on function _admin() from authenticated;
grant execute on function admin_overview(),admin_save_user(uuid,text,text,boolean,text[]),admin_add_project(text,text),admin_save_mail(text,text,text,text,text[],text[],boolean) to authenticated;
