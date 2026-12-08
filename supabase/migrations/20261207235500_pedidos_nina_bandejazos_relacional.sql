create schema compras;
revoke all on schema compras from public, anon, authenticated;

create table compras.restaurants (
  code text primary key
);
create table compras.areas (
  id text primary key,
  restaurant text not null references compras.restaurants(code),
  label text not null,
  unique(restaurant,label)
);
create table compras.members (
  email text primary key check (email=lower(email)),
  area text references compras.areas(id),
  admin boolean not null default false,
  check (admin = (area is null)),
  unique(area)
);
create table compras.groups (
  name text primary key
);
create table compras.categories (
  name text primary key
);
create table compras.products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 150),
  unit text not null check (length(btrim(unit)) between 1 and 30),
  group_name text not null references compras.groups(name),
  category text references compras.categories(name),
  archived_at timestamptz,
  check ((group_name='Abarrotes')=(category is not null))
);
create unique index active_product_identity on compras.products
 (lower(name),lower(unit),group_name,coalesce(category,'')) where archived_at is null;
create table compras.prices (
  id bigint generated always as identity primary key,
  product_id uuid not null references compras.products(id),
  amount numeric(12,3) not null check (amount>=0 and amount<100000000),
  at timestamptz not null default clock_timestamp(),
  actor uuid references auth.users(id) on delete set null
);
create index prices_product_latest on compras.prices(product_id,id desc);
create table compras.orders (
  id uuid primary key default gen_random_uuid(),
  area text not null references compras.areas(id),
  requested_by uuid references auth.users(id) on delete set null,
  at timestamptz not null default clock_timestamp(),
  approved_at timestamptz,
  approved_by uuid references auth.users(id) on delete set null,
  final_at timestamptz,
  final_by uuid references auth.users(id) on delete set null,
  cancelled_at timestamptz,
  cancelled_by uuid references auth.users(id) on delete set null,
  check (final_at is null or approved_at is not null),
  check (cancelled_at is null or approved_at is null)
);
create index orders_area_date on compras.orders(area,at desc);
create table compras.order_lines (
  order_id uuid not null references compras.orders(id),
  product_id uuid not null references compras.products(id),
  price_id bigint not null references compras.prices(id),
  position integer not null,
  name text not null,
  unit text not null,
  group_name text not null references compras.groups(name),
  category text references compras.categories(name),
  requested numeric(12,3) not null check(requested>0 and requested<1000000),
  approved numeric(12,3) check(approved>=0 and approved<1000000),
  comment text not null default '' check(length(comment)<=1000),
  primary key(order_id,product_id),
  unique(order_id,position)
);
create index order_lines_product on compras.order_lines(product_id);
create table compras.receipts (
  id bigint generated always as identity primary key,
  order_id uuid not null references compras.orders(id),
  actor uuid references auth.users(id) on delete set null,
  at timestamptz not null default clock_timestamp(),
  kind text not null check(kind in ('partial','complete','missing','resolution')),
  unique(id,order_id)
);
create index receipts_order on compras.receipts(order_id,id);
create table compras.receipt_lines (
  receipt_id bigint not null,
  order_id uuid not null,
  product_id uuid not null,
  good numeric(12,3) not null default 0 check(good>=0),
  bad numeric(12,3) not null default 0 check(bad>=0),
  missing numeric(12,3) not null default 0 check(missing>=0),
  waived numeric(12,3) not null default 0 check(waived>=0),
  kind text not null,
  note text not null default '' check(length(note)<=1000),
  primary key(receipt_id,product_id),
  foreign key(receipt_id,order_id) references compras.receipts(id,order_id),
  foreign key(order_id,product_id) references compras.order_lines(order_id,product_id)
);
create index receipt_lines_order_product on compras.receipt_lines(order_id,product_id);
create table compras.alerts (
  id uuid primary key default gen_random_uuid(),
  recipient text references compras.areas(id),
  order_id uuid not null references compras.orders(id),
  title text not null,
  target text not null,
  at timestamptz not null default clock_timestamp(),
  read_at timestamptz
);
create index alerts_recipient_at on compras.alerts(recipient,at desc);
create table compras.costs (
  order_id uuid not null,
  product_id uuid not null,
  gross numeric(12,2) not null check(gross>=0),
  discount numeric(12,2) not null check(discount between 0 and gross),
  spent_at date not null,
  updated_by uuid references auth.users(id) on delete set null,
  primary key(order_id,product_id),
  foreign key(order_id,product_id) references compras.order_lines(order_id,product_id)
);
create table compras.audit (
  id bigint generated always as identity primary key,
  actor uuid references auth.users(id) on delete set null,
  action text not null,
  entity text,
  at timestamptz not null default clock_timestamp()
);
do $$
declare t text;
begin
 for t in select tablename from pg_catalog.pg_tables where schemaname='compras' loop
  execute format('alter table compras.%I enable row level security',t);
 end loop;
