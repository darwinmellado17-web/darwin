# Bandejazos · Costeo con Supabase

La aplicación conserva la marca, el catálogo de bandejazos, la suspensión y reactivación, las cotizaciones y el cálculo de precios. La interfaz se sirve desde Render y las operaciones se guardan en PostgreSQL mediante las funciones RPC de Supabase.

## Modelo relacional

| Tabla del esquema `bandejazos` | Relación y función |
| --- | --- |
| `members` | Conecta los usuarios de Supabase Auth con el rol de lector o editor. |
| `categories` | Clasifica los insumos en carnes, verduras, frutas, abarrotes, especias y otros. |
| `suppliers` | Un proveedor puede estar asociado a varios insumos y cotizaciones. |
| `ingredients` | Catálogo de insumos con su presentación de costeo y precio de compra vigente. Cada insumo pertenece a una categoría. |
| `subrecipes` | Preparaciones reutilizables con rendimiento y costo por lote, o referencia a la fórmula de origen. |
| `dishes` | Bandejazos con rendimiento, precio vigente, fechas y estado de suspensión. |
| `dish_lines` | Ingredientes o subrecetas por bandejazo, con cantidades y merma. Su clave es el bandejazo más la posición. |
| `dish_pricing` | Parámetros de cada bandejazo para restaurante alto e intermedio. |
| `quotations` | Varias ofertas por insumo y proveedor, con fecha, presentación y precio. |
| `workbook` | Fórmulas de compatibilidad del catálogo original y número de revisión para detectar ediciones simultáneas. |

Las dos funciones públicas son invocables solo con sesión autenticada y validan la membresía. Los lectores pueden consultar. Los editores pueden cambiar datos. El esquema de tablas queda fuera de la superficie pública de la API. Cada guardado usa una transacción y comprueba la revisión del catálogo. La base valida referencias y cantidades, y revierte el guardado completo ante errores.

Eliminar un bandejazo elimina sus líneas y parámetros de costeo. Suspenderlo conserva la ficha. La eliminación de un insumo con dependencias está bloqueada. Los insumos y subrecetas importados que sostienen fórmulas conservan su identificador y unidad. El pesto y la huancaína mantienen las fórmulas de sus fichas de origen.

## Configuración

1. Ejecutar `supabase/bootstrap.sql` una sola vez en un proyecto Supabase destinado a esta app. Mantener el esquema `bandejazos` fuera de los esquemas expuestos por la Data API.
2. Ejecutar por separado `Bandejazos-carga-inicial-privada.sql` en el mismo proyecto. El archivo contiene los datos comerciales y se entrega separado del código.
3. Crear los usuarios mediante Supabase Auth y añadirlos a `bandejazos.members`. Para el administrador inicial, ejecutar el siguiente SQL con su UUID real. Usar `viewer` para quienes solo consultan. Mantener el registro abierto deshabilitado si el sitio es de uso interno.
   ```sql
   insert into bandejazos.members (user_id, role)
   values ('UUID_DEL_USUARIO', 'editor');
   ```
4. Subir el contenido de este paquete a un repositorio privado de GitHub. Conectar ese repositorio con Render usando `render.yaml`.
5. En Render, configurar `SUPABASE_URL` y `SUPABASE_PUBLISHABLE_KEY`. El script de compilación crea la configuración pública de la app. La clave de servicio permanece fuera del frontend y del repositorio.
6. Verificar que la app cargue después del inicio de sesión, que los roles se apliquen y que un cambio de prueba persista después de volver a ingresar.

La importación inicial conserva el contenido embebido en el HTML de origen. Los cambios guardados exclusivamente en el navegador de la versión anterior, incluidas cotizaciones o suspensiones locales, requieren una importación aparte.

Referencias: [Seguridad de Supabase](https://supabase.com/docs/guides/database/postgres/row-level-security) · [Blueprints de Render](https://render.com/docs/blueprint-spec).
