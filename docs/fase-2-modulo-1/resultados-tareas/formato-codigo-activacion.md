# Verificación del formato del código de activación

El cambio aplica a las nuevas emisiones y reemisiones de invitaciones de administrador descritas en RF-15. El valor canónico tiene 16 caracteres alfanuméricos en cuatro bloques y el hash se calcula sobre esa representación. El correo reconstruye el valor con los metadatos y la clave de emisión. El backend acepta la forma agrupada o compacta en mayúsculas o minúsculas. La vigencia es de 48 horas y el código se consume una vez.

- La [prueba unitaria del derivador](../../../src/codigos/derivador-codigo.spec.ts) fija los valores esperados de activación y recuperación para un contexto y una clave conocidos.
- La [prueba de integración de códigos](../../../test/codigos-fase-2.integration-spec.ts) comprueba emisión, reemisión, hash persistido, normalización, guiones mal colocados, expiración exacta, consumo único y reversión cuando falla la operación.
- El [recorrido HTTP](../../../test/recorrido-t133.e2e-spec.ts) crea la invitación por API, ejecuta el procesador con transporte controlado, comprueba el formato en el mensaje y activa por API usando el código recibido en minúsculas y sin guiones.

## Ejecución

Las suites con base de datos se ejecutaron sobre bases desechables creadas por el ejecutor de pruebas y con transporte de correo controlado.
El descubrimiento de pruebas unitarias se acotó a `src` y `test` porque `.tmp` contiene una copia anterior del repositorio.

| Comando | Resultado |
| --- | --- |
| `npm run build` | Correcto |
| `npm run lint` | Correcto |
| `npm test -- --runInBand --roots src test` | 725 pruebas correctas en 113 suites |
| `npm run test:integration -- --runInBand --runTestsByPath test/codigos-fase-2.integration-spec.ts test/procesador-correo.integration-spec.ts test/invitaciones-t037-t039.integration-spec.ts test/alta-rollback-t036.integration-spec.ts` | 53 pruebas correctas en 4 suites |
| `npm run test:e2e -- --runInBand --runTestsByPath test/recorrido-t133.e2e-spec.ts test/http-identidad-t041-t044.e2e-spec.ts test/auth-t46.e2e-spec.ts` | 23 pruebas correctas en 3 suites |
