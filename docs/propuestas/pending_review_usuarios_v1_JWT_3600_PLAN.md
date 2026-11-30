# Gestión de usuarios V1 · Plan de cambio de `jwt_expiry` de Production a 3600 s (PREPARADO, NO EJECUTADO)

Production hoy: `jwt_expiry = 28000 s` (≈ 7 h 47 min). STAGING: 3600 s (valor por defecto). Medido el 2026-11-27 comparando la configuración de Auth remota en un directorio temporal (solo lectura). **Nada se cambió.** Requiere tu autorización explícita para ejecutarse en Production.

## 1. Por qué
- Un JWT ya emitido sigue valiendo hasta `exp` aunque se cierre la sesión o se desactive la cuenta (documentación oficial). En CardioLink el acceso a **datos** ya se corta de inmediato por la política y el gancho de sesiones; lo que sigue válido es el **token** hasta `exp` para recursos que no pasan por ese control (p. ej. una lectura de Storage ya cacheada en el borde).
- La documentación indica que la caché del borde sirve la respuesta autenticada **hasta que vence el JWT**. Medido en STAGING: una lectura se sirve desde el borde (HIT) aun después de borrar el objeto, hasta ≈ 60 s si se invalida; con otro parámetro de URL el borde no interviene. Con 28000 s la ventana teórica es ~7,8 h; con 3600 s, 1 h.
- 3600 s es el valor recomendado por la documentación (valores > 1 h "generalmente desaconsejados") y el único con el que se probó todo el módulo (QA de sesiones, revocación, primer ingreso).
- El módulo **no depende** del valor: `admin-users` no pasa `p_jwt_exp_seg` y la revocación se decide con `tokens_desde` y `session_id`, no con `exp`.

## 2. Cómo cambiarlo (de menor a mayor riesgo)
1. **Panel de Supabase → Authentication → Sessions → "JWT expiry" = 3600** (un solo campo; recomendado).
2. API de administración: `PATCH /v1/projects/tupacclmhaqiahhlttyz/config/auth` con **solo** `{"jwt_exp": 3600}` y un token personal del dueño (nunca en el repo ni en logs).
3. **NO usar `supabase config push`**: la comparación de configuración mostró 13 diferencias remotas respecto de los valores por defecto locales (`enable_signup=false`, `email.otp_length=8`, confirmaciones de email, `site_url`, tamaños de pool, MFA TOTP…). Un `push` las sobrescribiría.

## 3. Efecto esperado
- Solo afecta a los tokens que se emitan **después** del cambio. Los ya emitidos conservan su vencimiento (hasta ~7 h 47 min). Para acortarlo antes, esas personas deben volver a ingresar (no se cierra ninguna sesión desde acá).
- `supabase-js` renueva el token con el refresh token cada hora (autorefresco): no hay cierres de sesión; hay una renovación más por hora.
- No cambian políticas, funciones, Edge Functions ni datos. No requiere SQL.

## 4. Pre-requisitos y ventana
Ventana de poco uso (como las del 0B), sin altas ni restablecimientos en curso. Guardar el valor actual (28000) en la nota de la ventana para el rollback. Avisar al personal que, en el próximo ingreso, la sesión se renueva sola.

## 5. Verificación (humo)
1. Releer la configuración remota (misma comparación temporal): `auth.jwt_expiry` ya no aparece como diferencia (= 3600).
2. Ingresar con una cuenta real (la tuya) y comprobar en la respuesta de `/auth/v1/token` `expires_in = 3600` (o decodificar el `access_token`: `exp − iat = 3600`).
3. Mantener la sesión abierta más de 65 min y verificar que sigue operativa (autorefresco): agenda, pacientes y Usuarios y permisos.
4. Verificar que el Dueño, el Médico y la Secretaría reales siguen ingresando normalmente.
5. Repetir la medición del borde (objeto sintético en STAGING; en Production solo si lo autorizás) tras 1 h.

## 6. Criterios de detención
Cualquier cuenta real que no pueda ingresar o renovar sesión; errores `SESION_INVALIDA` repetidos en `admin-users` o en las demás Edge Functions; aumento de 401 en PostgREST. Ante cualquiera: rollback.

## 7. Rollback
Volver a poner `jwt_expiry = 28000` por el mismo canal (panel o API). Solo afecta a los tokens nuevos; no hay datos que restaurar.

## 8. Autorización requerida
Tuya, explícita, para: el cambio en Production, el canal elegido (panel o API) y la ventana. No requiere SQL, despliegues ni cambios de código.