end $$;

insert into compras.restaurants values ('NINA'),('BANDEJAZOS');
insert into compras.areas select r.code||' '||v.label,r.code,v.label
 from compras.restaurants r cross join (values ('COCINA'),('BARRA'),('SALÓN')) v(label);
insert into compras.groups values ('Verduras'),('Frutas'),('Pedido especial'),('Tubérculos'),('Riko Pollo'),('Carnes'),('Acuario'),('Abarrotes'),('Hielo');
insert into compras.categories values ('Limpieza'),('Lácteos'),('Abarrotes'),('Licores y bebidas');

create function compras.actor() returns compras.members
language sql stable set search_path='' as $$
 select m.* from compras.members m join auth.users u on lower(u.email)=m.email
 where u.id=(select auth.uid()) and u.email_confirmed_at is not null
$$;

create function compras.pending(p_order uuid,p_product uuid) returns numeric
language sql stable set search_path='' as $$
 select greatest(0,l.approved-coalesce(sum(r.good+r.waived),0)) from compras.order_lines l
 left join compras.receipt_lines r using(order_id,product_id)
 where l.order_id=p_order and l.product_id=p_product group by l.approved
$$;

create function public.compras_snapshot() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare m compras.members:=compras.actor();
begin
 if m.email is null then raise exception 'Tu correo todavía no tiene acceso a Compras.' using errcode='42501'; end if;
 return jsonb_build_object(
 'role',case when m.admin then 'Administrador' else m.area end,
 'members',case when m.admin then (select coalesce(jsonb_object_agg(area,email),'{}') from compras.members where area is not null) else '{}'::jsonb end,
 'products',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'unit',p.unit,'group',p.group_name,'category',p.category,
   'prices',(select coalesce(jsonb_agg(jsonb_build_object('at',at,'price',amount) order by id),'[]') from compras.prices where product_id=p.id)) order by p.name),'[]')
   from compras.products p where p.archived_at is null),
 'orders',(select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'area',o.area,'store',a.restaurant,'at',o.at,'approvedAt',o.approved_at,
   'cancelledAt',o.cancelled_at,'finalReceipt',case when o.final_at is not null then jsonb_build_object('at',o.final_at,'by','Administrador') end,
   'lines',(select coalesce(jsonb_agg(jsonb_build_object('id',l.product_id,'name',l.name,'unit',l.unit,'group',l.group_name,'category',l.category,
    'price',p.amount,'requested',l.requested,'approved',l.approved,'comment',l.comment,'received',r.good,'waived',r.waived,
    'gross',c.gross,'discount',c.discount,'spentAt',c.spent_at,'events',coalesce(r.events,'[]')) order by l.position),'[]')
    from compras.order_lines l join compras.prices p on p.id=l.price_id
    left join compras.costs c on c.order_id=l.order_id and c.product_id=l.product_id
    left join lateral (select sum(rl.good) good,sum(rl.waived) waived,
      jsonb_agg(jsonb_build_object('at',re.at,'kind',rl.kind,'good',case when re.kind<>'resolution' then rl.good end,'bad',rl.bad,'missing',rl.missing,'note',rl.note) order by re.id) events
      from compras.receipt_lines rl join compras.receipts re on re.id=rl.receipt_id
      where rl.order_id=l.order_id and rl.product_id=l.product_id) r on true
    where l.order_id=o.id)) order by o.at),'[]')
   from compras.orders o join compras.areas a on a.id=o.area where m.admin or o.area=m.area),
 'alerts',(select coalesce(jsonb_agg(jsonb_build_object('id',x.id,'to',coalesce(x.recipient,'Administrador'),'title',x.title,'area',o.area,
   'orderId',x.order_id,'target',x.target,'at',x.at,'readAt',x.read_at) order by x.at),'[]')
   from compras.alerts x join compras.orders o on o.id=x.order_id where x.recipient is not distinct from m.area)
 );
end $$;

