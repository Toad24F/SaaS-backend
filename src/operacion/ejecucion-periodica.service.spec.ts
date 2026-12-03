import { EjecucionPeriodicaService } from './ejecucion-periodica.service';

describe('M1-T121–T122 ejecutor al arrancar y en cada ciclo', () => {
  it('M5-T131 detiene el arranque con un error sin parámetros de persistencia', async () => {
    const fallo = { conciliar: jest.fn(async () => { throw new Error('notas, token y SQL privado'); }) };
    const ciclo = new EjecucionPeriodicaService(fallo as never, {} as never, {} as never,
      { ahora: () => new Date('2026-12-01T18:00:00Z') }, true);
    await expect(ciclo.onApplicationBootstrap()).rejects.toMatchObject({
      message: 'Ciclo inicial de operación no disponible.',
    });
  });

  it('concilia, detecta y drena pendientes; el reinicio vuelve a ejecutar', async () => {
    const orden: string[] = [];
    const conciliador = { conciliar: jest.fn(async () => { orden.push('conciliar'); return 1; }) };
    const avisos = { detectarLimites: jest.fn(async () => { orden.push('limites'); return 1; }),
      detectar: jest.fn(async () => { orden.push('avisos'); return 1; }) };
    let pendientes = 2;
    const correo = { procesarUno: jest.fn(async () => {
      orden.push('correo'); return pendientes-- > 0 ? { estado: 'enviado' } : null;
    }) };
    const reloj = { ahora: () => new Date('2026-10-05T12:00:00Z') };
    // El temporizador usa el mismo ciclo que el arranque; se detiene al cerrar.
    const primero = new EjecucionPeriodicaService(conciliador as never, avisos as never,
      correo as never, reloj, true);
    await primero.onApplicationBootstrap();
    await primero.onModuleDestroy();
    expect(orden).toEqual(['conciliar', 'limites', 'avisos', 'correo', 'correo', 'correo']);
    pendientes = 1;
    const reiniciado = new EjecucionPeriodicaService(conciliador as never, avisos as never,
      correo as never, reloj, true);
    await reiniciado.onApplicationBootstrap();
    await reiniciado.onModuleDestroy();
    expect(orden.slice(6)).toEqual(['conciliar', 'limites', 'avisos', 'correo', 'correo']);
  });
});
