# Gestión de usuarios V1 · RS14 · Procedimiento operativo (bloqueo por operación de Auth tardía)

Estado: **riesgo residual aceptado provisionalmente** por el dueño (Bloque 5). No se afirma que el riesgo sea cero: este documento dice cómo se reconoce, se verifica y se resuelve. Se vuelve a confirmar en la revisión final (5D) que **no habilita acceso no autorizado**.

## 1. Qué es (y qué no es)
Una actualización de contraseña enviada a Auth por un intento anterior (que respondió 504 a la Edge Function) puede aplicarse **después** de que otra ejecución recuperó el alta, o incluso después de que la persona activó su cuenta.
- **Qué pasa:** la cuenta queda con una contraseña **aleatoria que nunca se mostró, se guardó ni se registró**. La contraseña elegida por la persona (o la temporal entregada) deja de funcionar.
- **Qué no pasa:** nadie conoce esa contraseña (no hay compromiso de credenciales), la cuenta conserva exactamente sus permisos y el servidor sigue decidiendo el estado; no se abre ningún acceso a datos.
- **Revocación de sesiones:** no se debilita. Una actualización administrativa de contraseña cierra las sesiones de la cuenta, y el gancho de PostgREST exige una sesión posterior a la fecha de revocación en las cuentas que la tienen.
- **Cuándo puede ocurrir:** solo si coinciden un timeout de Auth y un efecto remoto más lento que la ventana de recuperación (120 s; tope 15 s por llamada y presupuesto 100 s lo hacen improbable). Aplica a la recuperación de altas con la concesión de intentos activa y, de forma análoga, a un restablecimiento repetido.

## 2. Cómo se identifica el bloqueo
Síntoma: una persona **no puede ingresar** con la contraseña que debería funcionar, y alguna de estas circunstancias:
1. Se creó la cuenta (o se restableció la contraseña) y la pantalla informó un error de red / "El servicio de acceso no respondió" / "operación pudo haberse completado".
2. La cuenta figura **Activa** o **Pendiente de contraseña**, pero la persona recibe "usuario o contraseña incorrectos" con datos que sabe correctos.
No confundir con: cuenta **Desactivada** o **Credencial vencida** (el listado lo indica) ni con un error de tipeo (reintentar una vez copiando y pegando).

## 3. Verificación mediante auditoría (solo lectura)
1. En **Usuarios y permisos → Detalles → Consultar historial** revisar la secuencia de la cuenta. Esperable: `alta_reservada` → `auth_usuario_creado` → `auth_password_emitida` → `alta_confirmada` (→ `credencial_confirmada` cuando la persona eligió su contraseña).
2. Señales de una operación tardía: **dos** `auth_password_emitida` cercanas en el tiempo, o un `auth_password_emitida` con `ok: false` seguido de una recuperación posterior, o un cambio de contraseña en Auth posterior a `credencial_confirmada`.
3. Verificación de apoyo (solo lectura, por SQL): fecha de última actualización de la cuenta de Auth frente a la del último evento de la cuenta.
```sql
-- reemplazar <usuario> (sin dominio). Solo lectura.
select e.id, e.accion, e.registrado_en, e.despues
from public.cardiolink_usuarios_eventos_v1 e
where e.user_id = (select user_id from public.cardiolink_user_roles where cardiolink_user_key = '<usuario>@cardiolink.local')
order by e.id desc limit 20;
select u.updated_at, u.last_sign_in_at, u.banned_until from auth.users u where u.email = '<usuario>@cardiolink.local';
```
Si `auth.users.updated_at` es **posterior** al último evento de la cuenta, hubo un cambio de contraseña no registrado por una operación tardía: es el patrón de RS14.
4. **Si hubo un ingreso (`last_sign_in_at`) que la persona no reconoce, no es RS14: tratarlo como incidente** (ver §5).

## 4. Recuperación segura del acceso
1. Abrir el detalle de la cuenta → **Restablecer contraseña** (indicar un motivo, p. ej. "bloqueo por operación de Auth tardía"). El servidor emite una contraseña temporal de 72 h, deja la cuenta **sin acceso** hasta que la persona la cambie y cierra todas sus sesiones.
2. Entregar la temporal por un canal seguro (se muestra **una sola vez**; CardioLink no la envía por email ni WhatsApp). Si la pantalla informa que no pudo confirmar el cierre final de sesiones, **no se entrega nada**: repetir el restablecimiento.
3. La persona ingresa con la temporal y elige su contraseña (cambio obligatorio).
4. Confirmar en el historial: `credencial_emitida` (dos registros: administrador y revocación final), `credencial_confirmada` y el estado **Activa**.
5. No cambiar contraseñas directamente en el panel de Auth ni por SQL: se pierde la revocación de sesiones y la auditoría.

## 5. Escalamiento
- La persona no logra ingresar ni tras el restablecimiento: verificar que la cuenta no esté **Desactivada** ni bloqueada y que el restablecimiento haya terminado sin errores; reintentar una vez.
- Ingreso no reconocido, cuentas con varios restablecimientos seguidos o patrón repetido: **desactivar la cuenta** (corta el acceso de inmediato), restablecer la contraseña al reactivar y avisar al responsable de seguridad.
- Registrar el caso (cuenta, fecha, síntoma, resolución). No guardar contraseñas ni capturas con contraseñas.

## 6. Vigilancia
Revisar periódicamente (p. ej. cada semana tras la publicación) las cuentas con `auth_password_emitida` sin `credencial_confirmada` posterior y las cuentas Pendientes cuya temporal venció sin ingreso: son las candidatas a bloqueo o a olvido.
