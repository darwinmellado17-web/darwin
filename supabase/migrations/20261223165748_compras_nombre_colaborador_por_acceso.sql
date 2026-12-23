create table compras.staff_display_names (
  access_role text not null,
  email text not null,
  display_name text not null check (char_length(display_name) between 1 and 80),
  updated_at timestamptz not null default now(),
  primary key(access_role,email),
  check (email=lower(btrim(email)))
);
alter table compras.staff_display_names enable row level security;
revoke all on compras.staff_display_names from public,anon,authenticated;
create function public.compras_staff_names()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m compras.members:=compras.actor();
  e text; r text; own_name text; directory jsonb:='{}'::jsonb;
begin
 if auth.uid() is null then raise exception 'Acceso denegado' using errcode='42501'; end if;
 if m.email is not null then
   e:=m.email; r:=case when m.admin then 'Administrador' else m.area end;
 else
   select rr.email into e from compras.receipt_reviewers rr join auth.users u on lower(u.email)=rr.email
     where u.id=auth.uid() and u.email_confirmed_at is not null;
   if e is null then raise exception 'Acceso denegado' using errcode='42501'; end if;
   r:='CONTROL';
 end if;
 select display_name into own_name from compras.staff_display_names where access_role=r and email=e;
 if m.admin is true then
  select coalesce(jsonb_object_agg(z.access_role,z.display_name),'{}'::jsonb) into directory from (
   select n.access_role,n.display_name from compras.staff_display_names n join compras.members x on x.email=n.email
     where n.access_role=x.area or (x.admin and x.email=e and n.access_role='Administrador')
   union all
   select n.access_role,n.display_name from compras.staff_display_names n join compras.receipt_reviewers x on x.email=n.email
     where n.access_role='CONTROL'
  ) z;
 end if;
 return jsonb_build_object('ownName',own_name,'directory',directory);
end $$;
revoke all on function public.compras_staff_names() from public,anon,authenticated;
grant execute on function public.compras_staff_names() to authenticated;
create function public.compras_save_staff_access(p_access text,p_email text,p_name text,p_expected_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare m compras.members:=compras.actor();
 target text:=lower(btrim(coalesce(p_email,'')));
 expected text:=lower(btrim(coalesce(p_expected_email,'')));
 display text:=btrim(regexp_replace(coalesce(p_name,''),'[[:space:]]+',' ','g'));
 previous text;
begin
 if auth.uid() is null or m.admin is distinct from true then raise exception 'Acción reservada al administrador' using errcode='42501'; end if;
 if p_access is null or (p_access not in ('Administrador','CONTROL') and not exists(select 1 from compras.areas where id=p_access)) then
  raise exception 'Área inválida' using errcode='22023';
 end if;
 if char_length(display)>80 or (target<>'' and char_length(display)=0) or display ~ '[[:cntrl:]]' then
  raise exception 'Escribe un nombre válido de hasta 80 caracteres' using errcode='22023';
 end if;
 if target<>'' and target !~ '^[^ @]+@[^ @]+[.][^ @]+$' then raise exception 'Correo inválido' using errcode='22023'; end if;
 -- Serialize changes to both legacy access tables. Lock in CONTROL's existing advisory order.
 perform pg_advisory_xact_lock(170213,2);
 lock table compras.members,compras.receipt_reviewers in share row exclusive mode;
 if p_access='Administrador' then
  previous:=m.email;
  if target is distinct from previous then raise exception 'El correo del administrador no se cambia aquí' using errcode='42501'; end if;
 elsif p_access='CONTROL' then select email into previous from compras.receipt_reviewers limit 1;
 else select email into previous from compras.members where area=p_access; end if;
 if coalesce(previous,'') is distinct from expected then raise exception 'El acceso cambió. Pulsa Actualizar antes de continuar.' using errcode='40001'; end if;
 if target is distinct from coalesce(previous,'') then
  if target<>'' and (exists(select 1 from compras.members x where x.email=target) or exists(select 1 from compras.receipt_reviewers x where x.email=target)) then
   raise exception 'Ese correo ya tiene otro acceso' using errcode='22023';
  end if;
  if p_access='CONTROL' then perform public.compras_set_control_access(target,expected);
  elsif p_access<>'Administrador' then perform public.compras_write('members',jsonb_build_object('area',p_access,'email',target));
  end if;
  -- Do not let the former collaborator's name follow the role.
  delete from compras.staff_display_names where access_role=p_access and email=previous;
 end if;
 if target<>'' then
  insert into compras.staff_display_names(access_role,email,display_name) values(p_access,target,display)
   on conflict(access_role,email) do update set display_name=excluded.display_name,updated_at=clock_timestamp();
 end if;
 insert into compras.audit(actor,action,entity) values(auth.uid(),'staff_display_name',p_access);
 return public.compras_staff_names();
end $$;
revoke all on function public.compras_save_staff_access(text,text,text,text) from public,anon,authenticated;
grant execute on function public.compras_save_staff_access(text,text,text,text) to authenticated;