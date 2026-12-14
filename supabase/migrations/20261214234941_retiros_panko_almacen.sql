begin;
create schema if not exists compras_retiros_privado;
revoke all on schema compras_retiros_privado from public, anon, authenticated;
create table compras_retiros_privado.retiros_panko (
 id uuid primary key,
 requested_by uuid not null,
 area text not null check (area in ('NINA COCINA','BANDEJAZOS COCINA')),
 requested numeric(12,3) not null check (requested > 0),
 requested_at timestamptz not null default clock_timestamp(),
 delivered numeric(12,3),
 decided_by uuid,
 decided_at timestamptz,
 check ((decided_at is null and delivered is null and decided_by is null) or
        (decided_at is not null and delivered is not null and delivered between 0 and requested and decided_by is not null))
);
alter table compras_retiros_privado.retiros_panko enable row level security;
create function compras_retiros_privado.panko(p_action text, p_id uuid default null, p_quantity numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $fn$
declare
 who uuid := auth.uid();
 member compras.members := compras.actor();
 pid constant uuid := 'd2f0950e-8a01-4cb9-bbd1-5d3eca071e60';
 row_ compras_retiros_privado.retiros_panko;
 available numeric;
 is_admin boolean := coalesce(member.admin,false);
begin
 if who is null or (not is_admin and coalesce(member.area,'') not in ('NINA COCINA','BANDEJAZOS COCINA')) then
  raise exception 'Este acceso no puede gestionar retiros de panko.' using errcode='42501';
 end if;
 if p_action is null or p_action not in ('list','request','confirm') then raise exception 'Acción inválida.'; end if;
 if p_action <> 'list' then
  if p_id is null or p_quantity is null or p_quantity < 0 or p_quantity >= 100000000 or p_quantity <> round(p_quantity,3) then
   raise exception 'Ingresa una cantidad válida en kilos.';
  end if;
  if p_action='request' then
   if is_admin then raise exception 'Solo Cocina solicita retiros.' using errcode='42501'; end if;
   if p_quantity=0 then raise exception 'La cantidad debe ser mayor que cero.'; end if;
   select * into row_ from compras_retiros_privado.retiros_panko where id=p_id;
   if found then
    if row_.requested_by<>who or row_.requested<>p_quantity then raise exception 'Identificador de solicitud no válido.'; end if;
   else
    select s.quantity into available from compras.stock s join compras.products p on p.id=s.product_id
     where s.product_id=pid and p.archived_at is null and p.unit='kg';
    if available is null or p_quantity>available then raise exception 'La cantidad solicitada supera el stock disponible.'; end if;
    insert into compras_retiros_privado.retiros_panko(id,requested_by,area,requested)
     values (p_id,who,member.area,p_quantity) on conflict(id) do nothing;
    if not found and not exists(select 1 from compras_retiros_privado.retiros_panko where id=p_id and requested_by=who and requested=p_quantity) then
     raise exception 'Identificador de solicitud no válido.';
    end if;
   end if;
  else
   if not is_admin then raise exception 'Solo Administración confirma la entrega.' using errcode='42501'; end if;
   select * into row_ from compras_retiros_privado.retiros_panko where id=p_id for update;
   if not found then raise exception 'No se encontró este retiro.'; end if;
   if row_.decided_at is not null then
    if row_.delivered<>p_quantity then raise exception 'El retiro ya está cerrado.'; end if;
   else
    if p_quantity>row_.requested then raise exception 'No se puede entregar más de lo solicitado.'; end if;
    if p_quantity>0 then
     perform 1 from compras.products where id=pid and unit='kg' and archived_at is null for update;
     if not found then raise exception 'Panko no está habilitado en kilos.'; end if;
     update compras.stock set quantity=quantity-p_quantity where product_id=pid and quantity>=p_quantity;
     if not found then raise exception 'Stock insuficiente para confirmar la entrega.'; end if;
     insert into compras.stock_movements(request_id,product_id,delta,unit,reason,actor)
      values(gen_random_uuid(),pid,-p_quantity,'kg','Retiro de Panko · '||row_.area||' · '||p_id::text,who);
    end if;
    update compras_retiros_privado.retiros_panko set delivered=p_quantity,decided_at=clock_timestamp(),decided_by=who where id=p_id;
    insert into compras.audit(actor,action,entity) values(who,'warehouse_panko_withdrawal',p_id::text);
   end if;
  end if;
 end if;
 return coalesce((select jsonb_agg(to_jsonb(x) order by (x.decided_at is not null), x.requested_at desc)
  from (select id,area,requested,requested_at,delivered,decided_at from compras_retiros_privado.retiros_panko
        where is_admin or requested_by=who order by (decided_at is not null), requested_at desc limit 75) x),'[]'::jsonb);
end
$fn$;
revoke all on function compras_retiros_privado.panko(text,uuid,numeric) from public, anon, authenticated;
grant usage on schema compras_retiros_privado to authenticated;
grant execute on function compras_retiros_privado.panko(text,uuid,numeric) to authenticated;
create function public.compras_retiro_panko(p_action text, p_id uuid default null, p_quantity numeric default null)
returns jsonb language sql security invoker set search_path = ''
return compras_retiros_privado.panko(p_action,p_id,p_quantity);
revoke all on function public.compras_retiro_panko(text,uuid,numeric) from public, anon, authenticated;
grant execute on function public.compras_retiro_panko(text,uuid,numeric) to authenticated;
commit;
