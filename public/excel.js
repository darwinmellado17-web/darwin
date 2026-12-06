const excelCatalog = (() => {
  const fields = {
    items: ['Insumos', {id:'ID',name:'Nombre',category:'Categoría',provider:'Proveedor',qty:'Cantidad',unit:'Unidad',price:'Costo vigente'}],
    subs: ['Subrecetas',{id:'ID',name:'Nombre',qty:'Rendimiento',unit:'Unidad',price:'Costo del lote'}],
    dishes: ['Bandejazos',{id:'ID',name:'Nombre',category:'Sección',yieldQty:'Porciones',price:'Precio publicado',suspended:'Suspendido',lines:'Líneas de receta (JSON)',rules:'Reglas de precio (JSON)'}],
    offers: ['Cotizaciones',{id:'ID',itemId:'ID de insumo',provider:'Proveedor',date:'Fecha',qty:'Cantidad',unit:'Unidad',price:'Precio cotizado'}]
  };
  const library = () => import('https://cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs');
  async function download() {
    const XLSX=await library();
    const book=XLSX.utils.book_new();
    function append(name,rows) {
      const sheet=XLSX.utils.aoa_to_sheet(rows);
      sheet['!cols']=rows[0].map(header=>({wch:Math.max(16,header.length+3)}));
      XLSX.utils.book_append_sheet(book,sheet,name);
    }
    append('Instrucciones',[
      ['Importación'],
      ['Conserva los nombres de hojas y columnas. Edita una fila con ID para actualizarla.'],
      ['Una fila sin ID crea un registro. Puedes usar un ID propio para vincularlo desde otras hojas.'],
      ['Las filas ausentes se conservan. Las celdas vacías conservan el dato anterior.'],
      ['Clave para borrar un precio publicado: escribe SIN PRECIO. Suspendido admite Sí o No.'],
      ['Carta Restaurante es de consulta. Edita el precio publicado en la hoja Bandejazos.']
    ]);
    for(const [collection,[name,columns]] of Object.entries(fields)) {
      const entries=Object.entries(columns);
      append(name,[Object.values(columns),...state[collection].map(record=>entries.map(([key])=>{
        const value=key==='category'&&collection==='items'?itemCategory(record):
          key==='category'&&collection==='dishes'?dishSection(record):record[key];
        if(key==='suspended') return value?'Sí':'No';
        if(key==='lines'||key==='rules') return value==null?null:JSON.stringify(value);
        return value??null;
      }))]);
    }
    append('Carta Restaurante',[['Sección','Platillo','Precio publicado'],...state.dishes
      .filter(appearsOnMenu).map(dish=>[dishSection(dish),dish.name,dish.price])]);
    XLSX.writeFileXLSX(book,'Bandejazos-'+dateNow()+'.xlsx');
  }
  function merge(XLSX,book,current) {
    const next=structuredClone(current);
    let added=0,updated=0,recognized=false;
    for(const [collection,[sheetName,columns]] of Object.entries(fields)) {
      const sheet=book.Sheets[sheetName];
      if(!sheet)continue;
      recognized=true;
      const rows=XLSX.utils.sheet_to_json(sheet,{header:1,raw:true,blankrows:false});
      const headers=rows.shift()||[];
      if(!headers.includes('ID')||!headers.includes(columns[collection==='offers'?'itemId':'name'])) throw Error(sheetName+': usa las columnas del Excel exportado.');
      const positions=new Map(next[collection].map((row,index)=>[row.id,index]));
      const seen=new Set();
      for(const [index,row] of rows.entries()) {
        const read=key=>row[headers.indexOf(columns[key])];
        const fail=reason=>{throw Error(sheetName+' · fila '+(index+2)+': '+reason);};
        const key=String(read('id')??'').trim()||id();
        if(!/^[A-Za-z0-9_-]{1,100}$/.test(key)||seen.has(key)) fail('ID inválido o repetido.');
        seen.add(key);
        const position=positions.get(key), old=next[collection][position];
        const entry={...old,id:key};
        for(const field of Object.keys(columns)) {
          const value=read(field);
          if(field==='id'||value==null||value==='')continue;
          if(field==='suspended') {
            const choice=normalize(value);
            if(!['si','no','true','false','1','0'].includes(choice))fail('Suspendido debe ser Sí o No.');
            entry[field]=['si','true','1'].includes(choice);
          } else if(['qty','price','yieldQty'].includes(field)) {
            const parsed=typeof value==='number'?value:Number(String(value).trim().replace(',','.'));
            if(field==='price'&&normalize(value)==='sin precio')entry[field]=null;
            else if(!Number.isFinite(parsed)||parsed<0||(field!=='price'&&parsed===0)||(field==='yieldQty'&&!Number.isInteger(parsed)))fail(columns[field]+' debe ser un número válido.');
            else entry[field]=parsed;
          } else if(field==='lines'||field==='rules') {
            if(old&&(!old.custom||JSON.stringify(old[field])===String(value)))continue;
            try {
              const data=JSON.parse(value);
              if(field==='lines') {
                if(!Array.isArray(data)||data.some(l=>!l||!Number.isFinite(l.qty)||l.qty<=0||!Number.isFinite(l.merma??0)||(l.merma??0)<0||(l.merma??0)>100))fail('Líneas inválidas.');
                entry.lines=data.map((l,index)=>{
                  const item=l.item?String(l.item):null, previous=old?.lines?.[index];
                  const retained=previous&&(previous.item??null)===item?previous:{};
                  if(!item&&!Number.isFinite(retained.fallback))fail('Cada línea nueva requiere un ID de insumo o subreceta.');
                  return {...retained,item,name:String(l.name??''),qty:l.qty,merma:l.merma??0};
                });
              } else {
                if(!['high','mid'].every(profile=>['mpd','tax','service'].every(k=>Number.isFinite(data?.[profile]?.[k])&&data[profile][k]>=(k==='mpd'?0.01:0)&&data[profile][k]<=100)))fail('Reglas inválidas.');
                entry.rules=Object.fromEntries(['high','mid'].map(profile=>[profile,Object.fromEntries(['mpd','tax','service'].map(k=>[k,data[profile][k]]))]));
              }
            } catch { fail(columns[field]+' inválidas.'); }
          } else if(field==='date') {
            const parts=typeof value==='number'?XLSX.SSF.parse_date_code(value):null;
            entry.date=parts?[parts.y,String(parts.m).padStart(2,'0'),String(parts.d).padStart(2,'0')].join('-'):String(value).trim();
            if(!/^\d{4}-\d{2}-\d{2}$/.test(entry.date))fail('Usa una fecha AAAA-MM-DD.');
          } else if(field!=='category'||collection!=='dishes'||!old||String(value).trim()!==dishSection(old)) {
            entry[field]=String(value).trim();
          }
        }
        if(collection==='dishes') {
          entry.yieldQty??=1;
          entry.category??='Otros';
          entry.lines??=[];
          entry.custom??=true;
          if(entry.custom)entry.rules??=defaults();
        }
        if(collection==='items') {
          entry.category??='Otros';
          if(!categories.includes(entry.category))fail('Categoría no reconocida.');
          if(old?.ref&&(old.qty!==entry.qty||old.unit!==entry.unit))fail('La presentación de un insumo vinculado al Excel original no se puede cambiar.');
        }
        if(collection==='subs') {
          entry.unit??='porción';
          if(entry.unit!=='porción')fail('La unidad debe ser porción.');
        }
        if(collection==='offers') {
          if(!entry.itemId||!entry.provider||!entry.date||!entry.unit||!entry.qty||!finite(entry.price))fail('Completa insumo, proveedor, fecha, cantidad, unidad y precio.');
        } else if(!entry.name||(collection!=='dishes'&&(!entry.unit||!entry.qty)))fail('Completa nombre, cantidad y unidad.');
        if(!old) {
          if(collection==='dishes')entry.date=dateNow();
          next[collection].push(entry);
          added++;
        } else if(JSON.stringify(entry)!==JSON.stringify(old)) {
          if(collection==='items')entry.updated=dateNow();
          if(collection==='dishes')entry.modified=dateNow();
          next[collection][position]=entry;
          updated++;
        }
        if(!old&&collection==='items')entry.updated=dateNow();
      }
    }
    if(!recognized)throw Error('Exporta primero el Excel de Bandejazos y usa sus hojas como plantilla.');
    const ingredientIds=new Set(next.items.map(item=>item.id));
    const recipeIds=new Set(next.subs.map(recipe=>recipe.id));
    if(next.offers.some(offer=>!ingredientIds.has(offer.itemId)))throw Error('Hay cotizaciones con un ID de insumo inexistente.');
    if(next.dishes.some(dish=>dish.lines?.some(line=>line.item&&!ingredientIds.has(line.item)&&!recipeIds.has(line.item))))throw Error('Hay recetas con un ID de insumo o subreceta inexistente.');
    return {next,added,updated};
  }
  async function upload(file) {
    if(!/\.xlsx$/i.test(file.name)||file.size>8*1024*1024)throw Error('Selecciona un archivo .xlsx de hasta 8 MB.');
    const importRevision=revision;
    const XLSX=await library();
    const book=XLSX.read(await file.arrayBuffer());
    const {next,added,updated}=merge(XLSX,book,state);
    if(!added&&!updated) {announce('El archivo no contiene cambios.');return;}
    if(!window.confirm(`Importar ${added} registros nuevos y actualizar ${updated} existentes. ¿Continuar?`))return;
    if(importRevision!==revision)throw Error('Los datos cambiaron. Vuelve a seleccionar el archivo.');
    await persist(next,`Importación guardada: ${added} nuevos y ${updated} actualizados.`);
  }
  return {download,upload};
})();
$('exportExcel').addEventListener('click',async ()=>{
  try { await excelCatalog.download(); }
  catch(error) { announce('No se pudo exportar: '+error.message); }
});
$('importExcel').addEventListener('click',()=>{if(canEdit&&!busy)$('excelFile').click();});
$('excelFile').addEventListener('change',async event=>{
  const file=event.target.files[0];
  event.target.value='';
  if(!file||!canEdit||busy)return;
  try { await excelCatalog.upload(file); }
  catch(error) { announce('No se pudo importar: '+error.message); }
});
