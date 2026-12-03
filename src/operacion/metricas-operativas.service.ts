import { Injectable, Logger } from '@nestjs/common';
import { InjectDataSource } from '@nestjs/typeorm';
import { DataSource } from 'typeorm';

@Injectable()
export class MetricasOperativasService {
  private readonly logger = new Logger(MetricasOperativasService.name);

  constructor(@InjectDataSource() private readonly db: DataSource) {}

  async registrar(ahora: Date): Promise<void> {
    try {
      // La edad empieza cuando el trabajo es elegible, sin contar recordatorios futuros.
      // Las subconsultas devuelven cifras globales sin seleccionar contactos ni cuerpos.
      const [fila] = await this.db.query(`SELECT
        (SELECT COUNT(*) FROM envios_whatsapp WHERE estado IN ('pendiente','en_proceso')) trabajos,
        (SELECT TIMESTAMPDIFF(SECOND, MIN(proximo_intento_en), ?) FROM envios_whatsapp
          WHERE estado IN ('pendiente','en_proceso') AND proximo_intento_en <= ?) edadTrabajoSegundos,
        (SELECT COUNT(*) FROM envios_whatsapp WHERE estado='incierto') inciertos,
        (SELECT COUNT(*) FROM envios_whatsapp WHERE estado='fallido') fallidos,
        (SELECT COUNT(*) FROM condiciones_confirmacion_cita p
          JOIN citas c ON c.negocio_id=p.negocio_id AND c.id=p.cita_id AND c.condicion_vigente_id=p.id
          WHERE p.estado_politica='seguimiento_manual') seguimiento,
        (SELECT TIMESTAMPDIFF(SECOND, MIN(p.vencimiento_utc), ?) FROM condiciones_confirmacion_cita p
          JOIN citas c ON c.negocio_id=p.negocio_id AND c.id=p.cita_id AND c.condicion_vigente_id=p.id
          WHERE p.estado_politica='pendiente' AND p.vencimiento_utc <= ?
            AND c.estado='pendiente') demoraCanceladorSegundos,
        (SELECT COUNT(*) FROM cortes_reporte WHERE completo=TRUE AND expira_en > ?) cortes`,
      [ahora, ahora, ahora, ahora, ahora]);
      // Enumerar únicamente las columnas numéricas, aun si antes de loguear cambia el origen.
      this.logger.log({ evento: 'estado_operativo', trabajos: Number(fila.trabajos),
        edadTrabajoSegundos: fila.edadTrabajoSegundos === null ? null : Number(fila.edadTrabajoSegundos),
        inciertos: Number(fila.inciertos), fallidos: Number(fila.fallidos), seguimiento: Number(fila.seguimiento),
        demoraCanceladorSegundos: fila.demoraCanceladorSegundos === null ? null : Number(fila.demoraCanceladorSegundos),
        cortes: Number(fila.cortes) });
    } catch {
      this.logger.error('Métricas operativas no disponibles.');
    }
  }
}
