/* Run from the app directory: node dashboard-analytics.test.cjs */
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const source=name=>fs.readFileSync(path.join(__dirname,name),'utf8');
const run=new Function('document','window','setInterval','Date',source('dashboard-analytics.js')+
 source('index.html').match(/<script>([\s\S]*?)<\/script>/)[1]+
 '\nreturn {render,analytics:pedidosAnalytics,setData(snapshot){data=snapshot;role=snapshot.role;tab="queue";}};');
async function verify(){
 const handlers={}, nodes={'#app':{},'#session':{}};
 const document={body:{dataset:{}},querySelector:s=>nodes[s],addEventListener:(type,fn)=>{handlers[type]=fn}};
 class FakeDate extends Date{constructor(...a){super(...(a.length?a:['2026-12-21T02:00:00Z']));}}
 const app=run(document,{},()=>{},FakeDate);
 const at='2026-12-21T02:00:00Z'; // Dec 20, 9 p.m. in Cusco.
 const approvedAt=at, prior='2026-12-19T18:00:00Z';
 const product=(name,props={})=>({name,unit:'kg',group:'Verduras',requested:4,approved:4,price:10,...props});
 const orders=[
  {id:'o1',store:'NINA',area:'NINA COCINA',at,neededOn:'2026-12-21',approvedAt,lines:[product('Tomate',{received:3,events:[{good:3,missing:1}]}),product('Lechuga',{group:'ORGÁNICA CHOCCO',unit:'und',received:4}),product('Pimiento'),product('Zanahoria',{fromStock:4,received:4})]},
  {id:'o2',store:'NINA',area:'NINA BARRA',at:prior,approvedAt,lines:[product('Limón',{received:4,fromStock:2,events:[{good:2,missing:2},{good:2}]})]},
  {id:'o3',store:'BANDEJAZOS',area:'BANDEJAZOS COCINA',at,approvedAt,lines:[product('Arroz',{group:'Abarrotes',received:4})]},
  {id:'pending',store:'NINA',area:'NINA COCINA',at,lines:[product('Coliflor',{approved:0})]},
  {id:'cancelled',store:'BANDEJAZOS',area:'BANDEJAZOS SALÓN',at,cancelledAt:at,lines:[product('No contar')]},
 ];
 const period={start:'2026-12-01',end:'2027-01-01'}, key=o=>o.neededOn||o.at.slice(0,10);
 const greens=app.analytics.sections(orders,period,key,l=>l.group,'NINA').find(s=>s.section==='Verduras');
 assert.deepEqual([greens.lines,greens.complete,greens.issue,greens.pending,greens.incident,greens.requested],[3,1,1,1,1,100]);
 assert.deepEqual(greens.amounts,[['kg',10]]);
 const uncertain=app.analytics.sections([{...orders[1],lines:[product('Limón',{received:2,fromStock:2,events:[{good:2,missing:2}]})]}],period,key,l=>l.group,'NINA')[0];
 assert.deepEqual([uncertain.complete,uncertain.issue,uncertain.pending,uncertain.requested],[0,0,1,20]);
 assert.deepEqual(app.analytics.ranking(orders,'BANDEJAZOS SALÓN',period,key),[]);
 assert.deepEqual(app.analytics.ranking(orders,'NINA COCINA',period,key).map(x=>x.name),['Tomate','Lechuga','Pimiento','Zanahoria','Coliflor']);
 const dec20={start:'2026-12-20',end:'2026-12-21'};
 assert.equal(app.analytics.sections(orders,dec20,key,l=>l.group,'NINA').length,0);
 app.setData({role:'Administrador',orders,products:[],alerts:[]});
 app.render();
 assert.match(nodes['#app'].innerHTML,/Dashboard/);
 handlers.click({target:{closest:()=>({dataset:{action:'tab',id:'dashboard'}})}});
 assert.match(nodes['#app'].innerHTML,/Total solicitado del mes/);
 assert.match(nodes['#app'].innerHTML,/01\/12\/2026 – 31\/12\/2026/);
 assert.match(nodes['#app'].innerHTML,/4 pedidos<\/p>/);
 assert.match(nodes['#app'].innerHTML,/Entregas por sección/);
 assert.match(nodes['#app'].innerHTML,/ORGÁNICA CHOCCO/);
 assert.match(nodes['#app'].innerHTML,/BANDEJAZOS SALÓN/);
 assert.match(nodes['#app'].innerHTML,/Más pedidos/);
 assert.match(nodes['#app'].innerHTML,/Menos pedidos/);
 assert.doesNotMatch(nodes['#app'].innerHTML,/No contar/);
 handlers.change({target:{id:'dashDeliveryStore',value:'BANDEJAZOS',dataset:{},matches:()=>false}});
 assert.match(nodes['#app'].innerHTML,/<option selected>BANDEJAZOS<\/option>/);
 const delivery=nodes['#app'].innerHTML.split('Entregas por sección')[1].split('Comparativo por local')[0];
 assert.match(delivery,/Abarrotes/);
 assert.doesNotMatch(delivery,/ORGÁNICA CHOCCO|<strong>Verduras/);
 handlers.change({target:{id:'dashArea',value:'NINA COCINA',dataset:{},matches:()=>false}});
 const ranking=nodes['#app'].innerHTML.split('Productos más y menos pedidos por área')[1];
 assert.match(ranking,/<option selected>NINA COCINA<\/option>/);
 assert.doesNotMatch(ranking,/<h2><span[^>]*>BANDEJAZOS/);
 console.log('Dashboard model, navigation and filter tests passed');
}
verify().catch(err=>{console.error(err);process.exitCode=1});