create function public.compras_write(action text, payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 m compras.members:=compras.actor();
 uid uuid:=auth.uid();
 oid uuid;
 pid uuid;
 rid bigint;
 o compras.orders;
 ln compras.order_lines;
 p compras.products;
 item jsonb;
 q numeric;
 good numeric;
 bad numeric;
 left_qty numeric;
 amount numeric;
 previous numeric;
 note text;
 kind text;
 target_area text;
 target_email text;
begin
 if m.email is null then raise exception 'Acceso denegado' using errcode='42501'; end if;
 if action in ('approve','cancel','close','resolve','catalog','archive','members','cost') and not m.admin then
  raise exception 'Acción reservada al administrador' using errcode='42501';
 end if;
 if action in ('approve','cancel','close','resolve','receive','cost') then
  oid:=(payload->>'id')::uuid;
  select * into o from compras.orders where id=oid and (m.admin or area=m.area) for update;
  if not found or o.cancelled_at is not null then raise exception 'Pedido no disponible'; end if;
 end if;

 case action
 when 'send' then
  if m.admin or jsonb_typeof(payload->'lines') is distinct from 'array' or jsonb_array_length(payload->'lines') not between 1 and 250 then
   raise exception 'Selecciona productos válidos';
  end if;
  oid:=(payload->>'id')::uuid;
  insert into compras.orders(id,area,requested_by) values(oid,m.area,uid);
  insert into compras.order_lines(order_id,product_id,price_id,position,name,unit,group_name,category,requested,comment)
    select oid,pd.id,pr.id,x.n,pd.name,pd.unit,pd.group_name,pd.category,(x.v->>'requested')::numeric,coalesce(x.v->>'comment','')
    from jsonb_array_elements(payload->'lines') with ordinality x(v,n)
    join compras.products pd on pd.id=(x.v->>'id')::uuid and pd.archived_at is null
    join lateral (select id from compras.prices where product_id=pd.id order by id desc limit 1) pr on true;
  if (select count(*) from compras.order_lines where order_id=oid)<>jsonb_array_length(payload->'lines') then raise exception 'Un producto ya no está disponible'; end if;
  insert into compras.alerts(order_id,title,target) values(oid,'Nueva solicitud de pedido','queue');
 when 'approve' then
  if o.approved_at is not null then raise exception 'El pedido ya se revisó'; end if;
  for ln in select * from compras.order_lines where order_id=oid loop
   q:=(payload->'amounts'->>ln.product_id::text)::numeric;
   if q is null then raise exception 'Faltan cantidades aprobadas'; end if;
   update compras.order_lines set approved=q where order_id=oid and product_id=ln.product_id;
  end loop;
  update compras.orders set approved_at=clock_timestamp(),approved_by=uid where id=oid;
  insert into compras.alerts(recipient,order_id,title,target) values(o.area,oid,'Pedido revisado','mine');
 when 'cancel' then
  if o.approved_at is not null then raise exception 'Solo se puede cancelar una solicitud pendiente'; end if;
  update compras.orders set cancelled_at=clock_timestamp(),cancelled_by=uid where id=oid;
  insert into compras.alerts(recipient,order_id,title,target) values(o.area,oid,'Solicitud cancelada','mine');
 when 'receive' then
  if m.admin or o.approved_at is null or o.final_at is not null then raise exception 'Recepción no disponible'; end if;
  kind:=payload->>'mode';
  if kind is null or kind not in ('partial','complete','missing') then raise exception 'Tipo de recepción inválido'; end if;
  if kind='missing' and (select r.kind from compras.receipts r where r.order_id=oid order by id desc limit 1)='missing' then raise exception 'El aviso de espera ya fue enviado'; end if;
  insert into compras.receipts(order_id,actor,kind) values(oid,uid,kind) returning id into rid;
  for ln in select * from compras.order_lines where order_id=oid and approved>0 loop
   left_qty:=compras.pending(oid,ln.product_id);
   item:=payload->'items'->ln.product_id::text;
   if left_qty<=0 or (kind='partial' and item is null) then continue; end if;
   good:=case kind when 'complete' then left_qty when 'partial' then coalesce((item->>'good')::numeric,0) else 0 end;
   bad:=case when kind='partial' then coalesce((item->>'bad')::numeric,0) else 0 end;
   if good<0 or bad<0 or good+bad>left_qty then raise exception 'La recepción supera la cantidad pendiente'; end if;
   note:=case kind when 'missing' then 'El área avisó que no llegó lo pendiente' when 'complete' then 'El área confirmó lo pendiente' else coalesce(item->>'comment','') end;
   insert into compras.receipt_lines(receipt_id,order_id,product_id,good,bad,missing,kind,note)
   values(rid,oid,ln.product_id,good,bad,left_qty-good-bad,
     case when kind='missing' then 'Entrega no realizada' when bad>0 then 'Producto deteriorado' when left_qty>good then 'Pedido incompleto' else 'Conforme' end,note);
  end loop;
  if not exists(select 1 from compras.receipt_lines where receipt_id=rid) then raise exception 'Indica al menos un producto pendiente'; end if;
  insert into compras.alerts(order_id,title,target) values(oid,case when kind='missing' then 'Aviso de entrega no realizada' else 'Recepción registrada por el área' end,'adminReceive');
 when 'resolve' then
  pid:=(payload->>'product')::uuid;
  q:=(payload->>'quantity')::numeric;
  note:=btrim(coalesce(payload->>'note',''));
  if o.final_at is not null or not exists(select 1 from compras.receipts r where r.order_id=oid and r.kind<>'resolution')
    or q is null or q<=0 or compras.pending(oid,pid) is null or q>compras.pending(oid,pid) or note='' then raise exception 'Acuerdo inválido'; end if;
  insert into compras.receipts(order_id,actor,kind) values(oid,uid,'resolution') returning id into rid;
  insert into compras.receipt_lines(receipt_id,order_id,product_id,waived,kind,note) values(rid,oid,pid,q,'Cierre por acuerdo',note);
  insert into compras.alerts(recipient,order_id,title,target) values(o.area,oid,'Acuerdo con el proveedor registrado','mine');
 when 'close' then
  if o.final_at is not null or not exists(select 1 from compras.receipts r where r.order_id=oid and r.kind<>'resolution')
   or exists(select 1 from compras.order_lines l where l.order_id=oid and compras.pending(oid,l.product_id)>0) then raise exception 'Resuelve lo pendiente antes de cerrar'; end if;
  update compras.orders set final_at=clock_timestamp(),final_by=uid where id=oid;
  insert into compras.alerts(recipient,order_id,title,target) values(o.area,oid,'Conformidad final registrada','mine');
 when 'catalog' then
  if jsonb_typeof(payload->'products') is distinct from 'array' or jsonb_array_length(payload->'products') not between 1 and 3000 then raise exception 'Catálogo inválido'; end if;
  perform pg_advisory_xact_lock(170213,1);
  for item in select value from jsonb_array_elements(payload->'products') loop
   pid:=nullif(item->>'id','')::uuid;
   amount:=(item->>'price')::numeric;
   if amount is null or amount<0 then raise exception 'Precio inválido'; end if;
   if pid is null then
    select id into pid from compras.products where archived_at is null and lower(name)=lower(btrim(item->>'name')) and lower(unit)=lower(btrim(item->>'unit'))
      and group_name=item->>'group' and category is not distinct from nullif(item->>'category','');
   end if;
   if pid is null then
    insert into compras.products(name,unit,group_name,category) values(btrim(item->>'name'),btrim(item->>'unit'),item->>'group',nullif(item->>'category','')) returning id into pid;
   else
    update compras.products set name=btrim(item->>'name'),unit=btrim(item->>'unit'),group_name=item->>'group',category=nullif(item->>'category','') where id=pid and archived_at is null;
    if not found then raise exception 'Producto archivado o inexistente'; end if;
   end if;
   select pr.amount into previous from compras.prices pr where product_id=pid order by id desc limit 1;
   if previous is distinct from amount then insert into compras.prices(product_id,amount,actor) values(pid,amount,uid); end if;
  end loop;
 when 'archive' then
  perform pg_advisory_xact_lock(170213,1);
  update compras.products set archived_at=clock_timestamp() where id=(payload->>'id')::uuid and archived_at is null;
  if not found then raise exception 'El producto no está disponible'; end if;
 when 'members' then
  target_area:=payload->>'area';
  target_email:=lower(btrim(coalesce(payload->>'email','')));
  if not exists(select 1 from compras.areas where id=target_area) then raise exception 'Área inválida'; end if;
  if target_email='' then delete from compras.members where area=target_area;
  else
   if target_email !~ '^[^ @]+@[^ @]+[.][^ @]+$' then raise exception 'Correo inválido'; end if;
   insert into compras.members(email,area) values(target_email,target_area)
   on conflict(area) do update set email=excluded.email;
  end if;
 when 'cost' then
  pid:=(payload->>'product')::uuid;
  if not exists(select 1 from compras.order_lines where order_id=oid and product_id=pid and approved>0) then raise exception 'Producto no aprobado'; end if;
  insert into compras.costs(order_id,product_id,gross,discount,spent_at,updated_by)
  values(oid,pid,(payload->>'gross')::numeric,coalesce((payload->>'discount')::numeric,0),(payload->>'date')::date,uid)
  on conflict(order_id,product_id) do update set gross=excluded.gross,discount=excluded.discount,spent_at=excluded.spent_at,updated_by=uid;
 when 'read' then
  update compras.alerts set read_at=clock_timestamp() where recipient is not distinct from m.area and read_at is null
   and ((payload->>'id') is null or id=(payload->>'id')::uuid);
 else raise exception 'Acción no reconocida';
 end case;
 if action<>'read' then
  insert into compras.audit(actor,action,entity) values(uid,action,coalesce(oid::text,payload->>'id',target_area));
 end if;
 return public.compras_snapshot();
end $$;

revoke all on function public.compras_snapshot(),public.compras_write(text,jsonb) from public, anon, authenticated;
grant execute on function public.compras_snapshot(),public.compras_write(text,jsonb) to authenticated;
