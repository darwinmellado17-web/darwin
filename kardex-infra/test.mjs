import assert from 'node:assert/strict';
import fs from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
const db=new PGlite();
await db.exec(`
create role anon;create role authenticated;
create schema auth;
create table auth.users(id uuid primary key,email_confirmed_at timestamptz);
create function auth.uid() returns uuid stable language sql as 'select nullif(current_setting(''request.uid'',true),'''')::uuid';
`);
await db.exec(fs.readFileSync('kardex.sql','utf8'));
const uid=n=>'00000000-0000-0000-0000-0000000000'+n;
for(const [n,r,l] of [['11','cocina','NINA'],['12','cocina','BANDEJAZOS'],['13','administracion',null],['14','chef_ejecutivo',null],['15',null,null]]){
 await db.query("insert into auth.users values($1,now())",[uid(n)]);
 if(r)await db.query("insert into kardex_cocina.access values($1,$2,$3)",[uid(n),r,l]);
}
const login=n=>db.exec(`reset role;set request.uid='${uid(n)}';set role authenticated`);
const q=async(s,p=[])=>Object.values((await db.query('select '+s+' as result',p)).rows[0])[0];
const day=(await q("(now() at time zone 'America/Lima')::date::text"));
const item=()=>q("public.kardex_cocina_item('Aceite','L')");
const state=l=>q("public.kardex_cocina_state($1,$2)",[l,day]);
const rec=(n,i,k,a,note='')=>q("public.kardex_cocina_record($1,$2,$3,$4,$5,$6)",[uid(n),day,i,k,a,note]);
await login('11'); const ni=await item();
await assert.rejects(state('BANDEJAZOS'),/No autorizado/);
await rec('21',ni,'inicial',4);await rec('22',ni,'ingreso',10);await rec('22',ni,'ingreso',10);
await rec('23',ni,'salida',3);await rec('24',ni,'merma',1,'prueba');
assert.equal((await state('NINA')).rows[0].final,10);
await assert.rejects(rec('28',ni,'salida',50),/supera/);
assert.deepEqual((await state('NINA')).alerts,[]);
await login('14');assert.deepEqual((await state('NINA')).rows,[]);assert.deepEqual((await state('NINA')).moves,[]);
await login('12');const bi=await item();assert.notEqual(ni,bi);
await assert.rejects(rec('26',ni,'ingreso',7),/Insumo no disponible/);
await rec('26',bi,'ingreso',7);await q("public.kardex_cocina_close($1)",[day]);
await login('11');await q("public.kardex_cocina_close($1)",[day]);await q("public.kardex_cocina_close($1)",[day]);
await assert.rejects(rec('27',ni,'ingreso',1),/cerrado/);
for(const n of ['13','14']){
 await login(n); const s=await state('NINA');assert.equal(s.alerts.length,2);
 assert.equal((await state('BANDEJAZOS')).rows[0].final,7);
 await assert.rejects(rec('29',ni,'ingreso',1),/Solo Cocina/);
 await assert.rejects(db.query('select * from kardex_cocina.movements'),/permission denied/);
}
await login('15');await assert.rejects(state('NINA'),/no tiene acceso/);
await db.exec('set role anon');await assert.rejects(db.query('select public.kardex_cocina_profile()'),/permission denied/);
await db.close();
console.log('Aprobado: saldos, local aislado, cierre único, roles lectores, accesos anónimo y no asignado denegados.');
