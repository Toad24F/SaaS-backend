import { createHmac } from 'node:crypto';
import type { Request } from 'express';
import type { RecepcionWhatsappService } from './recepcion-whatsapp.service';
import { WebhookWhatsappController } from './webhook-whatsapp.http';

describe('M5-T131 · frontera del webhook', () => {
  it('encapsula errores inesperados antes del logger HTTP y conserva el reintento del proveedor', async () => {
    const secretoApp = 'token-privado-de-prueba';
    const cuerpo = Buffer.from(JSON.stringify({ object: 'whatsapp_business_account', entry: [],
      contacto: 'telefono-privado', notas: 'notas-privadas' }));
    const recibir = jest.fn(async () => { throw new Error(`${secretoApp} ${cuerpo.toString()}`); });
    const webhook = new WebhookWhatsappController({ secretoApp }, { recibir } as unknown as RecepcionWhatsappService);
    const firma = `sha256=${createHmac('sha256', secretoApp).update(cuerpo).digest('hex')}`;
    await expect(webhook.recibir({ body: cuerpo } as Request, firma)).rejects.toMatchObject({
      status: 503, message: 'No se pudo completar la recepción de WhatsApp.',
    });
    expect(recibir).toHaveBeenCalled();
  });
});
