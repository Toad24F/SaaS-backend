# Aviso de cancelación por falta de confirmación

## Plantilla para WhatsApp Manager

- Nombre: `cita_cancelada_por_plazo`.
- Idioma del entorno de ejemplo: `es_MX`.
- Cuerpo con cinco variables posicionales. El envío solo contiene el componente de cuerpo.

```text
Tu cita en {{1}} fue cancelada porque no recibimos tu confirmación dentro del plazo.

Servicio: {{2}}
Sucursal: {{3}}
Profesional: {{4}}
Fecha y hora de la cita: {{5}} (hora local de la sucursal).

Si aún necesitas una cita, puedes hacer una nueva reserva.
```

| Variable | Ejemplo para la plantilla |
| --- | --- |
| `{{1}}` | Consultorio Ejemplo |
| `{{2}}` | Consulta general |
| `{{3}}` | Sucursal Centro |
| `{{4}}` | Andrea Pérez |
| `{{5}}` | 30/11/26, 16:40:00 America/Chihuahua (GMT-06:00) |

La configuración de ejemplo define `WHATSAPP_PLANTILLA_CANCELACION=cita_cancelada_por_plazo`. Para probar un envío real se requiere la plantilla aprobada en el idioma configurado, la migración `1760000066000` aplicada y las etapas de envío y cancelación por plazo habilitadas.

## Comportamiento

El aviso forma parte de la misma transacción que cancela la cita y guarda la auditoría. Se programa para envío inmediato y solo es útil hasta el inicio original. La clave por cita, generación y tipo evita filas duplicadas. El procesador verifica el estado, la causa y la generación antes de iniciar el transporte. Los acuses siguen el flujo de WhatsApp existente. Si el envío falla, la cita permanece cancelada.

Las citas derivadas a seguimiento manual por falta de constancia del botón, las confirmadas dentro del plazo y las canceladas por el personal quedan fuera del disparador. La agenda conectada muestra el estado del «Aviso de cancelación de WhatsApp» en el detalle.

## Verificación

Revisión sobre `9e0fc36` el 29 de noviembre de 2026. El transporte de prueba no envió WhatsApp a destinatarios reales. Las suites con escritura usaron bases desechables.

| Comando | Resultado |
| --- | --- |
| `npm run build` y `npm run lint` en backend | Correctos. |
| `npm test -- --runInBand src/automatizaciones` | 41/41. |
| `npm run test:integration -- --runInBand test/m5-t088-t093.integration-spec.ts test/m5-t077-t078.integration-spec.ts test/m5-t079-t080.integration-spec.ts` | 43/43, incluida la migración en bases desechables, reversión de la transacción, envío y ejecución repetida del cancelador. |
| `npm run test:e2e -- --runInBand test/m5-t081-t083.e2e-spec.ts test/m5-t084-t087.e2e-spec.ts` | 22/22. |
| `npm run build` y `npm test` en frontend | Compilación correcta y 321/321 pruebas. |
| `npm run test:browser -- --config <config-local> agenda.seguimiento.spec.js` en frontend | 5/5 en Edge con Vite local y respuestas simuladas. |

Pendiente registrar y aprobar la plantilla en Meta, aplicar la migración al entorno que se usará y verificar allí la entrega real del aviso.
