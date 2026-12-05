# Número de WhatsApp de plataforma y cancelación desde la cita pendiente

El envío conserva el nombre histórico del negocio como `{{1}}`. Los negocios adheridos usan el mismo número emisor, con habilitación controlada por negocio. El webhook verifica la firma y, si el número es compartido, cruza el acuse por UUID de intento o el identificador del mensaje original. Cuando una respuesta rápida llega mientras el POST a Meta sigue sin conciliar, su hash identifica el envío y el recibo espera hasta poder verificar el mensaje original.

Cada mensaje pendiente de la nueva plantilla tiene dos acciones con hashes separados. Los dos botones expiran en el plazo vigente o al inicio de la cita, lo que ocurra primero. Para aplicarlos se valida el negocio, la generación, la cita pendiente, el mensaje y el teléfono original. La primera transición válida gana bajo los bloqueos de agenda. La cancelación cambia la cita a Cancelada, libera su ocupación, cierra la política vigente, descarta los envíos de esa generación que todavía no llamaron a Meta y registra el actor de WhatsApp y la causa `cliente_whatsapp` en la misma transacción.

| Archivos | Función |
| --- | --- |
| `recepcion-whatsapp.service.ts` y entidades de canal y envío | Admiten negocios inscritos con el mismo remitente y resuelven el negocio del recibo por datos del envío. |
| `acciones-whatsapp.service.ts`, entidad de acción y `cancelacion-automatica-citas.service.ts` | Generan y validan las acciones, serializan el resultado y conservan la verificación del botón de confirmar para el proceso por plazo. |
| `envios-whatsapp.module.ts`, `procesador-whatsapp.service.ts`, `plantillas-whatsapp.ts` y `transporte-whatsapp.ts` | Configuran y envían la plantilla aprobada con dos botones. Conservan la firma y el modo de una acción durante la transición. |
| Entidades de cita, evento y reporte, migración `1760000070000-WhatsappPlataforma.ts` y `db/schema.sql` | Distinguen la causa y el actor de cancelación, mantienen el historial y amplían los índices y restricciones. |

## Activación

1. Aplicar la migración. Conserva los registros, las referencias externas y las firmas de confirmación existentes.
2. Configurar `WHATSAPP_REMITENTE_PLATAFORMA` con el **Phone Number ID** de Meta y asignar ese mismo valor y referencia de credenciales a las adhesiones en `canales_whatsapp`. Revisar antes los mensajes vigentes emitidos con números distintos. Esperar a que expiren sus botones o gestionar esas citas antes de cambiar su remitente, porque el botón está ligado al canal original. Conservar la clave HMAC existente.
3. Configurar `WHATSAPP_PLANTILLA_PENDIENTE_DOS_BOTONES` con el nombre de la plantilla aprobada. Conservar los seis parámetros actuales, colocar «Confirmar cita» en el índice 0 y «Cancelar cita» en el 1. La configuración vacía conserva la plantilla previa de un botón.
4. Validar con destinatarios de prueba autorizados un envío por cada negocio y ambas acciones antes de habilitar el cambio para clientes. La entrega real de la plantilla de dos botones queda pendiente de aprobación y validación con Meta.

## Pruebas

- Prueba previa al cambio en `transporte-whatsapp.spec.ts`. Reprodujo que se aceptaba el número incorrecto. Después verifica el remitente de plataforma, los dos índices y los nombres distintos por negocio.
- La prueba de integración de persistencia verifica una adhesión por negocio, un mismo número para dos negocios, la referencia a credenciales y la migración. Las pruebas de regresión cubren colas, cancelación automática, recordatorios y reportes.
- El recorrido HTTP firma los recibos con un secreto de prueba y usa transporte controlado. Cubre dos negocios en el mismo número, contexto y teléfono ajenos, repetición, vencimiento exacto y la carrera entre las dos acciones.

| Verificación | Resultado |
| --- | --- |
| `npm run build` y `npm run lint` | Compilación y lint correctos. |
| `npm run test:cov -- --runInBand --roots src test --coverageReporters=text-summary` | 726 pruebas en 113 suites. Cobertura de sentencias 47.18 %, ramas 38.15 %, funciones 22.15 % y líneas 47.45 %. |
| `npm run test:integration -- --runInBand --runTestsByPath` con T059–T062, T068, T077–T080, T088–T093 y T106–T110 | 53 pruebas en 6 suites. |
| Mismo comando con `esquema-t124-t125.integration-spec.ts` e `instalacion-t126-t127.integration-spec.ts` | 5 pruebas en 2 suites. |
| `npm run test:e2e -- --runInBand --runTestsByPath` con T081–T083, T084–T087 y T103–T105 | 30 pruebas en 3 suites. |
| Reejecución de `test/m5-t084-t087.e2e-spec.ts` con la carrera al vencimiento | 21 pruebas. El botón vencido pierde y solo el proceso automático registra la causa y encola el aviso por plazo. |
