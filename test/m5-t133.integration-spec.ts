import { conBaseMigrada } from './support/mariadb';
import { crearEscenarioOperativo } from './support/operacion-fase-5';
import { RelojPrueba } from './support/reloj';

describe('M5-T133 · actualización completa de fase 5', () => {
  it('concilia duplicados explícitamente y conserva las citas sin preparar mensajes retroactivos', async () => {
    await conBaseMigrada(async (db) => {
      const { negocios: [negocio] } = await crearEscenarioOperativo(db,
        new RelojPrueba(new Date('2026-11-24T12:00:00Z')));
      const [original] = await db.query('SELECT * FROM clientes WHERE negocio_id=? ORDER BY id LIMIT 1', [negocio.id]);
      const duplicado = await db.query('INSERT INTO clientes (negocio_id,nombre_completo,telefono) VALUES (?,?,?)',
        [negocio.id, original.nombre_completo.toUpperCase(), original.telefono]);
      const citaId = negocio.ocupaciones[0];
      // Una cita histórica conserva la referencia a la ficha que será absorbida.
      await db.query('UPDATE citas SET cliente_id=? WHERE id=?', [duplicado.insertId, citaId]);
      const citas = () => db.query(`SELECT id, negocio_id, sucursal_id, personal_id, servicio_id, cliente_id,
        estado, origen, inicio_utc, fin_utc, zona_horaria_reserva, costo_aceptado, nombre_contacto, telefono_contacto,
        nombre_negocio, nombre_servicio, nombre_sucursal, nombre_profesional FROM citas ORDER BY id`);
      const antes = await citas();

      await expect(db.runMigrations({ transaction: 'each' })).rejects.toThrow(/fichas activas duplicadas/i);
      expect(await citas()).toEqual(antes);
      expect(await db.query("SHOW INDEX FROM clientes WHERE Key_name='uq_clientes_identidad_activa'")).toEqual([]);
      // Representa la conciliación explícita previa a retomar la migración.
      await db.query('UPDATE clientes SET fusionado_en_id=? WHERE id=? AND negocio_id=?',
        [original.id, duplicado.insertId, negocio.id]);
      await db.runMigrations({ transaction: 'each' });
      expect(await citas()).toEqual(antes);
      expect(await db.query('SELECT id,fusionado_en_id FROM clientes WHERE id=?', [duplicado.insertId]))
        .toEqual([{ id: Number(duplicado.insertId), fusionado_en_id: original.id }]);
      const heredadas = await db.query(`SELECT c.id,p.categoria,p.vencimiento_utc,p.contacto_autorizado
        FROM citas c JOIN condiciones_confirmacion_cita p
          ON p.id=c.condicion_vigente_id AND p.negocio_id=c.negocio_id AND p.cita_id=c.id ORDER BY c.id`);
      expect(heredadas).toEqual(antes.map(({ id }: { id: number }) => ({
        id, categoria: 'manual_heredada', vencimiento_utc: null, contacto_autorizado: 0,
      })));
      expect(await db.query('SELECT id FROM envios_whatsapp')).toEqual([]);
      expect(await db.query("SHOW COLUMNS FROM citas LIKE 'folio'")).toEqual([]);
    }, 'citas_m4_test', 'ReferenciasGestionOperativa1760000048000');
  }, 60_000);
});
