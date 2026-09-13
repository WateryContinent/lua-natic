import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(process.argv[2] || here);
execFileSync(process.execPath, [path.join(here, 'setup-ios.mjs'), root], { stdio: 'inherit' });
execFileSync(process.execPath, [path.join(here, 'setup-macos.mjs'), root], { stdio: 'inherit' });
