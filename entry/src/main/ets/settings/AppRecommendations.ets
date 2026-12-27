import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { http } from '@kit.NetworkKit';
import { publicUrls } from '../profiles/PublicGithub';
import { AppCatalog, AppEntry, CatalogStore } from './AppCatalog';
import { AppLists, AppSettings, currentApps } from './SettingsStore';
import { applyAppLists, applySuggestions, LIST_LIMIT, regionFile, suggestionsDue } from './AppRouting';

const ORIGIN: string = 'https://raw.githubusercontent.com/hiddify/Android-GFW-Apps/refs/heads/master/';
const NO_LIST: string = '此地区暂无该模式的推荐名单';

// Only a fixed mode/region filename ever crosses the network. Match the
// downloaded patterns against the local catalog, never the other way round.
async function loadText(url: string): Promise<string | undefined> {
  let request: http.HttpRequest | undefined;
  let result: http.HttpResponse;
  try {
    request = http.createHttp();
    result = await request.request(url, {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false, maxLimit: LIST_LIMIT, maxRedirects: 0, connectTimeout: 5500, readTimeout: 9500
    });
  } catch {
    return undefined;
  } finally {
    try {
      request?.destroy();
    } catch {
      // The request has already ended.
    }
  }
  if (result.responseCode === 404) {
    throw new Error(NO_LIST);
  }
  if (result.responseCode !== 200 || !(result.result instanceof ArrayBuffer)) {
    return undefined;
  }
  if (result.result.byteLength > LIST_LIMIT) {
    throw new Error('地区名单过大');
  }
  const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(result.result)).trim();
  if (!text) {
    throw new Error(NO_LIST);
  }
  return text.startsWith('<') ? undefined : text;
}

export async function refreshSuggestions(lists: AppLists, source: string, apps: AppEntry[], self: string,
  current: () => boolean): Promise<AppLists | undefined> {
  if (!apps.length) {
    throw new Error('请先导入本机应用清单');
  }
  let text = '';
  if (source === 'hiddify') {
    const file = regionFile(lists.mode, lists.region);
    for (const url of publicUrls(ORIGIN + file, AppStorage.get<string>('hdyGithubMirror') ?? '')) {
      if (!current()) {
        return undefined;
      }
      text = await loadText(url) ?? '';
      if (text) {
        break;
      }
    }
    if (!text) {
      throw new Error('无法下载地区名单，请检查网络后重试');
    }
  }
  if (!current()) {
    return undefined;
  }
  return applySuggestions(lists, source, apps.map((app: AppEntry): string => app.bundleName), text, self, Date.now());
}

// Do not open the catalog or fetch a list when disabled. Leave application
// scope unchanged if the list disappears or the catalog has no matching apps.
export async function scheduledAppLists(context: common.UIAbilityContext, config: AppSettings,
  current: () => boolean): Promise<AppSettings | undefined> {
  const lists = config.appLists;
  if (!lists || !suggestionsDue(config, Date.now()) || !current()) {
    return undefined;
  }
  const store = new CatalogStore(context);
  let catalog: AppCatalog;
  try {
    catalog = await store.load();
  } finally {
    await store.close();
  }
  if (!current()) {
    return undefined;
  }
  const next = await refreshSuggestions(lists, lists.source, catalog.apps, context.applicationInfo.name, current);
  if (!next || !current()) {
    return undefined;
  }
  if (!currentApps(next).length) {
    throw new Error('未匹配到应用，已保留原名单');
  }
  return applyAppLists(config, next, true);
}
