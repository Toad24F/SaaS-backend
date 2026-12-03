import { Logger } from '@nestjs/common';
import type { DataSource } from 'typeorm';
import { MetricasOperativasService } from './metricas-operativas.service';

describe('M5-T130–T131 · métricas operativas', () => {
  afterEach(() => jest.restoreAllMocks());

  it('publica solo conteos y edades numéricos de las bandejas, seguimiento y cortes', async () => {
    const ahora = new Date('2026-12-01T18:00:00Z');
    const query = jest.fn().mockResolvedValue([{ trabajos: '3', edadTrabajoSegundos: '90',
      inciertos: '2', fallidos: '4', seguimiento: '5', demoraCanceladorSegundos: null,
      cortes: '7', contacto: 'sentinela-privada' }]);
    const log = jest.spyOn(Logger.prototype, 'log').mockImplementation(() => undefined);
    await new MetricasOperativasService({ query } as unknown as DataSource).registrar(ahora);
    expect(query.mock.calls[0][1]).toEqual([ahora, ahora, ahora, ahora, ahora]);
    expect(log).toHaveBeenCalledWith({ evento: 'estado_operativo', trabajos: 3, edadTrabajoSegundos: 90,
      inciertos: 2, fallidos: 4, seguimiento: 5, demoraCanceladorSegundos: null, cortes: 7 });
  });

  it('omite la muestra y registra un error fijo si la base falla con datos sensibles', async () => {
    const query = jest.fn().mockRejectedValue(new Error('SQL privado, teléfono, token y cuerpo'));
    const log = jest.spyOn(Logger.prototype, 'log').mockImplementation(() => undefined);
    const error = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    await expect(new MetricasOperativasService({ query } as unknown as DataSource)
      .registrar(new Date())).resolves.toBeUndefined();
    expect(log).not.toHaveBeenCalled();
    expect(error.mock.calls).toEqual([['Métricas operativas no disponibles.']]);
  });
});
