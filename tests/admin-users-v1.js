'use strict';
// tests/admin-users-v1.js · pruebas de la lógica PURA y revisión estática de la Edge Function admin-users (Gestión de usuarios V1, Bloque 2).
// Sin dependencias: sólo Node >= 18 (previsto: 22) y módulos nativos. NO usa red, secretos ni Supabase.
// Las pruebas con PostgreSQL real y flujos completos (entorno PGlite + Auth simulado) corren en el navegador:
//   tests/qa-usuarios-v1/admin-users-qa.html (ver tests/qa-usuarios-v1/LEEME.md). Este corredor cubre lo que no necesita base de datos.
// ATENCIÓN: este archivo se escribió en un entorno SIN Node: su lógica es la misma que corre en el navegador (admin-users-puras.mjs), pero este corredor
// de Node todavía no se ejecutó. Si falla en la primera corrida de CI por algo propio del corredor (no de las pruebas), corregirlo allí.
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const leer = (...p) => fs.readFileSync(path.join(root, ...p), 'utf8');

(async () => {
  const base = path.join(root, 'tests', 'qa-usuarios-v1');
  const core = await import(path.join(root, 'supabase', 'functions', 'admin-users', 'core.mjs'));
  const { puras, estaticas } = await import(path.join(base, 'admin-users-puras.mjs'));
  let ok = 0, mal = 0;
  const aserta = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  const t = async (nombre, fn) => { try { await fn(); ok++; console.log('OK    ' + nombre); } catch (e) { mal++; console.log('FALLA ' + nombre + ' :: ' + (e.message || e)); } };
  await puras(core, t, aserta);
  await estaticas({ index: leer('supabase', 'functions', 'admin-users', 'index.ts'), core: leer('supabase', 'functions', 'admin-users', 'core.mjs'), config: leer('supabase', 'config.toml') }, t, aserta);
  console.log(`\n${ok}/${ok + mal} PASS`);
  process.exit(mal ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
