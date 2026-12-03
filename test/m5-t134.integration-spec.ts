import { Logger } from '@nestjs/common';
import { MetricasOperativasService } from '../src/operacion/metricas-operativas.service';
import { conBaseOperativa, crearEscenarioOperativo } from './support/operacion-fase-5';
import { RelojPrueba } from './support/reloj';

const ahora = new Date('2026-11-24T12:00:00.000Z');
const corte = 'a182156f-0efa-4b46-9196-d9e1eb2d6afa';

describe('M5-T130/T134 · métricas y planes con volumen', () => {
  it('obtiene planes sin forzar índices y mide cifras reales de las filas sembradas', async () => {
    await conBaseOperativa(async (db) => {
      const { negocios } = await crearEscenarioOperativo(db, new RelojPrueba(ahora));
      for (const negocio of negocios) {
        const [{ id: licencia }] = await db.query('SELECT id FROM licencias WHERE negocio_id=?', [negocio.id]);
        // Pocos trabajos elegibles entre 1.024 filas históricas por negocio.
        await db.query(`INSERT INTO envios_correo (negocio_id,tipo,correo_destinatario,clave_dedupe,licencia_id,
          version_vencimiento,estado,proximo_intento_en,creado_en,confirmado_en)
          SELECT ?,'aviso_vencimiento','sintetico@example.test',CONCAT('plan-',?,'-',seq),?,seq,
            IF(seq <= 8,'pendiente','enviado'),?,DATE_SUB(?,INTERVAL seq MINUTE),IF(seq <= 8,NULL,?)
          FROM seq_1_to_1024`, [negocio.id, negocio.id, licencia, ahora, ahora, ahora]);
        await db.query(`INSERT INTO bloqueos_horario (negocio_id,personal_id,sucursal_id,creador_usuario_id,
          tipo,motivo,fecha_inicio,fecha_fin)
          SELECT ?,?,?,?,'vacaciones','bloqueo sintético',DATE_ADD('2024-01-01',INTERVAL seq DAY),
            DATE_ADD('2024-01-01',INTERVAL seq DAY) FROM seq_1_to_1024`,
        [negocio.id, negocio.profesionales[0], negocio.sucursales[0].id, negocio.profesionales[0]]);
        await db.query('INSERT INTO canales_whatsapp (negocio_id,remitente_externo_id,secreto_ref) VALUES (?,?,?)',
          [negocio.id, String(negocio.id), 'secret://whatsapp/sintetico']);
        await db.query(`INSERT INTO condiciones_confirmacion_cita (negocio_id,cita_id,generacion,categoria,instante_base)
          SELECT ?,?,seq,'normal',? FROM seq_1_to_1024`, [negocio.id, negocio.ocupaciones[0], ahora]);
        await db.query(`INSERT INTO envios_whatsapp (negocio_id,cita_id,generacion,tipo,clave_efecto,destino_e164,
          parametros_plantilla,programado_en,util_hasta,proximo_intento_en,estado)
          SELECT ?,?,seq,'inicial_pendiente',CONCAT('plan-',seq),'+525500000000','{}',
            DATE_SUB(?,INTERVAL seq MINUTE),DATE_ADD(?,INTERVAL 1 HOUR),DATE_SUB(?,INTERVAL seq MINUTE),
            CASE WHEN seq <= 8 THEN 'pendiente' WHEN seq <= 12 THEN 'incierto'
              WHEN seq <= 14 THEN 'fallido' ELSE 'entregado' END FROM seq_1_to_1024`,
        [negocio.id, negocio.ocupaciones[0], ahora, ahora, ahora]);
      }
      const [a, b] = negocios;
      // Solo se cuenta la política vigente de cada cita, aunque haya otras generaciones históricas.
      for (const [negocio, estado] of [[a, 'pendiente'], [b, 'seguimiento_manual']] as const) {
        const [condicion] = await db.query(`SELECT id FROM condiciones_confirmacion_cita
          WHERE negocio_id=? AND cita_id=? AND generacion=1`, [negocio.id, negocio.ocupaciones[0]]);
        await db.query(`UPDATE condiciones_confirmacion_cita
          SET estado_politica=?, plazo_aplicado_minutos=15, vencimiento_utc=DATE_SUB(?,INTERVAL 5 MINUTE)
          WHERE id=?`, [estado, ahora, condicion.id]);
        await db.query(`UPDATE citas SET estado='pendiente', condicion_vigente_id=?, generacion_automatizacion=1
          WHERE id=?`, [condicion.id, negocio.ocupaciones[0]]);
      }
      await db.query(`INSERT INTO cortes_reporte (id,negocio_id,actor_usuario_id,filtros,fecha_corte,expira_en,completo)
        VALUES (?,?,?,'{}',?,DATE_ADD(?,INTERVAL 1 DAY),0)`, [corte, a.id, a.profesionales[0], ahora, ahora]);
      await db.query(`INSERT INTO filas_corte_reporte (corte_id,cita_id,sucursal_id,personal_id,servicio_id,
        fecha_civil,inicio_utc,fin_utc,estado,origen)
        SELECT ?,seq,?,?,1,'2026-11-24',DATE_ADD(?,INTERVAL seq MINUTE),
          DATE_ADD(?,INTERVAL (seq+1) MINUTE),'confirmada','manual' FROM seq_1_to_1024`,
      [corte, a.sucursales[0].id, a.profesionales[0], ahora, ahora]);
      // El mismo trigger que protege los cortes reales exige insertar antes de publicarlos.
      await db.query('UPDATE cortes_reporte SET completo=1 WHERE id=?', [corte]);
      // Los planes reproducen la selección y el orden de los listados y trabajadores.
      const consultas = [
        ['correos', `SELECT * FROM envios_correo WHERE negocio_id=? AND estado='pendiente'
          AND creado_en BETWEEN ? AND ? ORDER BY creado_en DESC,id DESC LIMIT 25`,
        [a.id, new Date(ahora.getTime() - 86_400_000), ahora]],
        ['bloqueos', `SELECT * FROM bloqueos_horario WHERE negocio_id=? AND (personal_id=? OR personal_id IS NULL)
          AND (sucursal_id IS NULL OR sucursal_id IN (?)) ORDER BY id`, [a.id, a.profesionales[0], a.sucursales[0].id]],
        ['cortes', `SELECT cita_id,fecha_civil,inicio_utc FROM filas_corte_reporte WHERE corte_id=?
          ORDER BY fecha_civil,inicio_utc,cita_id LIMIT 500 OFFSET 500`, [corte]],
        ['trabajo_correo', `SELECT * FROM envios_correo WHERE (estado IN ('pendiente','fallido') AND proximo_intento_en<=?)
          OR (estado='tomado' AND arrendado_hasta<=?) ORDER BY id LIMIT 1 FOR UPDATE`, [ahora, ahora]],
        ['trabajo_whatsapp', `SELECT * FROM envios_whatsapp WHERE (estado='pendiente' AND proximo_intento_en<=?)
          OR (estado='en_proceso' AND arrendado_hasta<=? AND inicio_transporte_en IS NULL)
          ORDER BY proximo_intento_en,id LIMIT 1 FOR UPDATE SKIP LOCKED`, [ahora, ahora]],
      ] as const;
      for (const [nombre, sql, parametros] of consultas) {
        const [plan] = await db.query('EXPLAIN ' + sql, [...parametros]);
        expect(Number(plan.rows)).toBeGreaterThan(0);
        console.info('M5-T134', nombre, JSON.stringify({ acceso: plan.type, indices: plan.possible_keys,
          elegido: plan.key, filas: Number(plan.rows), extra: plan.Extra }));
      }
      const salida = jest.spyOn(Logger.prototype, 'log').mockImplementation(() => undefined);
      try {
        await new MetricasOperativasService(db).registrar(ahora);
        expect(salida.mock.calls).toContainEqual([{ evento: 'estado_operativo', trabajos: 16,
          edadTrabajoSegundos: 480, inciertos: 8, fallidos: 4, seguimiento: 1, demoraCanceladorSegundos: 300, cortes: 1 }]);
      } finally { salida.mockRestore(); }
    });
  }, 60_000);
});
