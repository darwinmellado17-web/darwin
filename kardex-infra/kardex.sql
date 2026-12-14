-- Kardex Cocina. Aislado de compras y del Almacén.
begin;
create schema kardex_cocina;
revoke all on schema kardex_cocina from public, anon, authenticated;

create table kardex_cocina.access (
 user_id uuid primary key references auth.users(id) on delete cascade,
 profile text not null check(profile in ('cocina','administracion','chef_ejecutivo')),
 local text,
 check ((profile='cocina' and local is not null and local in ('NINA','BANDEJAZOS')) or (profile<>'cocina' and local is null))
);
create table kardex_cocina.items (
 id uuid primary key default gen_random_uuid(),
 label text not null check (length(trim(label)) between 1 and 120),
 unit text not null check (unit in ('kg','L','und','pqt','bolsa','caja','atd')),
 local text not null check(local in ('NINA','BANDEJAZOS')),
 unique(local,label,unit)
);
create table kardex_cocina.movements (
 id uuid primary key, local text not null check(local in ('NINA','BANDEJAZOS')),
 day date not null, item_id uuid not null references kardex_cocina.items,
 kind text not null check(kind in ('inicial','ingreso','salida','merma','ajuste_entrada','ajuste_salida')),
 amount numeric(12,3) not null check(amount>=0 and amount<1000000 and (amount>0 or kind='inicial')),
 note text not null default '' check(length(note)<=240),
 by_user uuid not null default auth.uid(),
 at timestamptz not null default clock_timestamp()
);
create index kardex_mov_day on kardex_cocina.movements(local,day);
create index kardex_mov_item on kardex_cocina.movements(item_id,day);
create unique index kardex_un_saldo_inicial on kardex_cocina.movements(item_id) where kind='inicial';
create table kardex_cocina.closures (
 local text not null check(local in ('NINA','BANDEJAZOS')),
 day date not null, report jsonb not null, by_user uuid not null default auth.uid(),
 at timestamptz not null default clock_timestamp(), primary key(local,day)
);
alter table kardex_cocina.access enable row level security;
alter table kardex_cocina.items enable row level security;
alter table kardex_cocina.movements enable row level security;
alter table kardex_cocina.closures enable row level security;

create function kardex_cocina.actor() returns kardex_cocina.access
language sql stable security invoker set search_path='' as $$
 select a.* from kardex_cocina.access a join auth.users u on u.id=a.user_id where a.user_id=auth.uid() and u.email_confirmed_at is not null
$$;
create function kardex_cocina.day_lima() returns date
language sql stable set search_path='' as $$ select (now() at time zone 'America/Lima')::date $$;

create function kardex_cocina.signed(p_kind text,p_amount numeric) returns numeric
language sql immutable set search_path='' as $$
 select case when p_kind in ('salida','merma','ajuste_salida') then -p_amount else p_amount end
$$;
create function kardex_cocina.summary(p_local text,p_day date) returns jsonb
language sql stable set search_path='' as $$
 with totals as (
 select i.id,i.label,i.unit,
 coalesce(sum(kardex_cocina.signed(m.kind,m.amount)) filter (where m.day<p_day),0) as inicial,
 coalesce(sum(m.amount) filter (where m.day=p_day and m.kind='inicial'),0) as conteo,
 coalesce(sum(m.amount) filter (where m.day=p_day and m.kind='ingreso'),0) as ingreso,
 coalesce(sum(m.amount) filter (where m.day=p_day and m.kind='salida'),0) as salida,
 coalesce(sum(m.amount) filter (where m.day=p_day and m.kind='merma'),0) as merma,
 coalesce(sum(kardex_cocina.signed(m.kind,m.amount)) filter (where m.day=p_day and m.kind in ('ajuste_entrada','ajuste_salida')),0) as ajuste,
 coalesce(sum(kardex_cocina.signed(m.kind,m.amount)),0) as final
 from kardex_cocina.items i left join kardex_cocina.movements m on m.item_id=i.id and m.local=i.local and m.day<=p_day
 where i.local=p_local group by i.id)
 select coalesce(jsonb_agg(to_jsonb(t) order by t.label,t.unit),'[]') from totals t
$$;
create function kardex_cocina.day_moves(p_local text,p_day date) returns jsonb
language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'product',i.label,'unit',i.unit,'type',m.kind,'qty',m.amount,'note',m.note,'at',m.at) order by m.at,m.id),'[]')
 from kardex_cocina.movements m join kardex_cocina.items i on i.id=m.item_id
 where m.local=p_local and m.day=p_day
