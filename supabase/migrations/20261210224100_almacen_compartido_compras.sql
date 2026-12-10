create table compras.stock (
 product_id uuid primary key references compras.products(id),
 quantity numeric(12,3) not null check(quantity>=0 and quantity<100000000)
);
create table compras.stock_movements (
 id bigint generated always as identity primary key,
 request_id uuid not null unique,
 product_id uuid not null references compras.products(id),
 order_id uuid,
 delta numeric(12,3) not null check(delta<>0 and abs(delta)<100000000),
 unit text not null,
 reason text not null check(length(btrim(reason)) between 1 and 500),
 actor uuid references auth.users(id) on delete set null,
 at timestamptz not null default clock_timestamp(),
 foreign key(order_id,product_id) references compras.order_lines(order_id,product_id),
 check(order_id is null or delta<0)
);
create index stock_movements_order_item on compras.stock_movements(order_id,product_id) where order_id is not null;
alter table compras.stock enable row level security;
alter table compras.stock_movements enable row level security;

create function compras.prevent_stock_unit_change() returns trigger
language plpgsql set search_path='' as $$
begin
 if new.unit is distinct from old.unit and exists(select 1 from compras.stock where product_id=old.id and quantity<>0) then
  raise exception 'El producto tiene stock; registra la salida o corrección antes de cambiar su unidad';
 end if;
 return new;
end $$;
create trigger stock_keeps_unit before update of unit on compras.products
for each row execute function compras.prevent_stock_unit_change();
create or replace function public.compras_snapshot() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare m compras.members:=compras.actor();
 reviewer boolean:=exists(select 1 from compras.receipt_reviewers r join auth.users u on lower(u.email)=r.email
  where u.id=auth.uid() and u.email_confirmed_at is not null);
begin
 if m.email is null and not reviewer then raise exception 'Tu correo todavía no tiene acceso a Compras.' using errcode='42501'; end if;
 return jsonb_build_object(
 'role',case when m.admin then 'Administrador' when reviewer then 'CONTROL' else m.area end,
 'controlEmail',case when m.admin then (select email from compras.receipt_reviewers limit 1) end,
 'members',case when m.admin then (select coalesce(jsonb_object_agg(area,email),'{}') from compras.members where area is not null) else '{}'::jsonb end,
 'stock',case when not reviewer or coalesce(m.admin,false) then
   (select coalesce(jsonb_object_agg(st.product_id,st.quantity),'{}') from compras.stock st) else '{}'::jsonb end,
 'stockMovements',case when m.admin then (select coalesce(jsonb_agg(x.entry order by x.at desc,x.id desc),'[]')
   from (select sm.id,sm.at,jsonb_build_object('name',p.name,'unit',sm.unit,'delta',sm.delta,'at',sm.at,'reason',sm.reason,'orderId',sm.order_id,'area',o.area) entry
   from compras.stock_movements sm join compras.products p on p.id=sm.product_id left join compras.orders o on o.id=sm.order_id
   order by sm.at desc,sm.id desc limit 50) x) else '[]'::jsonb end,
 'products',case when reviewer and not coalesce(m.admin,false) then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.unit,'packQuantity',p.pack_quantity,'group',p.group_name,'category',p.category,
   'prices',(select coalesce(jsonb_agg(jsonb_build_object('at',at,'price',amount) order by id),'[]') from compras.prices where product_id=p.id)) order by p.name),'[]')
   from compras.products p where p.archived_at is null) end,
 'orders',(select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'area',o.area,'store',a.restaurant,'at',o.at,'approvedAt',o.approved_at,
   'cancelledAt',o.cancelled_at,'finalReceipt',case when o.final_at is not null then jsonb_build_object('at',o.final_at,'by','Administrador') end,
   'lines',(select coalesce(jsonb_agg(jsonb_build_object('id',l.product_id,'name',l.name,'unit',l.unit,'group',l.group_name,'category',l.category,
    'price',case when not reviewer or coalesce(m.admin,false) then p.amount end,'requested',l.requested,'approved',l.approved,'comment',l.comment,'fromStock',coalesce((select -sum(sm.delta) from compras.stock_movements sm where sm.order_id=l.order_id and sm.product_id=l.product_id),0),'received',r.good,'waived',r.waived,
    'gross',case when not reviewer or coalesce(m.admin,false) then c.gross end,'discount',case when not reviewer or coalesce(m.admin,false) then c.discount end,'spentAt',case when not reviewer or coalesce(m.admin,false) then c.spent_at end,'events',coalesce(r.events,'[]')) order by l.position),'[]')
    from compras.order_lines l join compras.prices p on p.id=l.price_id
    left join compras.costs c on c.order_id=l.order_id and c.product_id=l.product_id
    left join lateral (select sum(rl.good) good,sum(rl.waived) waived,
      jsonb_agg(jsonb_build_object('at',re.at,'kind',rl.kind,'good',case when re.kind<>'resolution' then rl.good end,'bad',rl.bad,'missing',rl.missing,'note',rl.note) order by re.id) events
      from compras.receipt_lines rl join compras.receipts re on re.id=rl.receipt_id
      where rl.order_id=l.order_id and rl.product_id=l.product_id) r on true
    where l.order_id=o.id)) order by o.at),'[]')
   from compras.orders o join compras.areas a on a.id=o.area where o.test_archived_at is null and (m.admin or o.area=m.area or (reviewer and o.approved_at is not null))),
 'alerts',(select coalesce(jsonb_agg(jsonb_build_object('id',x.id,'to',coalesce(x.recipient,'Administrador'),'title',x.title,'area',o.area,
   'orderId',x.order_id,'target',x.target,'at',x.at,'readAt',x.read_at) order by x.at),'[]')
   from compras.alerts x join compras.orders o on o.id=x.order_id where o.test_archived_at is null and (m.admin or m.area is not null) and x.recipient is not distinct from m.area)
 );
