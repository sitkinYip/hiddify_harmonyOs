export const FREE_CATALOG = 'https://raw.githubusercontent.com/hiddify/hiddify-app/refs/heads/main/test.configs/free_configs';
const APP_LISTS = 'https://raw.githubusercontent.com/hiddify/Android-GFW-Apps/refs/heads/master/';
const RELEASES = 'https://api.github.com/repos/sitkinYip/hiddify_harmonyOs/releases?per_page=30';

// No userinfo, IP literals, query strings, fragments, escapes or relative paths.
// This preference is public and must never contain credentials.
export function githubMirror(value: string): string {
  const input = value.trim().replace(/\/+$/, '');
  if (input.length > 512 || !/^https:\/\/[a-z0-9.-]+(?::[1-9]\d{0,4})?(?:\/[a-z0-9_-][a-z0-9._~-]*)*$/i.test(input)) {
    return '';
  }
  const hostPort = input.slice(8).split('/')[0].toLowerCase().split(':');
  const host = hostPort[0];
  if (host.length > 253 || Number(hostPort[1] ?? '443') > 65535 || !/\.[a-z]{2,63}$/.test(host) ||
    /\.(?:local|localhost|internal|invalid|arpa|lan|home|onion)$/.test(host) ||
    host.split('.').some((part: string): boolean => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(part))) {
    return '';
  }
  return 'https://' + input.slice(8);
}

// Only the literal public resources below are eligible, even if an unrelated
// subscription also lives on GitHub. Callers always disable HTTP redirects.
export function publicUrls(url: string, proxy: string = ''): string[] {
  const result: string[] = [url];
  if (url === FREE_CATALOG) {
    result.push('https://cdn.jsdelivr.net/gh/hiddify/hiddify-app@main/test.configs/free_configs');
  } else if (url.startsWith(APP_LISTS) &&
    /^(proxy|direct)_(cn|ir|ru|af|id|tr|br)$/.test(url.slice(APP_LISTS.length))) {
    result.push('https://cdn.jsdelivr.net/gh/hiddify/Android-GFW-Apps@master/' + url.slice(APP_LISTS.length));
  } else if (url !== RELEASES) {
    return [];
  }
  const mirror = githubMirror(proxy);
  if (mirror) {
    result.push(mirror + '/' + url);
  }
  return result;
}