$$;
create table kardex_cocina.corrections (
 id uuid primary key, local text not null check(local in ('NINA','BANDEJAZOS')),
 day date not null, item_id uuid not null references kardex_cocina.items,
 kind text not null check(kind in ('ingreso','salida','merma','ajuste_entrada','ajuste_salida')),
 amount numeric(12,3) not null check(amount>0 and amount<1000000),
 reason text not null check(length(reason) between 1 and 240), requested_by uuid not null default auth.uid(),
 requested_at timestamptz not null default clock_timestamp(), decided_by uuid, decided_at timestamptz,
 approved boolean, decision text
);
create index kardex_corrections_pending on kardex_cocina.corrections(local,requested_at) where decided_at is null;
alter table kardex_cocina.closures add column revision int not null default 1;
create table kardex_cocina.closure_previous (
 local text not null, day date not null, revision int not null, report jsonb not null,
 original_at timestamptz not null, original_by uuid not null, replaced_at timestamptz not null default clock_timestamp(),
 correction_id uuid not null references kardex_cocina.corrections,
 primary key(local,day,revision)
);
alter table kardex_cocina.corrections enable row level security;
alter table kardex_cocina.closure_previous enable row level security;

create function public.kardex_cocina_request_correction(p_id uuid,p_day date,p_item uuid,p_kind text,p_amount numeric,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); c kardex_cocina.corrections;
begin
 if a.profile is distinct from 'cocina' then raise exception 'Solo Cocina puede solicitar correcciones'; end if;
 if p_id is null or p_day is null or p_day>kardex_cocina.day_lima() or p_kind is null or p_kind not in ('ingreso','salida','merma','ajuste_entrada','ajuste_salida') or p_amount is null or p_amount<=0 or p_amount>=1000000 or round(p_amount,3)<>p_amount or p_reason is null or length(trim(p_reason)) not between 1 and 240 then raise exception 'Completa la cantidad y el motivo de la corrección'; end if;
 perform pg_advisory_xact_lock(hashtext('kardex:'||a.local));
 select * into c from kardex_cocina.corrections where id=p_id;
 if c.id is not null then
  if c.requested_by=a.user_id and c.local=a.local and c.day=p_day and c.item_id=p_item and c.kind=p_kind and c.amount=p_amount and c.reason=trim(p_reason) then return c.id; end if;
  raise exception 'Identificador ya utilizado';
 end if;
 if not exists(select 1 from kardex_cocina.items where id=p_item and local=a.local) then raise exception 'Insumo no disponible en tu local'; end if;
 if not exists(select 1 from kardex_cocina.closures where local=a.local and day>=p_day) then raise exception 'El día está abierto; registra el movimiento directamente'; end if;
 insert into kardex_cocina.corrections(id,local,day,item_id,kind,amount,reason) values(p_id,a.local,p_day,p_item,p_kind,p_amount,trim(p_reason));
 return p_id;
end $$;
create function public.kardex_cocina_corrections() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor();
begin
 if a.profile is null then raise exception 'Cuenta sin acceso'; end if;
 if a.profile='chef_ejecutivo' then return '[]'::jsonb; end if;
 return (select coalesce(jsonb_agg(to_jsonb(x) order by x.pending desc,x.requested_at desc),'[]') from (
  select c.id,c.local,c.day,i.label,i.unit,c.kind,c.amount,c.reason,c.requested_at,c.approved,c.decision,c.decided_at,c.decided_at is null as pending
  from kardex_cocina.corrections c join kardex_cocina.items i on i.id=c.item_id
  where a.profile='administracion' or c.local=a.local
  order by (c.decided_at is null) desc,c.requested_at desc limit 100)x);
