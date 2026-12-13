import webpush from "npm:web-push@3.6.7";
import {createClient} from "npm:@supabase/supabase-js@2.95.3";
const secret=Deno.env.get('PEDIDOS_PUSH_DISPATCH_SECRET');
const db=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false}});
const equal=async(a:string,b:string)=>{
 const enc=new TextEncoder();
 const [x,y]=await Promise.all([a,b].map(s=>crypto.subtle.digest('SHA-256',enc.encode(s))));
 const other=new Uint8Array(y);return new Uint8Array(x).reduce((v,c,i)=>v|(c^other[i]),0)===0;
};
Deno.serve(async(req)=>{
 if(req.method!=='POST'||!secret||!(await equal(req.headers.get('x-pedidos-dispatch')||'',secret)))return new Response(null,{status:404});
 try{
 webpush.setVapidDetails(Deno.env.get('PEDIDOS_PUSH_SUBJECT')!,Deno.env.get('PEDIDOS_PUSH_PUBLIC')!,Deno.env.get('PEDIDOS_PUSH_PRIVATE')!);
 const {data,error}=await db.rpc('compras_push_claim');if(error)throw error;
 for(let i=0;i<data.length;i+=8)await Promise.all(data.slice(i,i+8).map(async row=>{
  const ep=row.endpoint;
  if(!/^https:\/\/fcm\.googleapis\.com\/fcm\/send\/[A-Za-z0-9:_-]+$/.test(ep)||row.subscription?.endpoint!==ep)return;
  let state='sent';
  try{await webpush.sendNotification(row.subscription,JSON.stringify({id:row.alert_id,kind:row.kind}),{TTL:120,timeout:6500});}
  catch(e){const status=(e as {statusCode?:number}).statusCode;if(status!==404&&status!==410)return;state='expired';}
  const {error}=await db.rpc('compras_push_finish',{p_alert:row.alert_id,p_endpoint:ep,p_attempt:row.attempt,p_state:state});
  if(error)throw Error('No se pudo registrar un envío');
 }));
 return new Response(null,{status:204});
 }catch{return new Response(null,{status:503});}
});