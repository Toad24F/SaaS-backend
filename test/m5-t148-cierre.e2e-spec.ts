import { Rol } from '../src/auth/enums/rol.enum';
import { conNavegadorOperativo } from './support/navegador-operativo';

describe('M5-T148 · unión e impresión con API y base test reales', () => {
  it.each([Rol.ADMIN_NEGOCIO, Rol.RECEPCIONISTA])('permite a %s rechazar y luego aceptar una unión con evidencia durable', async (rol) => {
    await conNavegadorOperativo(rol, async ({ db, page, url, ver, negocios, errores }) => {
      const negocio = negocios[0];
      const citaId = negocio.ocupaciones[0];
      const [antes] = await db.query('SELECT cliente_id,nombre_contacto,telefono_contacto FROM citas WHERE id=?', [citaId]);
      const destino = await db.query(`INSERT INTO clientes (negocio_id,nombre_completo,nombre_normalizado,telefono)
        SELECT negocio_id,'Destino de aceptación','destino de aceptación',telefono FROM clientes WHERE id=?`, [antes.cliente_id]);
      await page.goto(`${url}/admin/clientes`);
      await page.locator(`[data-directorio-abrir="${antes.cliente_id}"]:visible`).click();
      const panel = page.getByRole('dialog');
      await panel.getByRole('button', { name: 'Corregir ficha' }).click();
      await panel.getByLabel('Nombre completo').fill('Destino de aceptación');
      await panel.getByRole('button', { name: 'Guardar ficha' }).press('Enter');
      const aceptar = panel.getByRole('button', { name: 'Aceptar unión' });
      await ver(aceptar).toBeVisible();
      // Volver a la edición deja el vínculo original y ninguna operación de unión.
      await panel.getByRole('button', { name: 'Volver a editar', exact: true }).press('Enter');
      expect(await db.query('SELECT id FROM uniones_cliente WHERE negocio_id=?', [negocio.id])).toEqual([]);
      expect((await db.query('SELECT cliente_id FROM citas WHERE id=?', [citaId]))[0].cliente_id).toBe(antes.cliente_id);
      await panel.getByLabel('Nombre completo').fill('Destino de aceptación');
      await panel.getByRole('button', { name: 'Guardar ficha' }).press('Enter');
      await aceptar.press('Enter');
      await ver(panel.getByRole('heading', { name: 'Ficha del cliente', exact: true })).toBeVisible();
      await ver(panel.getByText('Destino de aceptación', { exact: true })).toBeVisible();
      await ver.poll(async () => (await db.query('SELECT cliente_id FROM citas WHERE id=?', [citaId]))[0].cliente_id)
        .toBe(Number(destino.insertId));
      const [despues] = await db.query('SELECT cliente_id,nombre_contacto,telefono_contacto FROM citas WHERE id=?', [citaId]);
      expect(despues).toEqual({ ...antes, cliente_id: Number(destino.insertId) });
      expect(await db.query('SELECT id FROM uniones_cliente WHERE negocio_id=?', [negocio.id])).toHaveLength(1);
      expect(errores).toEqual([]);
    });
  }, 120_000);

  it('prepara la colección completa del corte real y genera un PDF desde Edge', async () => {
    await conNavegadorOperativo(Rol.ADMIN_NEGOCIO, async ({ db, page, url, ver, negocios, errores }) => {
      // Se siembran más filas que una página de impresión en una fecha sin otras citas.
      await db.query(`INSERT INTO citas (negocio_id,sucursal_id,personal_id,servicio_id,cliente_id,
        inicio_utc,fin_utc,zona_horaria_reserva,estado,origen,costo_aceptado,nombre_servicio,nombre_sucursal,nombre_profesional)
        SELECT c.negocio_id,c.sucursal_id,c.personal_id,c.servicio_id,c.cliente_id,
          TIMESTAMPADD(MINUTE,s.seq,'2026-10-01 15:00:00'),
          TIMESTAMPADD(MINUTE,s.seq+20,'2026-10-01 15:00:00'),c.zona_horaria_reserva,
          'completada','manual',25.40,CONCAT('Servicio de corte ',s.seq),'Sede histórica','Profesional histórico'
        FROM citas c CROSS JOIN seq_1_to_101 s WHERE c.id=?`, [negocios[0].ocupaciones[0]]);
      await page.goto(`${url}/admin/reportes`);
      await page.getByLabel('Desde').fill('2026-10-01');
      await page.getByLabel('Hasta').fill('2026-10-01');
      await page.getByRole('button', { name: 'Generar reporte' }).press('Enter');
      const preparar = page.getByRole('button', { name: 'Preparar impresión' });
      const imprimir = page.getByRole('button', { name: 'Imprimir reporte' });
      await ver(preparar).toBeEnabled();
      await ver(imprimir).toBeDisabled();
      await preparar.press('Enter');
      await ver(imprimir).toBeEnabled();
      await page.emulateMedia({ media: 'print' });
      const tabla = page.locator('.reportes-coleccion-impresion');
      await ver(tabla.locator('tbody tr')).toHaveCount(101);
      await ver(tabla.getByText('Servicio de corte 101', { exact: true })).toBeVisible();
      await ver(imprimir).toBeHidden();
      await ver(page.getByText(/fecha de corte/i).first()).toBeVisible();
      expect((await page.pdf({ format: 'A4' })).subarray(0, 4).toString()).toBe('%PDF');
      const [corte] = await db.query(`SELECT COUNT(f.cita_id) filas
        FROM cortes_reporte c JOIN filas_corte_reporte f ON f.corte_id=c.id
        WHERE c.negocio_id=? AND c.completo=1`, [negocios[0].id]);
      expect(Number(corte.filas)).toBe(101);
      expect(errores).toEqual([]);
    });
  }, 120_000);
});
