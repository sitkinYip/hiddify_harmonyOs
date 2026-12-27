import { APP_REGIONS, AppLists, AppSelection, AppSettings, copyAppLists, copySettings, currentApps,
  validAppLists, validateApps } from './SettingsStore';

export const REGION_LABELS: string[] = ['中国', '伊朗', '俄罗斯', '阿富汗', '印度尼西亚', '土耳其', '巴西', '其他'];
export const LIST_LIMIT: number = 2 * 1024 * 1024;
const DAY_MS: number = 86400000;
const INVALID_LIST: string = '请使用 Hiddify 导出的分应用名单';
const LOCAL_CN: string[] = [
  'com.alibaba.wireless_hmos', 'com.alipay.mobile.client', 'com.amap.hmapp', 'com.baidu.baiduapp',
  'com.baidu.hmmap', 'com.baidu.netdisk.hmos', 'com.bankabc.openharmonyapp.release', 'com.boc.bocsoft.mbs.personal',
  'com.ccb.mobilebank.hm', 'com.chinarailway.ticketingHM', 'com.ctrip.harmonynext', 'com.dewu.hos',
  'com.dingtalk.hmos', 'com.dragon.read.next', 'com.icbc.harmonyclient', 'com.jd.hm.mall',
  'com.kuaishou.hmapp', 'com.kugou.hmmusic', 'com.larus.nova.hm', 'com.lemon.hm.lv', 'com.phoenix.read.next',
  'com.qiyi.video.hmy', 'com.qunar.hos', 'com.sankuai.dianping', 'com.sankuai.hmeituan', 'com.sdu.didi.hmos.psnger',
  'com.sina.weibo.stage', 'com.ss.hm.article.news', 'com.ss.hm.article.video', 'com.ss.hm.ugc.aweme',
  'com.taobao.idlefish4ohos', 'com.taobao.taobao4hmos', 'com.tencent.hm.qqmusic', 'com.tencent.meeting.app',
  'com.tencent.mqq', 'com.tencent.qqmail.hmos', 'com.tencent.videohm', 'com.tencent.wechat',
  'com.vip.hosapp', 'com.ximalaya.ting.xmharmony', 'com.xingin.xhs_hos', 'com.xunmeng.pinduoduo.hos',
  'com.youku.next', 'yylx.danmaku.bili'
];

interface Backup {
  include: AppSelection;
  exclude: AppSelection;
}

export function appList(lists: AppLists): AppSelection {
  return lists.mode === 'exclude' ? lists.exclude : lists.include;
}

export function appLists(config: AppSettings): AppLists {
  if (config.appLists) {
    return copyAppLists(config.appLists);
  }
  // Earlier releases retained one array when disabled, without its mode.
  // Adopt it on the first explicit mode pick and never infer a bypass.
  const state: AppLists = {
    include: { selected: [], deselected: [] }, exclude: { selected: [], deselected: [] },
    mode: config.appMode === 'exclude' || config.apps.length > 255 ? 'exclude' : 'include',
    region: 'cn', source: '', recommended: [], updatedAt: 0
  };
  appList(state).selected = config.apps.slice();
  return state;
}

export function applyAppLists(config: AppSettings, lists: AppLists, enabled: boolean): AppSettings {
  const next = copySettings(config);
  next.appLists = copyAppLists(lists);
  next.appMode = enabled ? lists.mode : 'all';
  next.apps = enabled ? currentApps(lists) : [];
  return next;
}

export function resetSuggestions(lists: AppLists): AppLists {
  const next = copyAppLists(lists);
  next.source = '';
  next.recommended = [];
  next.updatedAt = 0;
  return next;
}

export function pickMode(lists: AppLists, mode: string): AppLists {
  if (mode === 'all' || mode === lists.mode) {
    return lists;
  }
  const next = resetSuggestions(lists);
  next.mode = mode;
  return next;
}

export function clearAppList(lists: AppLists): AppLists {
  const next = resetSuggestions(lists);
  appList(next).selected = [];
  appList(next).deselected = [];
  return next;
}

export function addApps(lists: AppLists, ids: string[]): AppLists {
  const next = copyAppLists(lists);
  const list = appList(next);
  list.selected = Array.from(new Set<string>(list.selected.concat(ids)));
  const added = new Set<string>(ids);
  list.deselected = list.deselected.filter((item: string): boolean => !added.has(item));
  return next;
}

// v6.2.1 uses three states for a recommended app: automatic, removed,
// explicitly selected. Turning off recommendations keeps both overrides.
export function toggleApp(lists: AppLists, id: string): AppLists {
  const next = copyAppLists(lists);
  const list = appList(next);
  if (list.selected.includes(id)) {
    list.selected = list.selected.filter((item: string): boolean => item !== id);
  } else if (list.deselected.includes(id) || !next.recommended.includes(id)) {
    return addApps(next, [id]);
  } else {
    list.deselected.push(id);
  }
  return next;
}

