const database = (() => {
  let connection, session;
  async function config() {
    if (!connection) {
      const response = await fetch('./config.json',{cache:'no-store'});
      if (!response.ok) throw Error('Falta configurar la conexión a Supabase.');
      connection = await response.json();
    }
    return connection;
  }
  async function request(path, body, token) {
    const {url,key} = await config();
    const response = await fetch(url+path,{
      method:'POST',headers:{apikey:key,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},
      body:JSON.stringify(body)
    });
    const result = await response.json().catch(()=>null);
    if (!response.ok) throw Error(result?.message||result?.msg||'Supabase no pudo completar la operación.');
    return result;
  }
  async function token() {
    if (!session) throw Error('Inicia sesión para continuar.');
    if (Date.now()+30000 >= session.expires_at*1000) {
      session = await request('/auth/v1/token?grant_type=refresh_token',{refresh_token:session.refresh_token});
    }
    return session.access_token;
  }
  return {
    async signIn(email,password) {
      session = await request('/auth/v1/token?grant_type=password',{email,password});
    },
    clear() { session=undefined; },
    async load() { return request('/rest/v1/rpc/bandejazos_load',{},await token()); },
    async setSuspended(dishId,suspended) {
      return request('/rest/v1/rpc/bandejazos_set_suspended',{dish_key:dishId,new_status:suspended},await token());
    },
    async save(revision,catalog) {
      return request('/rest/v1/rpc/bandejazos_save',{expected_revision:revision,payload:catalog},await token());
    }
  };
})();
