import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createConnection } from 'mysql2/promise';
import { conBaseMigrada } from './support/mariadb';

describe('M1-T126–T127 instalación y SQL de licencias', () => {
  it('aplica una vez las migraciones y compara todas las tablas migradas con el SQL', async () => {
    await conBaseMigrada(async (migrada, segunda) => {
      const nombre = `citas_esquema_${randomUUID().replaceAll('-', '')}`;
      if (!/^citas_esquema_[a-f0-9]{32}$/.test(nombre)) throw new Error('Base temporal inválida.');
      const conexion = await createConnection({ host: process.env.TEST_DB_HOST,
        port: Number(process.env.TEST_DB_PORT), user: process.env.TEST_DB_USER,
        password: process.env.TEST_DB_PASS, multipleStatements: true });
      try {
        // El SQL se reescribe solo en memoria hacia una base nueva; la cotidiana queda intacta.
        const script = readFileSync(join(process.cwd(), 'db', 'schema.sql'), 'utf8')
          .replaceAll('citas_saas_auth', nombre);
        await conexion.query(script);
        const migradaNombre = String(migrada.options.database);
        const [tablas] = await conexion.query(`SELECT TABLE_NAME nombre FROM information_schema.TABLES
          WHERE TABLE_SCHEMA=? AND TABLE_TYPE='BASE TABLE'`, [migradaNombre]);
        const nombres = (tablas as { nombre: string }[]).map((fila) => fila.nombre)
          .filter((tabla) => !['migrations', 'typeorm_metadata'].includes(tabla)).sort();
        const [tablasSql] = await conexion.query(`SELECT TABLE_NAME nombre FROM information_schema.TABLES
          WHERE TABLE_SCHEMA=? AND TABLE_TYPE='BASE TABLE'`, [nombre]);
        expect((tablasSql as { nombre: string }[]).map((fila) => fila.nombre).sort()).toEqual(nombres);
        expect(nombres).toContain('licencias');
        // La instalación SQL autónoma debe incluir la relación nueva además de las históricas.
        expect(nombres).toContain('personal_servicios_sucursales');
        for (const tabla of nombres) {
          // Comparamos por nombre para incluir todas las columnas sin exigir el
          // orden físico de ALTER TABLE frente al SQL de instalación directa.
          const [columnas] = await conexion.query(`SELECT COLUMN_NAME nombre, COLUMN_TYPE tipo,
            IS_NULLABLE anulable, COLUMN_DEFAULT defecto, EXTRA extra
            FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=? AND TABLE_NAME=?
            ORDER BY COLUMN_NAME`, [migradaNombre, tabla]);
          const [referencia] = await conexion.query(`SELECT COLUMN_NAME nombre, COLUMN_TYPE tipo,
            IS_NULLABLE anulable, COLUMN_DEFAULT defecto, EXTRA extra
            FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=? AND TABLE_NAME=?
            ORDER BY COLUMN_NAME`, [nombre, tabla]);
          expect(referencia).toEqual(columnas);
        }
        // El ajuste ALA-T027 amplía la equivalencia a índices, CHECK y FKs de
        // todas las tablas afectadas, no solo a sus columnas y tipos.
        for (const tabla of ['negocios', 'usuarios', 'licencias',
          'operaciones_licencia', 'envios_correo', 'servicios', 'sucursales',
          'configuracion_agenda', 'clientes', 'citas',
          'bloqueos_temporales', 'sesiones_reserva_publica',
          'operaciones_apartado', 'intentos_reserva_publica',
          // M4 agrega tablas y amplía auditoría: también se contrasta su DDL canónico.
          'intentos_cita_manual', 'eventos_cita', 'eventos_auditoria',
          // M5 comprueba también identidad compuesta y límites del raster persistido.
          'uniones_cliente', 'recursos_portal', 'personalizacion_portal',
          // M5-T132 comprueba también la bandeja, la FK del botón y los cortes.
          'configuracion_automatizaciones', 'condiciones_confirmacion_cita', 'canales_whatsapp',
          'envios_whatsapp', 'eventos_whatsapp', 'acciones_confirmacion', 'cortes_reporte', 'filas_corte_reporte']) {
          expect(nombres).toContain(tabla);
          const fechas = `SELECT COLUMN_NAME columna,
            DATETIME_PRECISION precisionTemporal FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA=? AND TABLE_NAME=? AND DATA_TYPE='datetime'
            ORDER BY ORDINAL_POSITION`;
          const [fechasMigracion] = await conexion.query(fechas, [migradaNombre, tabla]);
          const [fechasSql] = await conexion.query(fechas, [nombre, tabla]);
          expect(fechasSql).toEqual(fechasMigracion);
          for (const consulta of [
            `SELECT INDEX_NAME nombre, NON_UNIQUE noUnico, SEQ_IN_INDEX orden,
              COLUMN_NAME columna FROM information_schema.STATISTICS
              WHERE TABLE_SCHEMA=? AND TABLE_NAME=? ORDER BY INDEX_NAME, SEQ_IN_INDEX`,
            `SELECT CONSTRAINT_NAME nombre, CONSTRAINT_TYPE tipo
              FROM information_schema.TABLE_CONSTRAINTS WHERE TABLE_SCHEMA=? AND TABLE_NAME=?
              ORDER BY CONSTRAINT_NAME`,
            `SELECT CONSTRAINT_NAME nombre, COLUMN_NAME columna,
              REFERENCED_TABLE_NAME tablaDestino, REFERENCED_COLUMN_NAME columnaDestino
              FROM information_schema.KEY_COLUMN_USAGE
              WHERE TABLE_SCHEMA=? AND TABLE_NAME=? AND REFERENCED_TABLE_NAME IS NOT NULL
              ORDER BY CONSTRAINT_NAME, ORDINAL_POSITION`,
            `SELECT c.CONSTRAINT_NAME nombre, c.CHECK_CLAUSE expresion
              FROM information_schema.TABLE_CONSTRAINTS t
              JOIN information_schema.CHECK_CONSTRAINTS c
                ON c.CONSTRAINT_SCHEMA=t.CONSTRAINT_SCHEMA
                AND c.CONSTRAINT_NAME=t.CONSTRAINT_NAME
              WHERE t.TABLE_SCHEMA=? AND t.TABLE_NAME=? AND t.CONSTRAINT_TYPE='CHECK'
              ORDER BY c.CONSTRAINT_NAME`,
            `SELECT CONSTRAINT_NAME nombre, UPDATE_RULE reglaUpdate, DELETE_RULE reglaDelete
              FROM information_schema.REFERENTIAL_CONSTRAINTS
              WHERE CONSTRAINT_SCHEMA=? AND TABLE_NAME=? ORDER BY CONSTRAINT_NAME`,
          ]) {
            const [migracion] = await conexion.query(consulta, [migradaNombre, tabla]);
            const [sql] = await conexion.query(consulta, [nombre, tabla]);
            expect(sql).toEqual(migracion);
          }
        }
        // Compara también la protección inmutable del historial en las dos instalaciones.
        const triggers = `SELECT TRIGGER_NAME nombre,ACTION_TIMING momento,
          EVENT_MANIPULATION evento,EVENT_OBJECT_TABLE tabla,ACTION_STATEMENT sentencia
          FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=?
          ORDER BY TRIGGER_NAME`;
        const [triggersMigrados] = await conexion.query(triggers, [migradaNombre]);
        const [triggersSql] = await conexion.query(triggers, [nombre]);
        // El estilo de indentación y CRLF del SQL autónomo no cambian el cuerpo del trigger.
        const normalizar = (filas: unknown) => (filas as { sentencia: string }[]).map((fila) => ({
          ...fila, sentencia: fila.sentencia.split(/\r?\n/).map((linea) => linea.trim()).join('\n'),
        }));
        expect(normalizar(triggersSql)).toEqual(normalizar(triggersMigrados));
        expect(migrada.options).toMatchObject({ synchronize: false, migrationsRun: false });
        const antes = await migrada.query('SELECT COUNT(*) total FROM migrations');
        // El número crece por módulo; lo esencial es que todo esté aplicado una sola vez.
        expect(Number(antes[0].total)).toBe(migrada.migrations.length);
        await expect(segunda.runMigrations({ transaction: 'each' })).resolves.toEqual([]);
        const despues = await migrada.query('SELECT COUNT(*) total FROM migrations');
        expect(despues).toEqual(antes);
      } finally {
        await conexion.query(`DROP DATABASE IF EXISTS \`${nombre}\``);
        await conexion.end();
      }
    });
  }, 60000);

  it('admite suspensión efectiva con remanente cero y conserva versión', async () => {
    await conBaseMigrada(async (db) => {
      const negocio = await db.query(`INSERT INTO negocios
        (nombre, slug, email_contacto) VALUES ('Cero', ?, 'cero@example.test')`,
        [`cero-${randomUUID()}`]);
      const id = Number(negocio.insertId);
      // creado_en antecede a la habilitación; el bloqueo llega después del vencimiento.
      await db.query(`INSERT INTO licencias (negocio_id, creado_en, habilitada_en,
        vence_en, suspension_solicitada_en, bloqueo_programado_en, suspendida_en,
        congelada_en, remanente_ms, version_vencimiento)
        VALUES (?, '2024-01-01 00:00:00', '2024-01-02 00:00:00',
          '2025-01-02 00:00:00', '2025-01-01 00:00:00', '2025-01-03 00:00:00',
          '2025-01-03 00:00:00', '2025-01-03 00:00:00', 0, 2)`, [id]);
      const filas = await db.query(`SELECT remanente_ms remanente, version_vencimiento version
        FROM licencias WHERE negocio_id=?`, [id]);
      expect(filas[0]).toMatchObject({ remanente: '0', version: 2 });
    });
  });
});
