-- Opening roster only. No stock, stock movements or price records are changed.
create table compras.warehouse_opening_items (
  position smallint primary key check(position > 0),
  name text not null check(length(btrim(name)) between 1 and 150)
);

alter table compras.warehouse_opening_items enable row level security;
revoke all on table compras.warehouse_opening_items from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.compras_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare m compras.members:=compras.actor();
 reviewer boolean:=exists(select 1 from compras.receipt_reviewers r join auth.users u on lower(u.email)=r.email
  where u.id=auth.uid() and u.email_confirmed_at is not null);
begin
 if m.email is null and not reviewer then raise exception 'Tu correo todavía no tiene acceso a Compras.' using errcode='42501'; end if;
 return jsonb_build_object(
 'role',case when m.admin then 'Administrador' when reviewer then 'CONTROL' else m.area end,
 'controlEmail',case when m.admin then (select email from compras.receipt_reviewers limit 1) end,
 'members',case when m.admin then (select coalesce(jsonb_object_agg(area,email),'{}') from compras.members where area is not null) else '{}'::jsonb end,
 'openingWarehouse',case when m.admin then (
   select coalesce(jsonb_agg(jsonb_build_object('name',i.name) order by i.position),'[]')
   from compras.warehouse_opening_items i) else '[]'::jsonb end,
 'stock',case when not reviewer or coalesce(m.admin,false) then
   (select coalesce(jsonb_object_agg(st.product_id,st.quantity),'{}') from compras.stock st) else '{}'::jsonb end,
 'stockMovements',case when m.admin then (select coalesce(jsonb_agg(x.entry order by x.at desc,x.id desc),'[]')
   from (select sm.id,sm.at,jsonb_build_object('name',p.name,'unit',sm.unit,'delta',sm.delta,'at',sm.at,'reason',sm.reason,'orderId',sm.order_id,'area',o.area) entry
   from compras.stock_movements sm join compras.products p on p.id=sm.product_id left join compras.orders o on o.id=sm.order_id
   order by sm.at desc,sm.id desc limit 50) x) else '[]'::jsonb end,
 'products',case when reviewer and not coalesce(m.admin,false) then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.unit,'packQuantity',p.pack_quantity,'group',p.group_name,'category',p.category,
   'prices',(select coalesce(jsonb_agg(jsonb_build_object('at',at,'price',amount) order by id),'[]') from compras.prices where product_id=p.id)) order by p.name),'[]')
   from compras.products p where p.archived_at is null
    and exists (select 1 from compras.prices pr where pr.product_id=p.id)) end,
 'pendingProducts',case when m.admin then
   (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.unit,
    'packQuantity',p.pack_quantity,'group',p.group_name,'category',p.category,'prices','[]'::jsonb)
    order by p.name),'[]'::jsonb)
    from compras.products p where p.archived_at is null
     and not exists (select 1 from compras.prices pr where pr.product_id=p.id))
   else '[]'::jsonb end,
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
end $function$
;
