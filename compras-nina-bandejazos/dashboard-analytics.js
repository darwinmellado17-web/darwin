/* PEDIDOS report calculations. No writes, and no assumption that a missing receipt is a failed delivery. */
const pedidosAnalytics = (() => {
 const amount = value => Number(value)||0;
 const milli = value => Math.round(amount(value)*1000);
 const norm = value => String(value??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').trim().toLowerCase();
 const inside = (d,p) => d>=p.start&&d<p.end;
 function ranking(orders,areaId,period,dateOf){
  const entries=new Map();
  for(const o of orders){
   if(o.cancelledAt||o.area!==areaId||!inside(dateOf(o),period))continue;
   const seen=new Set();
   for(const l of o.lines){
    if(milli(l.requested)<=0)continue;
    const key=norm(l.name)+'|'+norm(l.unit);
    const item=entries.get(key)||{name:l.name,unit:l.unit,count:0,quantity:0};
    if(!seen.has(key))item.count++;
    seen.add(key);
    item.quantity+=milli(l.requested);
    entries.set(key,item);
   }
  }
  return [...entries.values()].map(item=>({...item,quantity:item.quantity/1000}));
 }
 function sections(orders,period,dateOf,sectionOf,store){
  const entries=new Map();
  for(const o of orders){
   if(!o.approvedAt||o.cancelledAt||(store&&o.store!==store)||!inside(dateOf(o),period))continue;
   for(const l of o.lines){
    const fromStock=milli(l.fromStock);
    const approved=Math.max(0,milli(l.approved)-fromStock);
    if(!approved)continue;
    const section=sectionOf(l)||'Sin sección';
    const entry=entries.get(section)||{section,orders:new Set(),lines:0,requested:0,amounts:new Map(),reviewed:0,complete:0,issue:0,incident:0,pending:0};
    const accepted=Math.min(approved,Math.max(0,milli(l.received)));
    const evidence=(l.events||[]).filter(e=>typeof e.good==='number');
    const difference=evidence.some(e=>milli(e.bad)>0||milli(e.missing)>0||e.kind==='Entrega no realizada'||e.note==='No llegó el pedido');
    // Receipt capture currently reports against the whole approved line, so
    // mixed warehouse/supplier receipts are not attributable to a supplier.
    const mixed=fromStock>0;
    const full=!mixed&&accepted>=approved;
    const issue=!mixed&&!full&&(difference||milli(l.waived)>0||Boolean(o.finalReceipt));
    entry.lines++;
    entry.orders.add(o.id);
    entry.requested+=approved/1000*amount(l.price);
    entry.amounts.set(l.unit,(entry.amounts.get(l.unit)||0)+approved);
    if(full)entry.complete++;
    if(issue)entry.issue++;
    if(!mixed&&(difference||issue))entry.incident++;
    if(!full&&!issue)entry.pending++;
    entry.reviewed=entry.complete+entry.issue;
    entries.set(section,entry);
   }
  }
  return [...entries.values()].sort((a,b)=>b.issue-a.issue||b.incident-a.incident||a.section.localeCompare(b.section,'es')).map(e=>({
   ...e, orders:e.orders.size, amounts:[...e.amounts.entries()].map(([unit,count])=>[unit,count/1000])
  }));
 }
 return {ranking,sections};
})();
