import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {PGlite} from '@electric-sql/pglite';
const code=n=>fs.readFileSync(n,'utf8');
const html=code('../compras-nina-bandejazos/index.html');
for(const m of html.matchAll(/<script>([\s\S]*?)<\/script>/g))new vm.Script(m[1]);
const handlers={}, seen=[];
vm.runInNewContext(code('../compras-nina-bandejazos/pedidos-push-sw.js'),{URL,self:{addEventListener:(n,f)=>handlers[n]=f,registration:{scope:'https://test.local/',showNotification:async(...v)=>seen.push(v)}},clients:{matchAll:async()=>[],openWindow:async u=>seen.push(u)}});
const id='00000000-0000-0000-0000-000000000001';
function send(kind){return handlers.push({data:{json:()=>({kind,id})},waitUntil:p=>p});}
await send('new');await send('approved');await send('other');assert.equal(seen.length,2);
assert.match(seen[0][1].body,/nuevo/);assert.match(seen[1][1].body,/aprobado/);
let click;handlers.notificationclick({notification:{close(){}},waitUntil:p=>{click=p;}});await click;assert.equal(seen[2],'https://test.local/?abrir=alertas');
const db=new PGlite();
await db.exec(`
create role anon;create role authenticated;create role service_role;
create schema compras;create schema auth;create schema vault;
create table vault.decrypted_secrets(name text primary key,decrypted_secret text);
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
create function auth.uid() returns uuid stable language sql as 'select nullif(current_setting(''request.uid'',true),'''')::uuid';
create table compras.members(email text primary key,area text,admin boolean not null);
create function compras.actor() returns compras.members stable language sql as 'select m from compras.members m join auth.users u on lower(u.email)=m.email where u.id=auth.uid() and u.email_confirmed_at is not null';
create table compras.orders(id uuid primary key,area text,approved_at timestamptz,cancelled_at timestamptz,test_archived_at timestamptz);
create table compras.alerts(id uuid primary key,order_id uuid,recipient text,title text,target text,at timestamptz default now());
`);
await db.exec(code('prepare.sql'));
const people=[['11','admin','null',true],['12','nina',"'nina'",false],['13','bande',"'bande'",false]];
const uid=n=>'00000000-0000-0000-0000-0000000000'+n;
const ep=n=>'https://fcm.googleapis.com/fcm/send/Device'+n;
const subscription=n=>JSON.stringify({endpoint:ep(n),keys:{p256dh:'a'.repeat(87),auth:'a'.repeat(22)}});
await db.exec("insert into vault.decrypted_secrets values ('pedidos_push_public','public-key')");
for(const [n,email,area,admin] of people){
 await db.exec(`insert into auth.users values ('${uid(n)}','${email}',now());insert into compras.members values ('${email}',${area},${admin});`);
 await db.exec(`set request.uid='${uid(n)}';set role authenticated`);
 await db.query('select public.compras_push_add($1)',[subscription(n)]);
 await assert.rejects(db.query('select * from public.compras_push_claim()'),/permission denied/);
 await db.exec('reset role');
}
await db.exec(`
insert into compras.orders values ('${uid('21')}','bande',null,null,null),('${uid('22')}','nina',now(),null,null),('${uid('23')}','nina',null,null,now());
insert into compras.alerts(id,order_id,recipient,title,target) values
 ('${uid('31')}','${uid('21')}',null,'Nueva solicitud de pedido','queue'),
 ('${uid('32')}','${uid('22')}','nina','Pedido revisado','mine'),
 ('${uid('33')}','${uid('23')}',null,'Nueva solicitud de pedido','queue'),
 ('${uid('34')}','${uid('21')}',null,'Recepción registrada por el área','adminReceive');
`);
await db.exec('set role service_role');
const claim=()=>db.query('select * from public.compras_push_claim() order by kind');
const rows=(await claim()).rows;
assert.deepEqual(rows.map(({kind,endpoint})=>[kind,endpoint]),[['approved',ep('12')],['new',ep('11')]]);
assert.equal((await claim()).rows.length,0);
for(const row of rows)await db.query("select public.compras_push_finish($1,$2,$3,'sent')",[row.alert_id,row.endpoint,row.attempt]);
assert.equal((await claim()).rows.length,0);
await db.close();
console.log('HTML syntax, mobile notification and click, subscription access, correct recipients, archived/noise exclusion, duplicate claim prevention: OK');
