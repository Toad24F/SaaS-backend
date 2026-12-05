import type { MigrationInterface, QueryRunner } from 'typeorm';

export class WhatsappPlataforma1760000070000 implements MigrationInterface {
  name = 'WhatsappPlataforma1760000070000';

  async up(queryRunner: QueryRunner): Promise<void> {
    // Los envíos y las acciones existentes conservan sus identificadores y firmas.
    await queryRunner.query(`ALTER TABLE canales_whatsapp DROP INDEX uq_cw_remitente,
      ADD INDEX idx_cw_remitente (remitente_externo_id)`);
    await queryRunner.query(`ALTER TABLE envios_whatsapp
      ADD INDEX idx_ew_referencia_externa (referencia_externa),
      ADD INDEX idx_ew_correlacion (correlacion_proveedor)`);
    await queryRunner.query(`ALTER TABLE acciones_confirmacion
      ADD accion ENUM('confirmar','cancelar') NOT NULL DEFAULT 'confirmar' AFTER envio_id,
      DROP INDEX uq_ac_envio, ADD UNIQUE KEY uq_ac_envio_accion (negocio_id,envio_id,accion)`);
    for (const tabla of ['citas', 'filas_corte_reporte']) {
      await queryRunner.query(`ALTER TABLE ${tabla}
        MODIFY causa_cancelacion ENUM('falta_confirmacion_plazo','cliente_whatsapp') NULL`);
    }
    await queryRunner.query(`ALTER TABLE eventos_cita DROP CONSTRAINT chk_ec_accion_whatsapp,
      ADD CONSTRAINT chk_ec_accion_whatsapp CHECK
        (referencia_whatsapp IS NULL OR accion IN ('cambio_estado','cancelacion'))`);
  }

  async down(queryRunner: QueryRunner): Promise<void> {
    // Evita revertir parcialmente un esquema que ya contiene canales compartidos o cancelaciones.
    const [uso] = await queryRunner.query(`SELECT (
      EXISTS(SELECT 1 FROM canales_whatsapp GROUP BY remitente_externo_id HAVING COUNT(*) > 1)
      OR EXISTS(SELECT 1 FROM acciones_confirmacion WHERE accion='cancelar')
      OR EXISTS(SELECT 1 FROM citas WHERE causa_cancelacion='cliente_whatsapp')
      OR EXISTS(SELECT 1 FROM filas_corte_reporte WHERE causa_cancelacion='cliente_whatsapp')
      OR EXISTS(SELECT 1 FROM eventos_cita WHERE referencia_whatsapp IS NOT NULL AND accion='cancelacion')
    ) AS activo`);
    if (Number(uso.activo)) throw new Error('WhatsApp de plataforma ya registra uso; corrija hacia delante.');
    await queryRunner.query(`ALTER TABLE eventos_cita DROP CONSTRAINT chk_ec_accion_whatsapp,
      ADD CONSTRAINT chk_ec_accion_whatsapp CHECK (referencia_whatsapp IS NULL OR accion='cambio_estado')`);
    for (const tabla of ['citas', 'filas_corte_reporte']) {
      await queryRunner.query(`ALTER TABLE ${tabla} MODIFY causa_cancelacion ENUM('falta_confirmacion_plazo') NULL`);
    }
    await queryRunner.query(`ALTER TABLE acciones_confirmacion DROP INDEX uq_ac_envio_accion,
      DROP COLUMN accion, ADD UNIQUE KEY uq_ac_envio (negocio_id,envio_id)`);
    await queryRunner.query('ALTER TABLE envios_whatsapp DROP INDEX idx_ew_referencia_externa, DROP INDEX idx_ew_correlacion');
    await queryRunner.query(`ALTER TABLE canales_whatsapp DROP INDEX idx_cw_remitente,
      ADD UNIQUE KEY uq_cw_remitente (remitente_externo_id)`);
  }
}
