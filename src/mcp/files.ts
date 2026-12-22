import { dirname } from 'node:path';
import { readFileSync, mkdirSync } from 'node:fs';
import { createRequire } from 'node:module';
const atomic = createRequire(import.meta.url)('write-file-atomic') as {
  sync: (path: string, value: string | Buffer, options: { mode: number }) => void
};
export function ecrireTexte(path: string, value: string | Buffer) {
  mkdirSync(dirname(path), {recursive:true});
  atomic.sync(path, value, {mode:0o600});
}
export function ecrireJson(path: string, data: unknown) {
  ecrireTexte(path, JSON.stringify(data, null, 2) + '\n');
}
export function lireJson(path: string, fallback?: unknown): any {
  try {
    return JSON.parse(readFileSync(path, 'utf8').replace(/^\uFEFF/, ''));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return fallback;
    throw error;
  }
}
