import { realpathSync, cpSync, mkdtempSync, writeFileSync, rmSync, readdirSync } from 'node:fs';

import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
const base = realpathSync.native(mkdtempSync(join(process.cwd(), 'build/test-')));
const settings = join(base,'reglages.json');
try {
 writeFileSync(settings,JSON.stringify({musescore:join(base,'MuseScore4.exe'),lecture:[base],travail:base,instruments:'',audiveris:'',delai:360000}));
 for(const d of ['mcp','service','shared'])cpSync(join('build',d),join(base,'build',d),{recursive:true});
 cpSync('tests',join(base,'tests'),{recursive:true});
 cpSync('examples',join(base,'examples'),{recursive:true});
 const cases = readdirSync('tests').filter(f=>f.endsWith('.test.mjs')).map(f=>join('tests',f));
 if(!cases.length) throw Error('Aucun test');
 const result=spawnSync(process.execPath,['--test',...cases],{cwd:base,env:{...process.env,TEMP:base,TMP:base},stdio:'inherit'});
 process.exitCode = result.status ?? 1;
} finally {rmSync(base,{recursive:true,force:true})}
