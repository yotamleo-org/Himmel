#!/usr/bin/env node
// A dependency-free JSON Schema (2020-12, and draft-07's definitions) subset validator for the committed schemas; an unsupported keyword is an error.
// Keywords: $ref (#/$defs/... or #/definitions/...), allOf, default (ignored), type, enum, const, pattern, minimum, minLength, items, minItems, uniqueItems, required, properties, additionalProperties, propertyNames.
// CLI: testlib-schema-lite.mjs <schema.json> <doc.json>... prints one line per error and exits 1 on any.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const KNOWN = new Set(['$schema', '$id', '$defs', 'definitions', '$ref', 'allOf', 'default', 'title', 'description', 'type', 'enum', 'const', 'pattern', 'minimum', 'minLength',
  'items', 'minItems', 'uniqueItems', 'required', 'properties', 'additionalProperties', 'propertyNames']);

function typeOf(v) {
  if (v === null) return 'null';
  if (Array.isArray(v)) return 'array';
  if (Number.isInteger(v)) return 'integer';
  return typeof v;
}

export function validate(schema, doc) {
  const errors = [];
  const walk = (s, v, at) => {
    for (const k of Object.keys(s)) if (!KNOWN.has(k)) throw new Error(`testlib-schema-lite: unsupported keyword ${k} at ${at}`);
    if (s.$ref) {
      const [, key, name] = /^#\/(\$defs|definitions)\/(.+)$/.exec(s.$ref) ?? [];
      if (!key || !Object.hasOwn(schema[key] ?? {}, name)) throw new Error(`testlib-schema-lite: unresolved ${s.$ref}`);
      walk(schema[key][name], v, at);
    }
    for (const part of s.allOf ?? []) walk(part, v, at);
    const t = typeOf(v);
    if (s.type) {
      const types = [].concat(s.type);
      if (!types.includes(t) && !(t === 'integer' && types.includes('number'))) { errors.push(`${at}: type ${t}, want ${types.join('|')}`); return; }
    }
    if (s.enum && !s.enum.some((e) => JSON.stringify(e) === JSON.stringify(v))) errors.push(`${at}: ${JSON.stringify(v)} not in enum`);
    if ('const' in s && JSON.stringify(s.const) !== JSON.stringify(v)) errors.push(`${at}: ${JSON.stringify(v)} != const ${JSON.stringify(s.const)}`);
    if (t === 'string') {
      if (s.pattern && !new RegExp(s.pattern, 'u').test(v)) errors.push(`${at}: ${JSON.stringify(v)} does not match ${s.pattern}`);
      if (s.minLength != null && v.length < s.minLength) errors.push(`${at}: shorter than ${s.minLength}`);
    }
    if ((t === 'integer' || t === 'number') && s.minimum != null && v < s.minimum) errors.push(`${at}: ${v} < ${s.minimum}`);
    if (t === 'array') {
      if (s.minItems != null && v.length < s.minItems) errors.push(`${at}: fewer than ${s.minItems} items`);
      if (s.uniqueItems && new Set(v.map((x) => JSON.stringify(x))).size !== v.length) errors.push(`${at}: items not unique`);
      if (s.items) v.forEach((x, i) => walk(s.items, x, `${at}[${i}]`));
    }
    if (t === 'object') {
      for (const r of s.required ?? []) if (!Object.hasOwn(v, r)) errors.push(`${at}: missing ${r}`);
      for (const [k, x] of Object.entries(v)) {
        if (s.propertyNames) walk(s.propertyNames, k, `${at} key ${JSON.stringify(k)}`);
        if (Object.hasOwn(s.properties ?? {}, k)) walk(s.properties[k], x, `${at}.${k}`);
        else if (s.additionalProperties === false) errors.push(`${at}: unknown key ${k}`);
        else if (typeof s.additionalProperties === 'object') walk(s.additionalProperties, x, `${at}.${k}`);
      }
    }
  };
  walk(schema, doc, '$');
  return errors;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const [schemaPath, ...docs] = process.argv.slice(2);
  if (!schemaPath || docs.length === 0) {
    process.stderr.write('usage: testlib-schema-lite.mjs <schema.json> <doc.json>...\n');
    process.exit(64);
  }
  const schema = JSON.parse(readFileSync(schemaPath, 'utf8'));
  let bad = 0;
  for (const d of docs) {
    for (const e of validate(schema, JSON.parse(readFileSync(d, 'utf8')))) { process.stdout.write(`${d}: ${e}\n`); bad += 1; }
  }
  process.exit(bad ? 1 : 0);
}
