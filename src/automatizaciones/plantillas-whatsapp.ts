import type { Cita } from '../disponibilidad/entities/cita.entity';
import type { Sucursal } from '../sucursales/entities/sucursal.entity';
import type { TipoEnvioWhatsapp } from './entities/envio-whatsapp.entity';

export interface PlantillaWhatsapp {
  cuerpo: string[];
  respuestaRapida?: string;
  respuestaCancelacion?: string;
}

/** Lista explícita de campos históricos que pueden salir de la cita hacia la bandeja. */
export function resumenWhatsapp(cita: Cita) {
  return {
    nombreNegocio: cita.nombreNegocio,
    nombreServicio: cita.nombreServicio,
    nombreSucursal: cita.nombreSucursal,
    nombreProfesional: cita.nombreProfesional,
    inicioUtc: cita.inicioUtc.toISOString(),
    zonaHoraria: cita.zonaHorariaReserva,
  };
}

function fechaEnZona(instante: Date, zona: string): string {
  const fecha = new Intl.DateTimeFormat('es-MX', {
    dateStyle: 'short', timeStyle: 'medium', hourCycle: 'h23', timeZone: zona,
  }).format(instante);
  const desfase = new Intl.DateTimeFormat('es-MX', { timeZone: zona, timeZoneName: 'longOffset' })
    .formatToParts(instante).find((parte) => parte.type === 'timeZoneName')?.value;
  return `${fecha} ${zona} (${desfase})`;
}

type DatosPlantillaWhatsapp =
  | { tipo: 'inicial_pendiente'; vencimientoUtc: Date | null; respuestaRapida: string; respuestaCancelacion?: string }
  | { tipo: 'cancelacion_por_plazo' }
  | { tipo: Exclude<TipoEnvioWhatsapp, 'inicial_pendiente' | 'cancelacion_por_plazo'>; ubicacion: Pick<Sucursal, 'urlGoogleMaps' | 'direccion'> };

/** Las plantillas comparten los cinco parámetros del resumen. */
export function construirPlantillaWhatsapp(cita: Cita, datos: DatosPlantillaWhatsapp): PlantillaWhatsapp {
  const resumen = resumenWhatsapp(cita);
  const cuerpo = [resumen.nombreNegocio ?? 'Negocio', resumen.nombreServicio ?? 'Servicio',
    resumen.nombreSucursal ?? 'Sucursal', resumen.nombreProfesional ?? 'Profesional',
    fechaEnZona(cita.inicioUtc, resumen.zonaHoraria)];
  if (datos.tipo === 'cancelacion_por_plazo') return { cuerpo };
  if (datos.tipo !== 'inicial_pendiente') {
    const { urlGoogleMaps, direccion } = datos.ubicacion;
    cuerpo.push(urlGoogleMaps ?? `https://www.google.com/maps/search/?${new URLSearchParams({ api: '1', query: direccion })}`);
    return { cuerpo };
  }
  cuerpo.push(datos.vencimientoUtc
    ? `Confirma antes de ${fechaEnZona(datos.vencimientoUtc, resumen.zonaHoraria)}. Si no confirmas, la cita puede quedar sujeta a cancelación.`
    : 'Seguimiento manual; sin cancelación automática por plazo.');
  return { cuerpo, respuestaRapida: datos.respuestaRapida,
    ...(datos.respuestaCancelacion ? { respuestaCancelacion: datos.respuestaCancelacion } : {}) };
}
