-- Add an optional operational date without rewriting historical orders.
alter table compras.orders add column needed_on date;
comment on column compras.orders.needed_on is 'Fecha requerida (Lima) elegida al enviar el pedido; NULL en versiones anteriores.';

-- Extend existing RPCs in place, preserving their access checks and grants.
-- Abort the migration if either expected block has changed.
do $migration$
declare
  snapshot_source text:=pg_get_functiondef('public.compras_snapshot()'::regprocedure);
  write_source text:=pg_get_functiondef('public.compras_write(text,jsonb)'::regprocedure);
  snapshot_anchor constant text:=$patch$'at',o.at,'approvedAt',o.approved_at$patch$;
  write_anchor constant text:=$patch$insert into compras.orders(id,area,requested_by) values(oid,m.area,uid);$patch$;
begin
  if (length(snapshot_source)-length(replace(snapshot_source,snapshot_anchor,'')))/length(snapshot_anchor)<>1
     or (length(write_source)-length(replace(write_source,write_anchor,'')))/length(write_anchor)<>1 then
    raise exception 'RPCs de PEDIDOS cambiaron; revisar antes de migrar fecha requerida.';
  end if;
  execute replace(snapshot_source,snapshot_anchor,$patch$'at',o.at,'neededOn',o.needed_on,'approvedAt',o.approved_at$patch$);
  execute replace(write_source,write_anchor,$patch$
  -- Accept older clients that omit neededOn; never infer a date for a legacy order.
  if payload ? 'neededOn' then
   if (payload->>'neededOn' is null) or (payload->>'neededOn') not in
     (to_char(statement_timestamp() at time zone 'America/Lima','YYYY-MM-DD'),
      to_char((statement_timestamp() at time zone 'America/Lima')::date+1,'YYYY-MM-DD')) then
    raise exception 'Confirma si el pedido es para hoy o mañana.' using errcode='22023';
   end if;
  end if;
  insert into compras.orders(id,area,requested_by,needed_on) values(oid,m.area,uid,(payload->>'neededOn')::date);
  $patch$);
end
$migration$;
