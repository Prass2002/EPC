-- Run AFTER creating users in Supabase > Authentication > Users (tick "Auto confirm user").
-- Edit the emails, names and roles below to match.
insert into projects values('PRJ1','Solar EPC Block A'),('PRJ2','Civil & Structural Works');
insert into profiles(id,full_name,role) select id,'Prasanna (Doc Controller)','DC' from auth.users where email='dc@yourcompany.com';
insert into profiles(id,full_name,role) select id,'Admin','AD' from auth.users where email='admin@yourcompany.com';
insert into profiles(id,full_name,role) select id,'Reviewer','EN' from auth.users where email='engineer@yourcompany.com';
insert into profiles(id,full_name,role) select id,'DEC User','DEC' from auth.users where email='dec@contractor.com';
insert into profiles(id,full_name,role) select id,'Client PMC','CL' from auth.users where email='client@owner.com';
-- Give every non-admin user access to project PRJ1 (repeat per project / adjust per user):
insert into members select 'PRJ1', id from profiles where role<>'AD';
