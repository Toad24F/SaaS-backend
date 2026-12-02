import { Rol } from '../src/auth/enums/rol.enum';
import { filasManuales } from './support/cita-manual';
import { completarManual, conNavegadorOperativo } from './support/navegador-operativo';

describe('M5-T139/T140 · aceptación en Edge con API y MariaDB desechable', () => {
  it('el Profesional crea, mueve, cancela y reactiva su propia cita y recibe rechazo ante citas ajenas', async () => {
    await conNavegadorOperativo(Rol.PROFESIONAL, async (f) => {
      const { page, ver } = f;
      const actor = f.actor(Rol.PROFESIONAL);
      const antes = await filasManuales(f.db);
      const ajenas = [
        antes.citas.find(cita => cita.negocioId === actor.negocioId && cita.personalId !== actor.id)!,
        antes.citas.find(cita => cita.negocioId !== actor.negocioId)!,
      ];
      const dialogo = await completarManual(f, true);
      await ver(dialogo.getByRole('button', { name: 'Buscar clientes' })).toHaveCount(0);
      await dialogo.getByRole('button', { name: 'Confirmar cita', exact: true }).press('Enter');
      await ver(dialogo).toContainText('Cita registrada');
      const cita = (await filasManuales(f.db)).citas.at(-1)!;
      expect(cita).toMatchObject({ personalId: actor.id, negocioId: actor.negocioId, estado: 'confirmada', version: 1 });
      await dialogo.getByRole('button', { name: 'Volver a la agenda', exact: true }).press('Enter');
      await page.locator(`[data-agenda-cita="${cita.id}"]`).press('Enter');
      const detalle = page.locator('#dialogo-app');
      await detalle.getByLabel('Nueva fecha').fill('2026-11-09');
      await detalle.getByLabel('Nueva hora').fill('11:00');
      await detalle.getByRole('button', { name: 'Guardar horario' }).press('Enter');
      await ver(detalle).toContainText('11:00');

      // Espera el reemplazo del editor para comprobar el estado confirmado por la API.
      for (const estado of ['cancelada', 'confirmada']) {
        const anterior = await detalle.locator('.agenda-editor-estado').first().elementHandle();
        await detalle.getByLabel('Estado de la cita').selectOption(estado);
        await detalle.getByRole('button', { name: 'Guardar estado' }).press('Enter');
        if (estado === 'cancelada') await page.getByRole('button', { name: 'Sí, cancelar cita' }).press('Enter');
        await ver.poll(() => anterior!.evaluate(elemento => elemento.isConnected)).toBe(false);
        await ver(detalle.getByLabel('Estado de la cita')).toHaveValue(estado);
      }

      // Conserva el JWT de Profesional para comprobar el rechazo aun al dirigir requests a los IDs ajenos.
      const api = await f.app.getUrl();
      const headers = { Authorization: `Bearer ${f.token(actor.id)}` };
      for (const ajena of ajenas) {
        await ver(page.locator(`[data-agenda-cita="${ajena.id}"]`)).toHaveCount(0);
        const lectura = await page.request.get(`${api}/citas/${ajena.id}`, { headers });
        const escritura = await page.request.patch(`${api}/citas/${ajena.id}/estado`, {
          headers, data: { estado: 'cancelada', version: ajena.version },
        });
        expect(lectura.status()).toBe(404);
        expect(escritura.status()).toBe(404);
        expect(await lectura.text()).not.toContain(ajena.nombreContacto!);
      }
      const despues = await filasManuales(f.db);
      expect(despues.citas.filter(c => c.id !== cita.id)).toEqual(antes.citas);
      expect(despues.citas.at(-1)).toMatchObject({
        id: cita.id, estado: 'confirmada', version: 4, inicioUtc: new Date('2026-11-09T17:00:00Z'),
      });
      expect(despues.eventos.filter(e => e.citaId === cita.id).map(e => e.accion)).toEqual(
        ['alta', 'cambio_horario', 'cancelacion', 'reactivacion']);
      expect(f.errores).toEqual([]);
    });
  }, 120_000);

  it.each([390, 1366])('correos a %i px conserva filtros, total, teclado y distingue vacío de error', async (ancho) => {
    await conNavegadorOperativo(Rol.SUPERADMIN, async ({ page, url, ver, db, negocios, errores }) => {
      const id = negocios[0].id;
      // Sembrar 26 pendientes y un enviado permite distinguir contador total, página y filtro.
      await db.query(`INSERT INTO envios_correo (negocio_id,tipo,correo_destinatario,clave_dedupe,licencia_id,
        version_vencimiento,estado,proximo_intento_en,creado_en,confirmado_en)
        SELECT ?,'aviso_vencimiento','qa@example.test',CONCAT('t140-',seq),l.id,seq,
        IF(seq=27,'enviado','pendiente'),'2026-11-09',DATE_ADD('2026-11-08',INTERVAL seq MINUTE),
        IF(seq=27,'2026-11-08',NULL) FROM seq_1_to_27 JOIN licencias l ON l.negocio_id=?`, [id, id]);
      await page.setViewportSize({ width: ancho, height: 900 });
      await page.goto(`${url}/admin/negocio/${id}`);
      await page.getByRole('tab', { name: 'General', exact: true }).press('End');
      const panel = page.getByRole('tabpanel', { name: /Historial de correos/ });
      await ver(panel.getByRole('heading', { name: 'Historial de correos' })).toBeVisible();
      await panel.locator('[data-correo-filtro="estado"]').selectOption('pendiente');
      await panel.locator('[data-correo-filtro="desde"]').fill('2026-11-08');
      await ver(panel.getByRole('status')).toHaveText(/1.25 de 26 correos/);
      const siguiente = panel.getByRole('button', { name: 'Siguiente', exact: true });
      await siguiente.focus();
      await ver(siguiente).toBeInViewport();
      await page.keyboard.press('Enter');
      await ver(panel.getByRole('status')).toHaveText(/26.26 de 26 correos/);
      await ver(panel.locator('[data-correo-resultados]')).toBeFocused();
      await panel.locator('[data-correo-filtro="tipo"]').selectOption('recuperacion');
      await ver(panel.getByRole('heading', { name: 'No hay correos con estos filtros' })).toBeVisible();
      const ruta = `**/negocios/${id}/envios?*`;
      // Simula solo la indisponibilidad; páginas, filtros y vacío los responde Nest.
      await page.route(ruta, route => route.fulfill({ status: 503, json: { message: 'Fallo sintético' } }));
      await panel.getByRole('button', { name: 'Actualizar' }).press('Enter');
      await ver(panel.getByRole('alert')).toHaveText('No pudimos cargar el historial.');
      await ver(panel.getByRole('heading', { name: 'No hay correos con estos filtros' })).toHaveCount(0);
      await page.unroute(ruta);
      await panel.getByRole('button', { name: 'Reintentar' }).press('Enter');
      await ver(panel.getByRole('heading', { name: 'No hay correos con estos filtros' })).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
      expect(errores).toEqual([]);
    });
  }, 120_000);

  it.each([390, 1366])('bloqueos a %i px conserva filtros, total, teclado y distingue vacío de error', async (ancho) => {
    await conNavegadorOperativo(Rol.ADMIN_NEGOCIO, async f => {
      const { page, url, ver, db, negocios } = f;
      const negocio = negocios[0];
      const actor = f.actor(Rol.ADMIN_NEGOCIO);
      await db.query(`INSERT INTO bloqueos_horario
        (negocio_id,sucursal_id,creador_usuario_id,tipo,motivo,fecha_inicio,fecha_fin)
        SELECT ?,?,?,'vacaciones',CONCAT('Prueba teclado ',seq),
        IF(seq=27,'2026-11-01','2026-11-10'),IF(seq=27,'2026-11-01','2026-11-10') FROM seq_1_to_27`,
      [negocio.id, negocio.sucursales[0].id, actor.id]);
      await page.setViewportSize({ width: ancho, height: 900 });
      await page.goto(`${url}/admin/disponibilidad/equipo`);
      await page.getByRole('tab', { name: 'Bloqueos', exact: true }).press('Enter');
      const directorio = page.locator('.bloqueos-directorio');
      await ver(directorio.getByRole('status')).toHaveText(/1.25 de 26 bloqueos/);
      const siguiente = directorio.getByRole('button', { name: 'Siguiente', exact: true });
      await siguiente.focus();
      await ver(siguiente).toBeInViewport();
      await page.keyboard.press('Enter');
      await ver(directorio.getByRole('status')).toHaveText(/26.26 de 26 bloqueos/);
      await ver(directorio.locator('[data-resultados-bloqueos]')).toBeFocused();
      await directorio.getByLabel('Vigencia').selectOption('anteriores');
      await ver(directorio.getByText('Prueba teclado 27', { exact: true })).toBeVisible();
      const buscar = directorio.getByLabel('Buscar bloqueo');
      await buscar.focus();
      await page.keyboard.type('Sin coincidencia');
      await ver(directorio.getByRole('heading', { name: 'Sin bloqueos en esta vista' })).toBeVisible();
      const ruta = '**/bloqueos?*';
      await page.route(ruta, route => route.fulfill({ status: 503, json: { message: 'Fallo sintético' } }));
      await directorio.getByRole('button', { name: 'Limpiar filtros' }).press('Enter');
      await ver(directorio.getByRole('alert')).toHaveText('No pudimos cargar los bloqueos.');
      await ver(directorio.getByRole('heading', { name: 'Sin bloqueos en esta vista' })).toHaveCount(0);
      await page.unroute(ruta);
      await directorio.getByRole('button', { name: 'Reintentar' }).press('Enter');
      await ver(directorio.getByRole('status')).toHaveText(/1.25 de 26 bloqueos/);
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
      expect(f.errores).toEqual([]);
    });
  }, 120_000);
});