end $$;
create function public.kardex_cocina_decide_correction(p_id uuid,p_approve boolean,p_decision text)
returns boolean language plpgsql security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); c kardex_cocina.corrections; t timestamptz;
begin
 if a.profile is distinct from 'administracion' then raise exception 'Solo Administración puede autorizar correcciones'; end if;
 if p_approve is null or p_decision is null or length(trim(p_decision)) not between 1 and 240 then raise exception 'Escribe el motivo de tu decisión'; end if;
 select * into c from kardex_cocina.corrections where id=p_id;
 if c.id is null then raise exception 'No existe la solicitud'; end if;
 perform pg_advisory_xact_lock(hashtext('kardex:'||c.local));
 select * into c from kardex_cocina.corrections where id=p_id for update;
 if c.decided_at is not null then
  if c.decided_by=a.user_id and c.approved=p_approve and c.decision=trim(p_decision) then return c.approved; end if;
  raise exception 'La solicitud ya fue resuelta';
 end if;
 t:=clock_timestamp();
 if p_approve then
  insert into kardex_cocina.movements(id,local,day,item_id,kind,amount,note,at)
  values(c.id,c.local,c.day,c.item_id,c.kind,c.amount,left('Corrección autorizada: '||c.reason,240),t);
  if exists(with amounts as (
    select day,sum(kardex_cocina.signed(kind,amount)) n from kardex_cocina.movements where item_id=c.item_id group by day
   ), balances as (select day,sum(n) over(order by day) total from amounts)
   select 1 from balances where day>=c.day and total<0) then raise exception 'No se aplicó: la corrección dejaría saldo negativo'; end if;
  insert into kardex_cocina.closure_previous(local,day,revision,report,original_at,original_by,correction_id)
   select local,day,revision,report,at,by_user,c.id from kardex_cocina.closures where local=c.local and day>=c.day;
  update kardex_cocina.closures z set report=jsonb_build_object('rows',kardex_cocina.summary(z.local,z.day),'moves',kardex_cocina.day_moves(z.local,z.day)),
   at=t, by_user=a.user_id, revision=z.revision+1 where z.local=c.local and z.day>=c.day;
  insert into kardex_cocina.closures(local,day,report,at)
   values(c.local,c.day,jsonb_build_object('rows',kardex_cocina.summary(c.local,c.day),'moves',kardex_cocina.day_moves(c.local,c.day)),t)
   on conflict(local,day) do nothing;
 end if;
 update kardex_cocina.corrections set decided_by=a.user_id,decided_at=t,approved=p_approve,decision=trim(p_decision) where id=c.id;
 return p_approve;
end $$;
revoke all on function public.kardex_cocina_request_correction(uuid,date,uuid,text,numeric,text),public.kardex_cocina_corrections(),public.kardex_cocina_decide_correction(uuid,boolean,text) from public,anon,authenticated;
grant execute on function public.kardex_cocina_request_correction(uuid,date,uuid,text,numeric,text),public.kardex_cocina_corrections(),public.kardex_cocina_decide_correction(uuid,boolean,text) to authenticated;

create function public.kardex_cocina_state(p_local text,p_day date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); c kardex_cocina.closures;
begin
 if a.profile is null then raise exception 'Esta cuenta no tiene acceso al Kardex'; end if;
 if p_local is null or p_local not in ('NINA','BANDEJAZOS') or p_day is null or p_day>kardex_cocina.day_lima()
 or (a.profile='cocina' and p_local<>a.local) then raise exception 'No autorizado para este local o fecha'; end if;
 select * into c from kardex_cocina.closures where local=p_local and day=p_day;
 return jsonb_build_object('profile',a.profile,'local',p_local,'day',p_day,'today',kardex_cocina.day_lima(),
  'closed',c.at is not null,'revision',c.revision,'locked',exists(select 1 from kardex_cocina.closures where local=p_local and day>=p_day),
  'rows',case when a.profile='cocina' then coalesce(c.report->'rows',kardex_cocina.summary(p_local,p_day)) else coalesce(c.report->'rows','[]'::jsonb) end,
  'moves',case when a.profile='cocina' then coalesce(c.report->'moves',kardex_cocina.day_moves(p_local,p_day)) else coalesce(c.report->'moves','[]'::jsonb) end,
  'alerts',case when a.profile='cocina' then '[]'::jsonb else
   (select coalesce(jsonb_agg(to_jsonb(x) order by x.at desc),'[]') from
   (select local,day,at,revision from kardex_cocina.closures order by at desc,day desc,local limit 60)x) end);
end $$;
create function public.kardex_cocina_profile() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor();
begin
 if a.profile is null then raise exception 'Esta cuenta no tiene acceso al Kardex'; end if;
 return jsonb_build_object('profile',a.profile,'local',a.local,'today',kardex_cocina.day_lima());
end $$;
create function public.kardex_cocina_item(p_label text,p_unit text) returns uuid
language plpgsql security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); item uuid;
begin
 if a.profile is distinct from 'cocina' then raise exception 'Solo Cocina puede registrar insumos'; end if;
 if p_label is null or length(trim(p_label)) not between 1 and 120 or p_unit is null or p_unit not in ('kg','L','und','pqt','bolsa','caja','atd') then raise exception 'Insumo o unidad no válidos'; end if;
 perform pg_advisory_xact_lock(hashtext('kardex:'||a.local));
 select id into item from kardex_cocina.items where local=a.local and lower(trim(label))=lower(trim(p_label)) and unit=p_unit;
 if item is null then insert into kardex_cocina.items(label,unit,local) values(trim(p_label),p_unit,a.local) returning id into item; end if;
 return item;