end $$;



create function public.compras_warehouse_write(action text, payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 m compras.members:=compras.actor();
 pid uuid:=(payload->>'product')::uuid;
 oid uuid:=nullif(payload->>'order','')::uuid;
 request_key uuid:=(payload->>'request')::uuid;
 q numeric:=(payload->>'quantity')::numeric;
 product compras.products;
 ord compras.orders;
 ln compras.order_lines;
 stock_now numeric;
 issued numeric;
 movement numeric;
 reason text:=btrim(coalesce(payload->>'reason',''));
begin
 if m.admin is distinct from true then raise exception 'Acción reservada al administrador' using errcode='42501'; end if;
 if request_key is null or pid is null or q is null or q<0 or q>=100000000 or q<>round(q,3)
  then raise exception 'Cantidad inválida'; end if;
 if action not in ('entry','count','issue') or action is null then raise exception 'Movimiento inválido'; end if;
 if action='issue' then
  select * into ord from compras.orders where id=oid and approved_at is not null and final_at is null and cancelled_at is null and test_archived_at is null for update;
  if not found then raise exception 'Pedido no disponible para entregar desde almacén'; end if;
  select * into ln from compras.order_lines where order_id=oid and product_id=pid and approved>0;
  if not found then raise exception 'Producto no aprobado en el pedido'; end if;
  if exists(select 1 from compras.receipt_lines where order_id=oid and product_id=pid) then
   raise exception 'La recepción de este producto ya se registró';
  end if;
 else
  if oid is not null or reason='' then raise exception 'Indica el motivo del movimiento'; end if;
 end if;
 select * into product from compras.products where id=pid and archived_at is null for update;
 if not found then raise exception 'Producto no disponible en el catálogo'; end if;
 if exists(select 1 from compras.stock_movements where request_id=request_key) then return public.compras_snapshot(); end if;
 select coalesce((select quantity from compras.stock where product_id=pid),0) into stock_now;
 if action='issue' then
  if product.unit<>ln.unit then raise exception 'La unidad del producto cambió desde la aprobación'; end if;
  select coalesce(-sum(delta),0) into issued from compras.stock_movements where order_id=oid and product_id=pid;
  if q=0 or q>ln.approved-issued then raise exception 'La entrega supera la cantidad aprobada que queda por cubrir'; end if;
  movement:=-q;
  reason:='Entrega desde almacén';
 elsif action='count' then
  movement:=q-stock_now;
 else
  if q=0 then raise exception 'La entrada debe ser mayor que cero'; end if;
  movement:=q;
 end if;
 if movement=0 then return public.compras_snapshot(); end if;
 if stock_now+movement<0 then raise exception 'Stock insuficiente para completar la entrega'; end if;
 insert into compras.stock(product_id,quantity) values(pid,stock_now+movement)
 on conflict(product_id) do update set quantity=excluded.quantity;
 insert into compras.stock_movements(request_id,product_id,order_id,delta,unit,reason,actor)
 values(request_key,pid,oid,movement,product.unit,reason,auth.uid());
 insert into compras.audit(actor,action,entity) values(auth.uid(),'warehouse_'||action,coalesce(oid,pid)::text);
 return public.compras_snapshot();
end $$;
revoke all on function public.compras_warehouse_write(text,jsonb) from public,anon,authenticated;
grant execute on function public.compras_warehouse_write(text,jsonb) to authenticated;
