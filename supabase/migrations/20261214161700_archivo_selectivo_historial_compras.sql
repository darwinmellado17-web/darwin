
begin;
-- Grant exactly one confirmed PEDIDOS administrator through a private table.
-- Provision that UUID separately from this source, in the verified deployment.
create table compras.history_archive_owner (
 singleton boolean primary key default true check (singleton),
 user_id uuid not null references auth.users(id) on delete cascade
);
create table compras.history_archived (
 order_id uuid primary key references compras.orders(id),
 archived_at timestamptz not null default clock_timestamp(),
 archived_by uuid references auth.users(id) on delete set null
);
alter table compras.history_archive_owner enable row level security;
alter table compras.history_archived enable row level security;
revoke all on compras.history_archive_owner,compras.history_archived from PUBLIC,anon,authenticated;

create function compras.is_history_archive_owner() returns boolean
language sql stable security definer set search_path='' as $$
  select exists(
    select 1 from compras.history_archive_owner a
    join auth.users u on u.id=a.user_id
    join compras.members m on m.email=lower(u.email)
    where a.user_id=(select auth.uid()) and m.admin and u.email_confirmed_at is not null
  )
$$;
revoke all on function compras.is_history_archive_owner() from PUBLIC,anon,authenticated;

create function public.compras_historial_archivo_estado() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  if not compras.is_history_archive_owner() then
    return jsonb_build_object('canArchive',false,'archivedIds','[]'::jsonb);
  end if;
  return jsonb_build_object('canArchive',true,'archivedIds',
    coalesce((select jsonb_agg(a.order_id) from compras.history_archived a),'[]'::jsonb));
end
$$;
create function public.compras_historial_archivo(p_order uuid,p_archive boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare changed integer;
begin
  if not compras.is_history_archive_owner() then
    raise exception 'Solo el propietario puede archivar pedidos del historial.' using errcode='42501';
  end if;
  if p_order is null or p_archive is null then
    raise exception 'Selecciona un pedido y una acción.' using errcode='22023';
  end if;
  perform 1 from compras.orders where id=p_order and test_archived_at is null for update;
  if not found then raise exception 'El pedido ya no está disponible.' using errcode='P0002'; end if;
  if p_archive then
    insert into compras.history_archived(order_id,archived_by) values(p_order,auth.uid()) on conflict(order_id) do nothing;
  else
    delete from compras.history_archived where order_id=p_order;
  end if;
  get diagnostics changed=row_count;
  if changed=1 then
    insert into compras.audit(actor,action,entity)
    values(auth.uid(),case when p_archive then 'archive_order_history' else 'restore_order_history' end,p_order::text);
  end if;
  return public.compras_historial_archivo_estado();
end
$$;
revoke all on function public.compras_historial_archivo_estado(),public.compras_historial_archivo(uuid,boolean) from PUBLIC,anon,authenticated;
grant execute on function public.compras_historial_archivo_estado(),public.compras_historial_archivo(uuid,boolean) to authenticated;
-- Disable the previous bulk path server-side, including already open clients.
revoke execute on function public.compras_clear_test_orders(text) from PUBLIC,anon,authenticated;
commit;
