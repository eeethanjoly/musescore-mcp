import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join, resolve } from 'node:path';
import { createHash } from 'node:crypto';
const modules = fileURLToPath(new URL('../', import.meta.url));
const fingerprint = createHash('sha256');
for (const d of ['mcp', 'service', 'shared'])
  for (const filename of fs
    .readdirSync(join(modules, d))
    .filter((n) => n.endsWith('.js'))
    .sort())
    fingerprint.update(d + '/' + filename).update(fs.readFileSync(join(modules, d, filename)));
export const revision = '1.2.0+' + fingerprint.digest('hex').slice(0, 12);
if (process.argv[2] === '--inscrire' && resolve(process.argv[1]) === fileURLToPath(import.meta.url))
  fs.writeFileSync(join(modules, 'revision.json'), JSON.stringify({ revision }) + '\n');
