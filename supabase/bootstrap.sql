begin;
create schema bandejazos;
revoke all on schema bandejazos from public;

create table bandejazos.members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('viewer','editor'))
);
create table bandejazos.categories (
  name text primary key
);
insert into bandejazos.categories values ('Carnes'),('Verduras'),('Frutas'),('Abarrotes'),('Especias'),('Otros');
create table bandejazos.suppliers (
  name text primary key check (btrim(name)<>'')
);
create table bandejazos.ingredients (
  id text primary key, name text not null check (btrim(name)<>''),
  category text not null references bandejazos.categories(name),
  supplier text references bandejazos.suppliers(name),
  quantity numeric not null check (quantity>0), unit text not null check (btrim(unit)<>''),
  price numeric check (price>=0), updated date,
  workbook_sheet text, workbook_cell text
);
create table bandejazos.subrecipes (
  id text primary key, name text not null check (btrim(name)<>''),
  yield_quantity numeric not null check (yield_quantity>0),
  unit text not null check (btrim(unit)<>''),
  workbook_sheet text, workbook_cell text, batch_cost numeric check (batch_cost>=0)
);
create table bandejazos.dishes (
  id text primary key, name text not null check (btrim(name)<>''),
  category text, current_price numeric check (current_price>=0),
  yield_quantity integer not null check (yield_quantity>0),
  created date, modified date, suspended boolean not null default false,
  custom boolean not null default false, position integer not null,
  workbook_sheet text, workbook_cell text, cost_sheet text, cost_cell text
);
create table bandejazos.dish_pricing (
  dish_id text references bandejazos.dishes(id) on delete cascade,
  profile text check (profile in ('high','mid')),
  ingredient_percent numeric not null check (ingredient_percent>0 and ingredient_percent<=100),
  tax_percent numeric not null check (tax_percent between 0 and 100),
  service_percent numeric not null check (service_percent between 0 and 100),
  primary key (dish_id,profile)
);
create table bandejazos.dish_lines (
  dish_id text references bandejazos.dishes(id) on delete cascade,
  position integer check (position>0),
  ingredient_id text references bandejazos.ingredients(id) on delete restrict,
  subrecipe_id text references bandejazos.subrecipes(id) on delete restrict,
  name text, quantity numeric not null check (quantity>0),
  waste numeric not null check (waste between 0 and 100),
  unit text, legacy_cost numeric check (legacy_cost>=0),
  workbook_sheet text, workbook_cell text, sauce_override boolean not null default false,
  check (num_nonnulls(ingredient_id,subrecipe_id)<=1),
  primary key (dish_id,position)
);
create table bandejazos.quotations (
  id text primary key, ingredient_id text not null references bandejazos.ingredients(id) on delete restrict,
  supplier text not null references bandejazos.suppliers(name),
  quoted_on date not null, quantity numeric not null check (quantity>0),
  unit text not null check (btrim(unit)<>''), price numeric not null check (price>=0),
  position integer not null
);
create table bandejazos.workbook (
  singleton boolean primary key default true check (singleton),
  revision bigint not null default 0,
  cells jsonb not null default '{}'::jsonb,
  sauce_links jsonb not null default '[]'::jsonb,
  changed_at timestamptz not null default now(),
  changed_by uuid references auth.users(id) on delete set null
);
insert into bandejazos.workbook default values;

create index ingredients_category on bandejazos.ingredients(category);
create index ingredients_supplier on bandejazos.ingredients(supplier);
create index dish_lines_ingredient on bandejazos.dish_lines(ingredient_id);
create index dish_lines_subrecipe on bandejazos.dish_lines(subrecipe_id);
create index quotations_ingredient on bandejazos.quotations(ingredient_id,quoted_on desc);
create index quotations_supplier on bandejazos.quotations(supplier);

