import { Check, Column, Entity, Index, JoinColumn, ManyToOne, PrimaryGeneratedColumn } from 'typeorm';
import { Negocio } from '../../negocios/entities/negocio.entity';
import { Usuario } from '../../usuarios/entities/usuario.entity';
import { Cita } from '../../disponibilidad/entities/cita.entity';
import { SesionReservaPublica } from '../../reservas-publicas/entities/sesion-reserva-publica.entity';

export type AccionEventoCita = 'alta' | 'cambio_estado' | 'cancelacion' | 'reactivacion' | 'cambio_horario';

/** Cada versión agrega una fila. La migración protege UPDATE/DELETE mediante triggers. */
@Entity({ name: 'eventos_cita' })
@Index('uq_ec_negocio_id', ['negocioId', 'id'], { unique: true })
@Index('uq_ec_cita_version', ['negocioId', 'citaId', 'versionResultante'], { unique: true })
@Index('idx_ec_cita_fecha', ['negocioId', 'citaId', 'ocurridoEn', 'id'])
@Index('idx_ec_actor_fecha', ['negocioId', 'actorUsuarioId', 'ocurridoEn'])
@Index('idx_ec_sesion', ['negocioId', 'sesionPublicaId'])
@Index('idx_ec_referencia_whatsapp', ['negocioId', 'referenciaWhatsapp'])
@Check('chk_ec_actor', '(actor_usuario_id IS NOT NULL) + (sesion_publica_id IS NOT NULL) + (referencia_whatsapp IS NOT NULL) + (proceso_sistema IS NOT NULL) = 1')
@Check('chk_ec_referencia_whatsapp', 'referencia_whatsapp IS NULL OR CHAR_LENGTH(TRIM(referencia_whatsapp)) > 0')
@Check('chk_ec_proceso_sistema', 'proceso_sistema IS NULL OR CHAR_LENGTH(TRIM(proceso_sistema)) > 0')
@Check('chk_ec_accion_whatsapp', "referencia_whatsapp IS NULL OR accion IN ('cambio_estado','cancelacion')")
@Check('chk_ec_accion_sistema', "proceso_sistema IS NULL OR accion='cancelacion'")
@Check('chk_ec_origen_publico', "sesion_publica_id IS NULL OR accion='alta'")
@Check('chk_ec_version', 'version_resultante >= 1')
export class EventoCita {
  @PrimaryGeneratedColumn({ type: 'bigint', unsigned: true })
  id: string;

  @Column({ name: 'negocio_id', type: 'int', unsigned: true })
  negocioId: number;

  @Column({ name: 'cita_id', type: 'int', unsigned: true })
  citaId: number;

  // Exactamente una identidad: cuenta, sesión, referencia externa o proceso conocido.
  @Column({ name: 'actor_usuario_id', type: 'int', unsigned: true, nullable: true })
  actorUsuarioId: number | null;

  @Column({ name: 'sesion_publica_id', type: 'int', unsigned: true, nullable: true })
  sesionPublicaId: number | null;

  @Column({ name: 'referencia_whatsapp', type: 'varchar', length: 128, nullable: true })
  referenciaWhatsapp: string | null;

  @Column({ name: 'proceso_sistema', type: 'varchar', length: 80, nullable: true })
  procesoSistema: string | null;

  // El discriminador calculado también clasifica eventos históricos sin tocar sus triggers.
  @Column({ name: 'actor_tipo', type: 'varchar', length: 20, asExpression: `CASE WHEN actor_usuario_id IS NOT NULL THEN 'usuario' WHEN sesion_publica_id IS NOT NULL THEN 'sesion_publica' WHEN referencia_whatsapp IS NOT NULL THEN 'cliente_whatsapp' WHEN proceso_sistema IS NOT NULL THEN 'sistema' ELSE NULL END`, generatedType: 'STORED', nullable: true, insert: false, update: false })
  actorTipo: string | null;

  @ManyToOne(() => Negocio, { nullable: false, onDelete: 'RESTRICT' })
  @JoinColumn({ name: 'negocio_id', referencedColumnName: 'id', foreignKeyConstraintName: 'fk_ec_negocio' })
  negocio: Negocio;

  @ManyToOne(() => Cita, { nullable: false, onDelete: 'RESTRICT' })
  @JoinColumn([{ name: 'negocio_id', referencedColumnName: 'negocioId', foreignKeyConstraintName: 'fk_ec_cita' },
    { name: 'cita_id', referencedColumnName: 'id' }])
  cita: Cita;

  @ManyToOne(() => Usuario, { nullable: true, onDelete: 'RESTRICT' })
  @JoinColumn([{ name: 'negocio_id', referencedColumnName: 'negocioId', foreignKeyConstraintName: 'fk_ec_actor' },
    { name: 'actor_usuario_id', referencedColumnName: 'id' }])
  actor: Usuario | null;

  @ManyToOne(() => SesionReservaPublica, { nullable: true, onDelete: 'RESTRICT' })
  @JoinColumn([{ name: 'negocio_id', referencedColumnName: 'negocioId', foreignKeyConstraintName: 'fk_ec_sesion' },
    { name: 'sesion_publica_id', referencedColumnName: 'id' }])
  sesionPublica: SesionReservaPublica | null;

  @Column({ type: 'enum', enum: ['alta', 'cambio_estado', 'cancelacion', 'reactivacion', 'cambio_horario'] })
  accion: AccionEventoCita;

  // El escritor usa su reloj capturado; el default conserva el contrato del DDL.
  @Column({ name: 'ocurrido_en', type: 'datetime', precision: 6, default: () => 'CURRENT_TIMESTAMP(6)' })
  ocurridoEn: Date;

  @Column({ name: 'version_resultante', type: 'int', unsigned: true })
  versionResultante: number;

  // Los escritores seleccionan campos operativos; nunca asignan el formulario completo.
  @Column({ name: 'valores_antes', type: 'json', nullable: true })
  valoresAntes: Record<string, unknown> | null;

  @Column({ name: 'valores_despues', type: 'json' })
  valoresDespues: Record<string, unknown>;

  @Column({ type: 'varchar', length: 2000, nullable: true })
  motivo: string | null;
}
