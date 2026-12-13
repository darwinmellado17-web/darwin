# Notificaciones de PEDIDOS (borrador)
Esta rama no se debe desplegar a producción hasta verificar el envío real desde un entorno de prueba.
Los avisos dentro de PEDIDOS se conservan. El piloto es Android Chrome y activa cada dispositivo voluntariamente. Ningún aviso muestra montos, clientes ni productos; abre Alertas y respeta el ingreso existente.

1. En entorno de prueba, aplica prepare.sql. Genera credenciales Web Push (VAPID). Coloca la llave pública en Vault con nombre pedidos_push_public. Guarda las variables de dispatcher.ts como secretos de la función Edge; nunca subas la llave privada o tokens al repositorio.
2. Despliega dispatcher.ts como función Edge y configura una llamada autenticada cada minuto (cron y pg_net, ver https://supabase.com/docs/guides/functions/schedule-functions). Usa un secreto aleatorio de despacho en Vault y en Edge, con encabezado x-pedidos-dispatch. El secreto no se consume desde el navegador. Si no se configura, no hay envío.
3. Instala la versión de prueba en dos Android. Activa Notificaciones para un administrador y para un área. Crea y aprueba solo pedidos ficticios. Cierra PEDIDOS durante cada aviso; verifica clic, área correcta, otra área sin aviso, pedido no aprobado sin aprobación, y ningún envío histórico. Confirma que cierre de sesión o desactivación corta el envío. Verifica Android desde el icono instalado, no solo emulación.
4. Para rollback detén cron primero y desactiva el despacho; el flujo de pedidos es independiente. Si se habilita en producción, agrega limpieza periódica de entregas de más de un día; el reclamo solo usa la ventana de 15 minutos. No repetir el envío de pedidos anteriores al alta del dispositivo.

Prueba aislada de contrato: instalar @electric-sql/pglite@0.3.14 en este directorio y correr node test.mjs. No usa datos reales ni manda avisos.
