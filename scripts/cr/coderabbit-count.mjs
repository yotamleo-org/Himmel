#!/usr/bin/env node
import { fileURLToPath } from 'node:url';

process.argv[1] = fileURLToPath(new URL('../handover/coderabbit-count.mjs', import.meta.url));
await import('../handover/coderabbit-count.mjs');