end $$;
create function public.kardex_cocina_record(p_id uuid,p_day date,p_item uuid,p_kind text,p_amount numeric,p_note text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); b numeric; prev kardex_cocina.movements;
begin
 if a.profile is distinct from 'cocina' then raise exception 'Solo Cocina puede registrar movimientos'; end if;
 if p_id is null or p_day is null or p_day>kardex_cocina.day_lima() or p_kind is null or p_kind not in ('inicial','ingreso','salida','merma','ajuste_entrada','ajuste_salida')
 or p_amount is null or p_amount<0 or p_amount>=1000000 or round(p_amount,3)<>p_amount or (p_amount=0 and p_kind<>'inicial')
 or length(coalesce(p_note,''))>240 or (p_kind in ('merma','ajuste_entrada','ajuste_salida') and trim(coalesce(p_note,''))='') then raise exception 'Movimiento, cantidad o motivo no válido'; end if;
 perform pg_advisory_xact_lock(hashtext('kardex:'||a.local));
 select * into prev from kardex_cocina.movements where id=p_id;
 if prev.id is not null then
  if prev.local=a.local and prev.by_user=a.user_id and prev.day=p_day and prev.item_id=p_item and prev.kind=p_kind and prev.amount=p_amount and prev.note=trim(coalesce(p_note,'')) then return prev.id;end if;
  raise exception 'Ya existe este movimiento; actualiza la pantalla';
 end if;
 if not exists(select 1 from kardex_cocina.items where id=p_item and local=a.local) then raise exception 'Insumo no disponible en tu local'; end if;
 if exists(select 1 from kardex_cocina.closures where local=a.local and day>=p_day) then raise exception 'El día ya está cerrado'; end if;
 if p_kind='inicial' and exists(select 1 from kardex_cocina.movements where item_id=p_item) then raise exception 'El saldo inicial solo se registra antes del primer movimiento'; end if;
 select coalesce(sum(kardex_cocina.signed(kind,amount)),0) into b from kardex_cocina.movements where item_id=p_item and day<=p_day;
 if b+kardex_cocina.signed(p_kind,p_amount)<0 then raise exception 'La salida supera el saldo'; end if;
 if kardex_cocina.signed(p_kind,p_amount)<0 and exists(
 with per_day as (select day,sum(kardex_cocina.signed(kind,amount)) net from kardex_cocina.movements where item_id=p_item and day>p_day group by day),
 balances as (select b+kardex_cocina.signed(p_kind,p_amount)+sum(net) over(order by day) balance from per_day)
 select 1 from balances where balance<0) then raise exception 'El cambio deja saldo negativo en un día posterior'; end if;
 insert into kardex_cocina.movements(id,local,day,item_id,kind,amount,note)
 values(p_id,a.local,p_day,p_item,p_kind,p_amount,trim(coalesce(p_note,'')));
 return p_id;
end $$;
create function public.kardex_cocina_close(p_day date) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a kardex_cocina.access:=kardex_cocina.actor(); r jsonb;
begin
 if a.profile is distinct from 'cocina' or p_day is null or p_day>kardex_cocina.day_lima() then raise exception 'No autorizado para cerrar'; end if;
 perform pg_advisory_xact_lock(hashtext('kardex:'||a.local));
 select report into r from kardex_cocina.closures where local=a.local and day=p_day;
 if r is not null then return r; end if;
 if exists(select 1 from kardex_cocina.closures where local=a.local and day>p_day) then raise exception 'Hay un cierre posterior'; end if;
 if exists(select 1 from kardex_cocina.movements m where m.local=a.local and m.day<p_day and not exists(select 1 from kardex_cocina.closures c where c.local=m.local and c.day=m.day)) then raise exception 'Hay un día anterior sin cerrar'; end if;
 r:=jsonb_build_object('rows',kardex_cocina.summary(a.local,p_day),'moves',kardex_cocina.day_moves(a.local,p_day));
 if exists(select 1 from jsonb_array_elements(r->'rows') j where (j->>'final')::numeric<0) then raise exception 'Hay saldos negativos'; end if;
 insert into kardex_cocina.closures(local,day,report) values(a.local,p_day,r);
 return r;
end $$;
revoke all on function public.kardex_cocina_profile(),public.kardex_cocina_state(text,date),
 public.kardex_cocina_item(text,text),public.kardex_cocina_record(uuid,date,uuid,text,numeric,text),public.kardex_cocina_close(date)
 from public,anon,authenticated;
grant execute on function public.kardex_cocina_profile(),public.kardex_cocina_state(text,date),
 public.kardex_cocina_item(text,text),public.kardex_cocina_record(uuid,date,uuid,text,numeric,text),public.kardex_cocina_close(date)
 to authenticated;
commit;