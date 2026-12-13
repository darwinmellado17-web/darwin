const kindToBody={new:'Hay un pedido nuevo por revisar.',approved:'Tu área tiene un pedido aprobado.'};
self.addEventListener('push',event=>{
 let data;try{data=event.data?.json();}catch{return;}
 if(!data || !Object.hasOwn(kindToBody,data.kind) || !/^[0-9a-f-]{36}$/i.test(data.id||''))return;
 event.waitUntil(self.registration.showNotification('PEDIDOS',{body:kindToBody[data.kind],tag:'pedidos-'+data.id,data:{path:'./?abrir=alertas'}}));
});
self.addEventListener('notificationclick',event=>{
 event.notification.close();
 const destination=new URL('./?abrir=alertas',self.registration.scope);
 event.waitUntil((async()=>{
  const windows=await clients.matchAll({type:'window',includeUncontrolled:true});
  const existing=windows.find(client=>{const url=new URL(client.url);return url.origin===destination.origin && url.pathname===destination.pathname;});
  if(existing){existing.postMessage({type:'PEDIDOS_OPEN_ALERTS'});return existing.focus();}
  return clients.openWindow(destination.href);
 })());
});