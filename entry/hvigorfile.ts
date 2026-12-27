// @ts-nocheck – Template file, only used when copied into a project directory
import { hvigor } from '@ohos/hvigor';
import { hapTasks } from '@ohos/hvigor-ohos-plugin';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

// An exported source tree remains buildable without Git. Avoid reporting a
// parent directory's revision when the source is unpacked inside another repo.
function appRevision(): string {
  const root = join(__dirname, '..');
  if (!existsSync(join(root, '.git'))) return '';
  try {
    const git = (...args: string[]) => execFileSync('git', args,
      { cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 4000 }).trim();
    const hash = git('rev-parse', '--verify', 'HEAD');
    if (!/^[a-f0-9]{40}$/.test(hash)) return '';
    return hash + (git('status', '--porcelain', '--', 'AppScope', 'entry/src', 'native/go') ? '-dirty' : '');
  } catch {
    return '';
  }
}

const stamp = join(__dirname, 'src/main/resources/base/element/hdy_build_revision.json');
// Explicit channels let internal test builds use the same delivery policy
// before AppGallery signs them. Release mode alone is still a local build.
const distribution = hvigor.getParameter().getExtParam('hdyDistribution') ?? 'auto';
if (!['auto', 'apptest', 'appgallery'].includes(distribution)) {
  throw new Error('hdyDistribution must be auto, apptest or appgallery');
}
const json = JSON.stringify({ string: [
  { name: 'hdy_build_revision', value: appRevision() || 'unknown' },
  { name: 'hdy_distribution', value: distribution }
] });
if (!existsSync(stamp) || readFileSync(stamp, 'utf8') !== json) writeFileSync(stamp, json);

export default {
  system: hapTasks /* Built-in plugin of Hvigor. It cannot be modified. */,
  plugins: [] /* Custom plugin to extend the functionality of Hvigor. */,
};
