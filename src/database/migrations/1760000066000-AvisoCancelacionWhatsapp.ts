import type { MigrationInterface, QueryRunner } from 'typeorm';

const TIPOS_ANTERIORES = "ENUM('inicial_pendiente','inicial_confirmada','recordatorio')";
const TIPOS_CON_CANCELACION = "ENUM('inicial_pendiente','inicial_confirmada','recordatorio','cancelacion_por_plazo')";

/** Amplía ambos lados de la referencia que vincula el botón a su mensaje inicial. */
export class AvisoCancelacionWhatsapp1760000066000 implements MigrationInterface {
  name = 'AvisoCancelacionWhatsapp1760000066000';

  async up(queryRunner: QueryRunner): Promise<void> {
    await this.cambiarTipos(queryRunner, TIPOS_CON_CANCELACION);
  }

  async down(queryRunner: QueryRunner): Promise<void> {
    const avisos: unknown[] = await queryRunner.query(
      "SELECT id FROM envios_whatsapp WHERE tipo = 'cancelacion_por_plazo' LIMIT 1");
    if (avisos.length) throw new Error('No se puede retirar el tipo de envío con avisos de cancelación registrados.');
    await this.cambiarTipos(queryRunner, TIPOS_ANTERIORES);
  }

  private async cambiarTipos(queryRunner: QueryRunner, tipos: string): Promise<void> {
    await queryRunner.query('ALTER TABLE acciones_confirmacion DROP FOREIGN KEY fk_ac_envio');
    await queryRunner.query(`ALTER TABLE envios_whatsapp MODIFY COLUMN tipo ${tipos} NOT NULL`);
    await queryRunner.query(`ALTER TABLE acciones_confirmacion
      MODIFY COLUMN tipo_envio ${tipos} NOT NULL DEFAULT 'inicial_pendiente',
      ADD CONSTRAINT fk_ac_envio FOREIGN KEY (negocio_id,cita_id,generacion,tipo_envio,envio_id)
        REFERENCES envios_whatsapp(negocio_id,cita_id,generacion,tipo,id) ON DELETE RESTRICT`);
  }
}
