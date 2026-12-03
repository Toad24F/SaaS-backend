# M5-T141 · Contingencia y habilitación de WhatsApp por negocio

## Habilitación gradual

1. Confirmar que el backend y la base tienen la misma revisión de esquema. Usar la comprobación de instalación y actualización de [M5-T132 y T133](m5-t130-t136.md). Mantener el cancelador pausado durante la primera prueba.
2. Configurar el remitente de prueba en `canales_whatsapp` exclusivamente para el negocio autorizado. Cada negocio tiene un canal y cada remitente pertenece a un solo negocio. El campo `secreto_ref` apunta al valor inyectado en `WHATSAPP_SECRETOS_JSON`. La autorización del destinatario se registra por cita. Conservar los secretos y teléfonos fuera del registro de operación.
3. Verificar HTTPS, acuses autenticados, nombres e idioma de las plantillas que se probarán. Para habilitar una cancelación automática que notifica, verificar también la plantilla de cancelación por plazo. Abrir ambos flujos de alta con destinatarios de prueba autorizados y comprobar estados y botón en la agenda.
4. Habilitar globalmente `WHATSAPP_PROCESAR_ENVIOS` cuando el primer negocio esté listo y habilitar su canal. Incorporar otros negocios de uno en uno. Verificar entrega, incertidumbre y seguimiento del negocio piloto antes de ampliar el alcance.
5. Habilitar `WHATSAPP_CANCELAR_POR_PLAZO` después de ensayar la entrega antes del vencimiento, un caso sin acuse útil y la conservación de citas confirmadas. Este interruptor aplica a todos los negocios con condiciones elegibles. Un canal individual controla la preparación y el despacho de nuevos mensajes. Una cita con botón entregado anteriormente puede seguir siendo elegible para cancelación por plazo aunque después se deshabilite su canal.

## Pausa por incidente

1. Cambiar primero `WHATSAPP_CANCELAR_POR_PLAZO=deshabilitado` y `WHATSAPP_PROCESAR_ENVIOS=deshabilitado` en la configuración de despliegue. Reiniciar de manera ordenada todas las instancias que ejecutan el ciclo y comprobar que ninguna conserve la configuración anterior. Una llamada a Meta que ya comenzó puede terminar y conservar su acuse.
2. Mantener la API conectada, el webhook HTTPS, su secreto y la clave de las acciones existentes. Dejar operativas la agenda, el seguimiento, las consultas y las rutas de resolución de intentos. Los acuses pendientes pueden conciliarse y un botón vigente puede confirmar la cita. Si un nuevo registro crea trabajo durable durante la pausa, su despacho espera al procesador. Si la pausa será solo para un negocio, deshabilitar además su canal mediante el aprovisionamiento operativo y revisar sus plazos existentes antes de reactivar el cancelador global.
3. Revisar en la agenda cada Pendiente vencida y en las métricas el atraso, los envíos fallidos y los inciertos. Derivar al personal las citas sin constancia de un botón entregado a tiempo. Para un envío incierto, esperar el acuse que resuelve la correlación. Conservar citas, filas de cola, generaciones, recibos, auditoría y claves de intentos.
4. Si una reserva quedó con respuesta incierta, usar la resolución del intento desde el cliente que conserva su clave y sesión. Para el portal, resolver en `POST /publico/negocios/:slug/intentos/:id/resolver`. Para el alta manual, resolver en `POST /citas/manuales/intentos/:clave/resolver` bajo el mismo actor. La respuesta de resolución decide si existe una cita. Con un fallo temporal, volver a comprobar el mismo intento.

## Recuperación

1. Corregir la configuración o el código hacia delante. Mantener las migraciones aplicadas y la compatibilidad con las citas sin folio. Conservar los remitentes y claves que todavía se necesitan para procesar recibos de trabajos en curso.
2. Verificar consultas y resolución antes de reanudar. Encender primero el envío. El trabajador relee cita, generación, estado, canal, licencia y utilidad antes de llamar a Meta. Los trabajos obsoletos se descartan y los inciertos se concilian con el proveedor.
3. Revisar los vencimientos acumulados antes de reactivar el cancelador. Si aún hay citas que requieren una decisión del personal, mantener la pausa hasta resolverlas. Confirmar que un acuse tardío por sí solo no autorizó cancelar una cita y que el detalle de agenda conserva sus causas.
4. Anotar revisión, negocio habilitado, hora de la pausa y de la recuperación, conteos de cola y resultados de la prueba. Usar solo IDs internos y códigos de estado.

## Comprobaciones

- [Ciclo de WhatsApp](../../../src/automatizaciones/ciclo-whatsapp.service.spec.ts). Con el envío y la cancelación deshabilitados, los acuses se siguen procesando.
- [Recuperación pública](../../../test/m5-t068.integration-spec.ts). Una cita registrada sigue siendo recuperable por su sesión titular incluso con licencia vencida y canal deshabilitado.
- [Botón y recepción](../../../test/m5-t084-t087.e2e-spec.ts). Una acción previamente emitida conserva su verificación y repeticiones controladas mantienen una transición única.
- [Cola, caducidad y acceso](m5-t094-t097.md) · [Conciliación y bloqueo de despacho](m5-t098-t102.md).