create function bandejazos.assert_member(write_access boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not exists (select 1 from bandejazos.members m where m.user_id=(select auth.uid())
    and (not write_access or m.role='editor')) then
    raise exception 'Acceso a Bandejazos no autorizado' using errcode='42501';
  end if;
end $$;

create function bandejazos.write_catalog(payload jsonb)
returns void language plpgsql security invoker set search_path='' as $$
begin
  insert into bandejazos.suppliers
  select distinct btrim(x->>'provider') from (
    select x from jsonb_array_elements(payload->'items') x
    union all select x from jsonb_array_elements(payload->'offers') x
  ) data where nullif(btrim(x->>'provider'),'') is not null on conflict do nothing;

  insert into bandejazos.ingredients
  select x->>'id',x->>'name',x->>'category',nullif(btrim(x->>'provider'),''),
    (x->>'qty')::numeric,x->>'unit',(x->>'price')::numeric,nullif(x->>'updated','')::date,
    x->'ref'->>0,x->'ref'->>1
  from jsonb_array_elements(payload->'items') x
  on conflict(id) do update set name=excluded.name,category=excluded.category,supplier=excluded.supplier,
    quantity=excluded.quantity,unit=excluded.unit,price=excluded.price,updated=excluded.updated,
    workbook_sheet=excluded.workbook_sheet,workbook_cell=excluded.workbook_cell;
  insert into bandejazos.subrecipes
  select x->>'id',x->>'name',(x->>'qty')::numeric,x->>'unit',x->'ref'->>0,x->'ref'->>1,(x->>'price')::numeric
  from jsonb_array_elements(payload->'subs') x
  on conflict(id) do update set name=excluded.name,yield_quantity=excluded.yield_quantity,unit=excluded.unit,
    workbook_sheet=excluded.workbook_sheet,workbook_cell=excluded.workbook_cell,batch_cost=excluded.batch_cost;

  insert into bandejazos.dishes
  select x->>'id',x->>'name',x->>'category',(x->>'price')::numeric,coalesce((x->>'yieldQty')::integer,1),
    nullif(x->>'date','')::date,nullif(x->>'modified','')::date,
    coalesce((x->>'suspended')::boolean,false),coalesce((x->>'custom')::boolean,false),n,
    x->'ref'->>0,x->'ref'->>1,x->'costRef'->>0,x->'costRef'->>1
  from jsonb_array_elements(payload->'dishes') with ordinality t(x,n)
  on conflict(id) do update set name=excluded.name, category=excluded.category,current_price=excluded.current_price,
    yield_quantity=excluded.yield_quantity,created=excluded.created,modified=excluded.modified,suspended=excluded.suspended,
    custom=excluded.custom,position=excluded.position,workbook_sheet=excluded.workbook_sheet,workbook_cell=excluded.workbook_cell,
    cost_sheet=excluded.cost_sheet,cost_cell=excluded.cost_cell;

  delete from bandejazos.dish_lines;
  insert into bandejazos.dish_lines
  select d->>'id',n,i.id,s.id,x->>'name',(x->>'qty')::numeric,coalesce((x->>'merma')::numeric,0),
    x->>'unit',(x->>'fallback')::numeric,x->'source'->>0,x->'source'->>1,coalesce((x->>'sauceOverride')::boolean,false)
  from jsonb_array_elements(payload->'dishes') d
  cross join lateral jsonb_array_elements(d->'lines') with ordinality t(x,n)
  left join bandejazos.ingredients i on i.id=x->>'item'
  left join bandejazos.subrecipes s on s.id=x->>'item'
  where x->>'item' is null or i.id is not null or s.id is not null;
  if (select count(*) from bandejazos.dish_lines) <>
     (select coalesce(sum(jsonb_array_length(d->'lines')),0) from jsonb_array_elements(payload->'dishes') d) then
    raise exception 'Una línea de receta usa un insumo que no existe' using errcode='23503';
  end if;

  delete from bandejazos.dish_pricing;
  insert into bandejazos.dish_pricing
  select d->>'id',profile,(r->>'mpd')::numeric,(r->>'tax')::numeric,(r->>'service')::numeric
  from jsonb_array_elements(payload->'dishes') d
  cross join lateral jsonb_each(coalesce(d->'rules','{}'::jsonb)) t(profile,r);

  delete from bandejazos.quotations;
  insert into bandejazos.quotations
  select x->>'id',x->>'itemId',btrim(x->>'provider'),(x->>'date')::date,
    (x->>'qty')::numeric,x->>'unit',(x->>'price')::numeric,n
  from jsonb_array_elements(payload->'offers') with ordinality t(x,n);
  if exists(select 1 from bandejazos.ingredients i where i.workbook_sheet is not null
    and not exists(select 1 from jsonb_array_elements(payload->'items') x where x->>'id'=i.id))
    or exists(select 1 from bandejazos.subrecipes s where s.workbook_sheet is not null
    and not exists(select 1 from jsonb_array_elements(payload->'subs') x where x->>'id'=s.id)) then
    raise exception 'El registro está vinculado a las fórmulas importadas' using errcode='23503';
  end if;
  delete from bandejazos.dishes d where not exists (select 1 from jsonb_array_elements(payload->'dishes') x where x->>'id'=d.id);
  delete from bandejazos.ingredients i where not exists (select 1 from jsonb_array_elements(payload->'items') x where x->>'id'=i.id);
  delete from bandejazos.subrecipes s where not exists (select 1 from jsonb_array_elements(payload->'subs') x where x->>'id'=s.id);
end $$;

create function bandejazos.read_catalog()
returns jsonb language sql stable security invoker set search_path='' as $$
select jsonb_build_object(
  'items',coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id',id,'name',name,'category',category,
    'provider',coalesce(supplier,''),'qty',quantity,'unit',unit,'price',price,'updated',updated,
    'ref',case when workbook_sheet is not null then jsonb_build_array(workbook_sheet,workbook_cell) end)) order by name,id)
    from bandejazos.ingredients),'[]'::jsonb),
  'subs',coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id',id,'name',name,'qty',yield_quantity,'unit',unit,'price',batch_cost,
    'ref',case when workbook_sheet is not null then jsonb_build_array(workbook_sheet,workbook_cell) end)) order by name)
    from bandejazos.subrecipes),'[]'::jsonb),
  'dishes',coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id',d.id,'name',d.name,'category',d.category,'price',d.current_price,
    'yieldQty',d.yield_quantity,'date',d.created,'modified',d.modified,'suspended',d.suspended,'custom',d.custom,
    'ref',case when d.workbook_sheet is not null then jsonb_build_array(d.workbook_sheet,d.workbook_cell) end,
    'costRef',case when d.cost_sheet is not null then jsonb_build_array(d.cost_sheet,d.cost_cell) end,
    'rules',(select jsonb_object_agg(profile,jsonb_build_object('mpd',ingredient_percent,'tax',tax_percent,'service',service_percent))
      from bandejazos.dish_pricing p where p.dish_id=d.id),
    'lines',coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('item',coalesce(l.ingredient_id,l.subrecipe_id),
      'name',l.name,'qty',l.quantity,'merma',l.waste,'unit',l.unit,'fallback',l.legacy_cost,'sauceOverride',l.sauce_override,
      'source',case when l.workbook_sheet is not null then jsonb_build_array(l.workbook_sheet,l.workbook_cell) end)) order by l.position)
      from bandejazos.dish_lines l where l.dish_id=d.id),'[]'::jsonb))) order by d.position) from bandejazos.dishes d),'[]'::jsonb),
  'offers',coalesce((select jsonb_agg(jsonb_build_object('id',id,'itemId',ingredient_id,'provider',supplier,
    'date',quoted_on,'qty',quantity,'unit',unit,'price',price) order by position) from bandejazos.quotations),'[]'::jsonb)
);
$$;

