import {writeFile} from 'node:fs/promises';
const {SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY:key}=process.env;
let url;
try { url=new URL(SUPABASE_URL); } catch { throw Error('Configura SUPABASE_URL.'); }
if(url.protocol!=='https:'||url.username||url.password||url.pathname!=='/'||url.search||url.hash)
  throw Error('SUPABASE_URL debe ser el origen HTTPS del proyecto.');
if(!key?.startsWith('sb_publishable_')) throw Error('Configura una clave pública sb_publishable de Supabase.');
await writeFile(new URL('../public/config.json',import.meta.url),JSON.stringify({url:url.origin,key}));
