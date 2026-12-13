(() => {
const supported=()=>isSecureContext && 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
const register=()=>navigator.serviceWorker.register('./pedidos-push-sw.js');
const decode=value=>Uint8Array.from(atob(value.replace(/-/g,'+').replace(/_/g,'/').padEnd(Math.ceil(value.length/4)*4,'=')),x=>x.charCodeAt(0));
const args=sub=>({p_endpoint:sub.endpoint});
window.pedidosPush={
 supported,
 async toggle(rpc){
  if(!supported())return 'Este navegador no permite notificaciones de PEDIDOS.';
  const reg=await register();
  const current=await reg.pushManager.getSubscription();
  if(current && await rpc('compras_push_enabled',args(current))){
   await rpc('compras_push_remove',args(current));await current.unsubscribe();
   return 'Notificaciones desactivadas en este celular.';
  }
  const key=await rpc('compras_push_key');
  if(!key)return 'Las notificaciones todavía no están habilitadas.';
  const permission=await Notification.requestPermission();
  if(permission!=='granted')return 'Permite las notificaciones de PEDIDOS en los ajustes del celular.';
  const ready=await navigator.serviceWorker.ready;
  const active=current||await ready.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:decode(key)});
  try{await rpc('compras_push_add',{p_subscription:active.toJSON()});}
  catch(err){await active.unsubscribe().catch(()=>{});throw err;}
  return 'Notificaciones activadas en este celular.';
 },
 async disconnect(rpc){
  if(!supported())return;
  const reg=await navigator.serviceWorker.getRegistration('./');
  const current=await reg?.pushManager.getSubscription();
  if(!current)return;
  try{await rpc('compras_push_remove',args(current));}
  finally{await current.unsubscribe();}
 }
};
})();