create function bandejazos.load_workspace() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  perform bandejazos.assert_member(false);
  return (select jsonb_build_object('revision',w.revision,'cells',w.cells,'sauceLinks',w.sauce_links,
     'catalog',bandejazos.read_catalog(),'canEdit',m.role='editor')
     from bandejazos.workbook w cross join bandejazos.members m where m.user_id=(select auth.uid()));
end $$;
create function bandejazos.save_workspace(expected_revision bigint,payload jsonb) returns bigint
language plpgsql security definer set search_path='' as $$
declare next_revision bigint;
begin
  perform bandejazos.assert_member(true);
  if expected_revision is null or jsonb_typeof(payload->'items') is distinct from 'array'
    or jsonb_typeof(payload->'subs') is distinct from 'array' or jsonb_typeof(payload->'dishes') is distinct from 'array'
    or jsonb_typeof(payload->'offers') is distinct from 'array' then
    raise exception 'Catálogo inválido' using errcode='22023';
  end if;
  update bandejazos.workbook set revision=revision+1,changed_at=now(),changed_by=(select auth.uid())
    where singleton and revision=expected_revision returning revision into next_revision;
  if not found then raise exception 'Otra persona guardó cambios. Recarga el catálogo antes de volver a editar.' using errcode='40001'; end if;
  perform bandejazos.write_catalog(payload);
  return next_revision;
end $$;

create function public.bandejazos_load() returns jsonb
language sql stable security invoker set search_path='' as $$ select bandejazos.load_workspace() $$;
create function public.bandejazos_save(expected_revision bigint,payload jsonb) returns bigint
language sql security invoker set search_path='' as $$ select bandejazos.save_workspace(expected_revision,payload) $$;

revoke all on all functions in schema bandejazos from public,anon,authenticated;
revoke all on all tables in schema bandejazos from public,anon,authenticated;
revoke all on function public.bandejazos_load(),public.bandejazos_save(bigint,jsonb) from public,anon,authenticated;
grant usage on schema bandejazos to authenticated;
grant execute on function bandejazos.load_workspace(),bandejazos.save_workspace(bigint,jsonb),
 public.bandejazos_load(),public.bandejazos_save(bigint,jsonb) to authenticated;
commit;