export function restoreRemoved(lists: AppLists): AppLists {
  const next = copyAppLists(lists);
  appList(next).deselected = [];
  return next;
}

export function appListIssue(lists: AppLists, self: string): string {
  const active = currentApps(lists);
  const issue = active.length ? validateApps(lists.mode, active, self) : '';
  return issue || (validAppLists(lists, self) ? '' : '请检查应用包名和各名单数量');
}

function readMode(value: AppSelection): AppSelection {
  if (!value || typeof value !== 'object' || Array.isArray(value) ||
    (value.selected === undefined && value.deselected === undefined)) {
    throw new Error(INVALID_LIST);
  }
  return {
    selected: value.selected === undefined ? [] : value.selected,
    deselected: value.deselected === undefined ? [] : value.deselected
  };
}

export function importAppLists(lists: AppLists, input: string, self: string): AppLists {
  let next = copyAppLists(lists);
  try {
    if (!input || input.length > LIST_LIMIT) {
      throw new Error(INVALID_LIST);
    }
    // Android's file picker writes jsonEncode(exportedJson); clipboard
    // transfers contain the object itself. Accept both, never arbitrary text.
    const text = input.trim();
    const raw: string = text.startsWith('"') ? JSON.parse(text) as string : text;
    const backup = JSON.parse(raw) as Backup;
    if (!backup || (!backup.include && !backup.exclude)) {
      throw new Error(INVALID_LIST);
    }
    next.include = backup.include === undefined ? { selected: [], deselected: [] } : readMode(backup.include);
    next.exclude = backup.exclude === undefined ? { selected: [], deselected: [] } : readMode(backup.exclude);
    if (!validAppLists(next, self)) {
      throw new Error(INVALID_LIST);
    }
  } catch {
    throw new Error(INVALID_LIST);
  }
  const issue = appListIssue(next, self);
  if (issue) {
    throw new Error(issue);
  }
  return next;
}

export function exportAppLists(lists: AppLists, file: boolean): string {
  const backup: Backup = { include: lists.include, exclude: lists.exclude };
  const text = JSON.stringify(backup, null, 2);
  return file ? JSON.stringify(text) : text;
}

export function regionFile(mode: string, region: string): string {
  if (!['include', 'exclude'].includes(mode) || !APP_REGIONS.includes(region) || region === 'other') {
    throw new Error('请选择有推荐名单的地区');
  }
  return (mode === 'include' ? 'proxy_' : 'direct_') + region;
}

export function recommendedApps(input: string, installed: string[]): string[] {
  if (input.length > LIST_LIMIT) {
    throw new Error('地区名单过大');
  }
  const exact = new Set<string>();
  const prefixes = new Set<string>();
  for (const row of input.split('\n')) {
    const item = row.trim();
    if (!item || item.startsWith('#')) {
      continue;
    }
    if (item.endsWith('.*') && /^[A-Za-z][\w]*(?:\.[\w]+)*\.\*$/.test(item)) {
      prefixes.add(item.substring(0, item.length - 2));
    } else if (/^[A-Za-z][\w]*(?:\.[\w]+)+$/.test(item)) {
      exact.add(item);
    }
  }
  if (!exact.size && !prefixes.size) {
    throw new Error(input.trim() ? '地区名单格式无效' : '此地区暂无该模式的推荐名单');
  }
  return installed.filter((id: string): boolean => {
    if (exact.has(id)) {
      return true;
    }
    for (let dot = id.indexOf('.'); dot > 0; dot = id.indexOf('.', dot + 1)) {
      if (prefixes.has(id.substring(0, dot))) {
        return true;
      }
    }
    return false;
  });
}

export function applySuggestions(lists: AppLists, source: string, installed: string[], text: string,
  self: string, now: number): AppLists {
  if (!installed.length) {
    throw new Error('请先导入本机应用清单');
  }
  const next = copyAppLists(lists);
  next.recommended = source === 'local' ? installed.filter((id: string): boolean => LOCAL_CN.includes(id)) :
    recommendedApps(text, installed);
  next.updatedAt = now;
  next.source = source;
  const issue = appListIssue(next, self);
  if (issue) {
    throw new Error(issue);
  }
  return next;
}

export function suggestionsDue(config: AppSettings, now: number): boolean {
  const lists = config.appLists;
  return !!lists && config.appMode === lists.mode && lists.source !== '' &&
    (now < lists.updatedAt || now - lists.updatedAt >= DAY_MS);
}
