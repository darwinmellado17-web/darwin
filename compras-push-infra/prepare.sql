-- Provision in test first. No schedules or notifications enabled by this file.
begin;
create table compras.push_devices (
 endpoint text primary key, owner_id uuid not null, subscription jsonb not null,
 since timestamptz not null default clock_timestamp()
);
create index push_devices_owner on compras.push_devices(owner_id);
create table compras.push_delivery (
 alert_id uuid not null, endpoint text not null references compras.push_devices(endpoint) on delete cascade,
 attempts int not null default 1, lease_until timestamptz not null,
 done boolean not null default false, primary key(alert_id,endpoint)
);
alter table compras.push_devices enable row level security;
alter table compras.push_delivery enable row level security;
revoke all on compras.push_devices,compras.push_delivery from public,anon,authenticated;
create function public.compras_push_key() returns text language sql stable security definer set search_path='' as $$
 select decrypted_secret from vault.decrypted_secrets
 where name='pedidos_push_public' and auth.uid() is not null
 and exists(select 1 from compras.actor() m where (m.admin or m.area is not null))
$$;
create function public.compras_push_enabled(p_endpoint text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from compras.push_devices where endpoint=p_endpoint and owner_id=auth.uid())
$$;
create function public.compras_push_add(p_subscription jsonb) returns void language plpgsql security definer set search_path='' as $$
declare ep text:=p_subscription->>'endpoint';
begin
 if public.compras_push_key() is null then raise exception 'No autorizado';end if;
 if ep is null or length(ep)>2048 or ep !~ '^https://fcm\.googleapis\.com/fcm/send/[A-Za-z0-9:_-]+$'
 or coalesce(p_subscription#>>'{keys,p256dh}','') !~ '^[A-Za-z0-9_-]{87}$'
 or coalesce(p_subscription#>>'{keys,auth}','') !~ '^[A-Za-z0-9_-]{22}$'
 then raise exception 'Suscripción de Android Chrome no compatible';end if;
 insert into compras.push_devices(endpoint,owner_id,subscription)
 values(ep,auth.uid(),jsonb_build_object('endpoint',ep,'keys',p_subscription->'keys'))
 on conflict(endpoint) do update set owner_id=excluded.owner_id,subscription=excluded.subscription,since=clock_timestamp()
 where compras.push_devices.owner_id=auth.uid();
 if not found then raise exception 'Desactiva y vuelve a activar las notificaciones en este celular';end if;
end $$;
create function public.compras_push_remove(p_endpoint text) returns void language sql security definer set search_path='' as $$
 delete from compras.push_devices where endpoint=p_endpoint and owner_id=auth.uid()
$$;
create function public.compras_push_claim() returns table(alert_id uuid, endpoint text, subscription jsonb, kind text, attempt int)
language sql security definer set search_path='' as $$
 with candidates as (
  select distinct a.id,d.endpoint,a.at,
   case when a.recipient is null then 'new' else 'approved' end kind
  from compras.alerts a join compras.orders o on o.id=a.order_id
  join compras.push_devices d on d.since<=a.at
  join auth.users u on u.id=d.owner_id and u.email_confirmed_at is not null
  join compras.members m on lower(m.email)=lower(u.email)
  left join compras.push_delivery sent on sent.alert_id=a.id and sent.endpoint=d.endpoint
  where o.test_archived_at is null and o.cancelled_at is null
   and a.at>now()-interval '15 minutes'
   and ((a.recipient is null and a.title='Nueva solicitud de pedido' and a.target='queue' and m.admin and o.approved_at is null)
    or (a.recipient=o.area and a.title='Pedido revisado' and a.target='mine' and o.approved_at is not null and m.area=o.area and not m.admin))
   and (sent.alert_id is null or (not sent.done and sent.attempts<3 and sent.lease_until<=now()))
  order by a.at,a.id,d.endpoint limit 40
 ), claims as (
  insert into compras.push_delivery as prev(alert_id,endpoint,lease_until)
   select c.id,c.endpoint,now()+interval '90 seconds' from candidates c
  on conflict on constraint push_delivery_pkey do update
   set attempts=prev.attempts+1,lease_until=excluded.lease_until
   where not prev.done and prev.attempts<3 and prev.lease_until<=now()
  returning prev.alert_id,prev.endpoint,prev.attempts
 )
 select c.alert_id,c.endpoint,d.subscription,q.kind,c.attempts
 from claims c join candidates q on q.id=c.alert_id and q.endpoint=c.endpoint
 join compras.push_devices d on d.endpoint=c.endpoint;
$$;
create function public.compras_push_finish(p_alert uuid,p_endpoint text,p_attempt int,p_state text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if p_state='expired' then
  delete from compras.push_devices where endpoint=p_endpoint
   and exists(select 1 from compras.push_delivery x where x.alert_id=p_alert and x.endpoint=p_endpoint and x.attempts=p_attempt and not x.done);
 elsif p_state='sent' then
  update compras.push_delivery set done=true where alert_id=p_alert and endpoint=p_endpoint and attempts=p_attempt;
 end if;
end $$;
revoke all on function public.compras_push_key(),public.compras_push_enabled(text),public.compras_push_add(jsonb),public.compras_push_remove(text),public.compras_push_claim(),public.compras_push_finish(uuid,text,int,text) from public,anon,authenticated;
grant execute on function public.compras_push_key(),public.compras_push_enabled(text),public.compras_push_add(jsonb),public.compras_push_remove(text) to authenticated;
grant execute on function public.compras_push_claim(),public.compras_push_finish(uuid,text,int,text) to service_role;
commit;