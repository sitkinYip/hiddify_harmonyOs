import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { relationalStore } from '@kit.ArkData';
import core from 'libhiddify.so';
import { AppSettings, chainProvider, databaseName, effectiveSettings, loadSettings, RuleSet } from '../settings/SettingsStore';
import { ensureRules } from '../settings/RuleFiles';
import { providerRuntime, ProviderRuntime } from '../settings/ProviderOptions';
import { ruleVersions, RuleVersions } from '../settings/BuiltinRules';
import { checkSize, mayBeHttpProxy, profileSource, protectedContent, readSubscription, Subscription,
  SubscriptionJob, unwrapImport, Usage } from './Subscription';
import { failureStart, isStale, MAX_INTERVAL_HOURS } from './ProfileSchedule';
import { filterChoices, FilterOptions, nativeBody, normalizedFilter, ProfileFilter } from './ProfileFilter';
import { NodeOmissions, nodeOmissions, parseFailure, ProfileAccess, ProfileAccessError, profileFailure } from './ProfileReport';
import { chosenMember, DEFAULT_KEEP, KeepKinds, keepMatches, KeepRuntime, KeepTop, keepOverride, keepSettings } from './KeepTop';
import { nodeRegion } from '../components/NodeRegion';
import { acceptedHints, applyProfileHints, ProfileHints, ProfileRuntime, storedProfileHints } from './ProfileOverrides';
import { protectCommand, receiveShare, SharedText } from './ProfileProtection';

export const AUTO_NODE = '#hdy-auto#';

const READ_CHAIN = '无法读取链式代理配置';
const STALE_CHAIN = '链式代理节点已失效，请重新选择';
const INVALID_CHAIN = '请检查链式代理类型和地区设置';
const CONSENT_REQUIRED = '请在链式代理设置中确认服务商授权';
export const CHAIN_ERRORS: string[] = [READ_CHAIN, STALE_CHAIN, INVALID_CHAIN, CONSENT_REQUIRED];

export interface Measurements {
  delays: number[];
  downloads: number[];
  uploads: number[];
}

interface CachedMeasurements {
  key: string;
  values: Measurements;
}

// Keep presentation-only preferences out of the route identity. Never persist
// node names, test URLs or routing rules alongside numeric measurements.
const PROBE_FIELDS: string[] = [
  'chainGroup',
  'dnsStrategy', 'directDnsStrategy', 'fakeDns', 'ipv6Mode', 'resolveDestination', 'dnsFallback', 'cnRevision', 'adsRevision',
  'chainMode', 'chainConsent', 'psiphonRegion', 'directDns', 'cnDirect', 'splitDns', 'blockAds',
  'routeRegion',
  'chainStatus', 'chainProfileId', 'chainNode', 'dns', 'ipv6', 'mtu', 'bypassLan', 'appMode', 'apps', 'final',
  'certificateStore', 'tunImplementation', 'strictRoute', 'tunExcludeRanges',
  'tlsFragment', 'tlsFragmentPackets', 'tlsFragmentSize', 'tlsFragmentSleep', 'tlsMixedSniCase',
  'tlsPadding', 'tlsPaddingSize', 'testUrl', 'timeoutMs', 'intervalSec', 'toleranceMs', 'concurrency',
  'autoMode', 'balancerStrategy', 'autoRegions', 'preferSameRegion', 'transferCheck', 'uploadBytes', 'downloadBytes', 'blockQuic'
];

export function bestNode(delays: number[]): number {
  let best = -1;
  for (let i = 0; i < delays.length; ++i) {
    if (delays[i] > 0 && (best < 0 || delays[i] < delays[best])) {
      best = i;
    }
  }
  return best;
}

export function noMeasurements(): Measurements {
  return { delays: [], downloads: [], uploads: [] };
}

export interface VpnProfile extends Usage {
  serverless?: boolean;
  hints?: ProfileHints;
  hasVpnLogin?: boolean;
  needsLogin?: boolean;
  keepTop?: KeepTop;
  keepHeader?: number;
  filter?: ProfileFilter;
  omissions?: NodeOmissions;
  id: string;
  name: string;
  nodes: string[];
  selected: string;
  updatedAt: number;
  remote: boolean;
  pinned?: boolean;
  intervalHours?: number;
  serverHours?: number;
  failedSince?: number;
  lastAttempt?: number;
  lastFailure?: string;
  hasAuth?: boolean;
  protectedConfig?: boolean;
  // Returned only by writes. Not carried across sessions in the database.
  contentChanged?: boolean;
  downloadNotice?: string;
}

export interface ProfileDetail {
  source: string;
  content: string;
}

export interface ProfileAuth {
  username: string;
  password: string;
}

export function authError(auth: ProfileAuth, source: string): string {
  if (!auth.username && !auth.password) {
    return '';
  }
  try {
    if (!/^https:\/\//i.test(profileSource(source))) {
      return '用户名和密码仅适用于 HTTPS 订阅';
    }
  } catch {
    return '请检查订阅链接';
  }
  if (!auth.username.trim() || auth.username.length > 256 || /[:\x00-\x1f\x7f]/.test(auth.username)) {
    return '请填写用户名，最多 256 字，不能包含冒号或控制字符';
  }
  if (auth.password.length > 1024 || /[\x00-\x1f\x7f]/.test(auth.password)) {
    return '密码最多 1024 字，不能包含控制字符';
  }
  return '';
}

function authHeader(source: string, auth?: ProfileAuth): string {
  if (!auth) {
    return '';
  }
  const detail = authError(auth, source);
  if (detail) {
    throw new Error(detail);
  }
  if (!auth.username) {
    return '';
  }
  const bytes = util.TextEncoder.create('utf-8').encodeInto(auth.username + ':' + auth.password);
  return 'Basic ' + new util.Base64Helper().encodeToStringSync(bytes);
}

// Extend the existing encrypted JSON field. Legacy rows still hold just Usage.
// Keep credentials out of VpnProfile, sharing, validation errors and URLs.
interface StoredUsage extends Usage {
  serverless?: boolean;
  hints?: ProfileHints;
  hasVpnLogin?: boolean;
  needsLogin?: boolean;
  vpnLogins?: VpnLogin[];
  keepTop?: KeepTop;
  keepHeader?: number;
  filter?: ProfileFilter;
  omissions?: NodeOmissions;
  pinned?: boolean;
  intervalHours?: number;
  serverHours?: number;
  failedSince?: number;
  lastAttempt?: number;
  lastFailure?: string;
  authorization?: string;
  protectedConfig?: boolean;
}

interface StoredProfile extends ProfileDetail {
  vpnLogins?: VpnLogin[];
  profile: VpnProfile;
  rawUsage: string;
  authorization: string;
}

export interface VpnHint {
  key: string;
  profile?: string;
  revision: string;
  name: string;
  protocol: string;
  missing?: boolean;
  fingerprint?: string;
  changed?: boolean;
}

interface VpnLogin {
  key: string;
  revision: string;
  username: string;
  password: string;
  fingerprint: string;
}

export interface LoginPrompt extends VpnHint {
  id: string;
  version: number;
}

function vpnBody(body: string, usage: StoredUsage): string {
  const raw = nativeBody(body, normalizedFilter(usage.filter));
  if (!usage.vpnLogins?.length) {
    return raw;
  }
  const framed = '#!hdy-local-vpn-v1 ' + JSON.stringify(usage.vpnLogins) + '\n' + raw;
  checkSize(framed);
  return framed;
}

function retainLogins(profile: VpnProfile, parsed: ParsedNodes, saved?: StoredProfile): VpnLogin[] | undefined {
  const hints = parsed.vpn ?? [];
  profile.hasVpnLogin = !!hints.length || undefined;
  const logins = saved?.vpnLogins?.filter((item: VpnLogin) => hints.some((hint: VpnHint) =>
    hint.key === item.key && hint.revision === item.revision));
  profile.needsLogin = hints.some((hint: VpnHint) => !!hint.missing &&
    !logins?.some((item: VpnLogin) => item.key === hint.key && !!item.username)) || undefined;
  return logins?.length ? logins : undefined;
}

function storedUsage(profile: VpnProfile, authorization: string, logins?: VpnLogin[]): string {
  const data: StoredUsage = {
    serverless: profile.serverless,
    hints: profile.hints,
    hasVpnLogin: profile.hasVpnLogin, needsLogin: profile.needsLogin, vpnLogins: logins,
    upload: profile.upload, download: profile.download, total: profile.total, expire: profile.expire,
    unlimited: profile.unlimited,
    pinned: profile.pinned, intervalHours: profile.intervalHours, serverHours: profile.serverHours,
    failedSince: profile.failedSince, lastAttempt: profile.lastAttempt, lastFailure: profile.lastFailure,
    protectedConfig: profile.protectedConfig, authorization: authorization, filter: profile.filter,
    omissions: profile.omissions, keepTop: profile.keepTop, keepHeader: profile.keepHeader
  };
  return JSON.stringify(data);
}

function selectedNode(parsed: ParsedNodes, previous: string, keep?: KeepTop): string {
  if (previous === AUTO_NODE) {
    return previous;
  }
  if (keep) {
    return chosenMember(parsed.nodes, parsed, keep, previous);
  }
  return parsed.nodes.includes(previous) ? previous : parsed.nodes[0];
}

export interface SessionProfile {
  serverless?: boolean;
  chainCount?: number;
  chainRevision?: number;
  updatedAt?: number;
  hints?: ProfileHints;
  hasVpnLogin?: boolean;
  keepTop?: KeepRuntime;
  protectedConfig?: boolean;
  id: string;
  content: string;
  selected: string;
  nodes: string[];
  bestIndex: number;
  bestKey?: string;
}

export interface NodeCatalog {
  types: string[];
  warnings: string[];
}

interface ParseSummary extends NodeOmissions {
  warnings?: string[];
  vpn?: VpnHint[];
  code: number;
  locked?: boolean;
  nodes?: string[];
  types?: string[];
  transports?: string[];
  security?: string[];
}

interface ParsedNodes extends KeepKinds {
  warnings: string[];
  vpn?: VpnHint[];
  nodes: string[];
  omissions?: NodeOmissions;
}

interface RegionSnapshot {
  code: number;
  active: number;
  observed?: string[];
}

interface RuntimeOptions extends AppSettings {
  resumeRegion?: boolean;
  serverless?: boolean;
  provider?: ProviderRuntime;
  chainKeepTop?: KeepRuntime;
  keepTop?: KeepRuntime;
  cnRevision?: string;
  adsRevision?: string;
  libraryRevisions?: Record<string, string>;
  mainProfileId?: string;
  chainContent?: string;
}

function runtimeOptions(config: AppSettings, refs: RuleVersions): RuntimeOptions {
  // Both callers pass a fresh, private effectiveSettings copy.
  const options = config as RuntimeOptions;
  options.intervalCustom = undefined;
  options.cnRevision = refs.cnRevision;
  options.adsRevision = refs.adsRevision;
  options.libraryRevisions = refs.libraryRevisions;
  options.ruleSets = config.ruleSets?.map((rule: RuleSet): RuleSet => {
    return { enabled: rule.enabled, outbound: rule.outbound, file: rule.file };
  }) ?? [];
  prepareChain(options);
  if (options.providerHops) {
    options.provider = providerRuntime(options.providerHops, options.chainStatus ?? 'off', options.chainMode ?? 'profile');
    options.providerHops = undefined;
  }
  return options;
}

// Normalize only a private copy. Switching providers must never send a stale
// subscription or reuse a grant for another service.
function prepareChain(options: RuntimeOptions): void {
  options.chainContent = undefined;
  options.chainKeepTop = undefined;
  options.mainProfileId = undefined;
  options.chainMode = options.chainMode ?? 'profile';
  if (options.chainStatus === undefined || options.chainStatus === 'off') {
    options.chainGroup = undefined;
    options.chainStatus = 'off';
    options.chainMode = 'profile';
    options.chainConsent = '';
    options.chainProfileId = '';
    options.chainNode = '';
    options.psiphonRegion = '';
    return;
  }
  if (options.chainStatus !== 'unblocker' && options.chainStatus !== 'extra_security') {
    throw new Error(INVALID_CHAIN);
  }
  if (options.chainMode === 'profile') {
    options.chainConsent = '';
    options.psiphonRegion = '';
    return;
  }
  const provider = chainProvider(options.chainMode);
  options.chainGroup = undefined;
  const region = options.psiphonRegion ?? '';
  if (!provider || typeof region !== 'string' || (region !== '' && !/^[A-Z]{2}$/.test(region))) {
    throw new Error(INVALID_CHAIN);
  }
  if (options.chainConsent !== provider) {
    throw new Error(CONSENT_REQUIRED);
  }
  options.chainProfileId = '';
  options.chainNode = '';
  options.psiphonRegion = provider === 'psiphon' ? region : '';
}

const ORDER = ' ORDER BY chosen DESC, rowid DESC';
const FIELDS = 'id, label, nodes, selected, updated, remote, usage';
const SCHEMA = 'CREATE TABLE IF NOT EXISTS profiles (' +
  'id TEXT PRIMARY KEY, label TEXT NOT NULL, nodes TEXT NOT NULL, selected TEXT NOT NULL, ' +
  'updated INTEGER NOT NULL, remote INTEGER NOT NULL, usage TEXT NOT NULL, ' +
  'source TEXT NOT NULL, body TEXT NOT NULL, chosen INTEGER NOT NULL)';

// Each process opens its own handle. A profile, node list and selection change
// in one SQLite statement. Only a native operation needs the subscription body.
let opening: Promise<relationalStore.RdbStore> | undefined;

async function openStore(context: common.Context): Promise<relationalStore.RdbStore> {
  const options: relationalStore.StoreConfig = {
    name: await databaseName(context, 'profiles.db'),
    securityLevel: relationalStore.SecurityLevel.S3,
    encrypt: true
  };
  try {
    const store = await relationalStore.getRdbStore(context, options);
    await store.executeSql(SCHEMA);
    // Keep the original table compatible with profiles imported before
    // measurements were introduced. Results belong to one revision only.
    await store.executeSql('CREATE TABLE IF NOT EXISTS measurements (' +
      'profile TEXT PRIMARY KEY, revision INTEGER NOT NULL, tested INTEGER NOT NULL, data TEXT NOT NULL)');
    await store.executeSql('CREATE TABLE IF NOT EXISTS node_history (' +
      'profile TEXT NOT NULL, node TEXT NOT NULL, picked INTEGER NOT NULL, PRIMARY KEY(profile, node))');
    return store;
  } catch {
    throw new Error('配置库初始化失败');
  }
}

function summary(row: relationalStore.ResultSet): VpnProfile {
  try {
    const usage = JSON.parse(row.getString(6)) as StoredUsage;
    return {
      id: row.getString(0),
      name: row.getString(1),
      nodes: JSON.parse(row.getString(2)) as string[],
      selected: row.getString(3),
      updatedAt: row.getLong(4),
      remote: row.getLong(5) === 1,
      hints: storedProfileHints(usage.hints),
      pinned: usage.pinned ?? false, intervalHours: usage.intervalHours ?? -1, serverHours: usage.serverHours ?? 0,
      failedSince: usage.failedSince ?? 0, lastAttempt: usage.lastAttempt ?? 0, lastFailure: usage.lastFailure ?? '',
      hasAuth: !!usage.authorization, protectedConfig: usage.protectedConfig ?? false,
      hasVpnLogin: usage.hasVpnLogin, needsLogin: usage.needsLogin,
      keepHeader: usage.keepHeader, keepTop: usage.keepTop ? keepOverride(usage.keepTop, usage.keepHeader) : undefined,
      filter: normalizedFilter(usage.filter), omissions: nodeOmissions(usage.omissions),
      upload: usage.upload, download: usage.download, total: usage.total, expire: usage.expire,
      unlimited: usage.unlimited, serverless: usage.serverless
    };
  } catch {
    throw new Error('配置记录不完整');
  }
}

async function reveal(content: string, password: string): Promise<string> {
  if (!password) {
    throw new ProfileAccessError(ProfileAccess.Password);
  }
  let plain = '';
  try {
    const task: Promise<string> = core.unlock(content, password);
    plain = (await task).trim();
  } catch {
    throw new ProfileAccessError(ProfileAccess.WrongPassword);
  }
  if (!plain || protectedContent(plain)) {
    throw new ProfileAccessError(ProfileAccess.WrongPassword);
  }
  checkSize(plain);
  if (profileSource(plain) && !mayBeHttpProxy(plain)) {
    throw new Error('加密内容是订阅链接，请向服务商索取可直接导入的配置');
  }
  return plain;
}

async function readNodes(sub: Subscription, filter?: ProfileFilter, password?: string,
  context?: common.Context): Promise<ParsedNodes> {
  if (sub.source && context) {
    const result = await receiveShare(context, sub.content, password);
    if (result.kind === 'link') {
      throw new Error('订阅返回了另一个加密链接，请向服务商确认');
    }
    if (result.text) {
      checkSize(result.text);
      sub.content = result.text;
    }
  }
  try {
    return await parseSummary(nativeBody(sub.content, filter), !!filter);
  } catch (reason) {
    if (sub.proxyFailure) {
      throw new Error(sub.proxyFailure);
    }
    if (reason instanceof ProfileAccessError) {
      throw reason;
    }
    if (protectedContent(sub.content)) {
      throw new ProfileAccessError(ProfileAccess.Password);
    }
    throw new Error((reason as Error).message || '配置读取失败');
  }
}

async function parseSummary(content: string, filtered: boolean = false): Promise<ParsedNodes> {
  let result: ParseSummary;
  try {
    const task: Promise<string> = core.parse(content);
    result = JSON.parse(await task) as ParseSummary;
  } catch {
    throw new Error('配置读取失败，请检查格式和大小');
  }
  if (!result || !Number.isInteger(result.code)) {
    throw new Error('配置读取失败，请检查格式和大小');
  }
  if (result.locked) {
    throw new ProfileAccessError(ProfileAccess.Password);
  }
  if (result.code !== 0 || !Array.isArray(result.nodes) || !result.nodes.length ||
    result.nodes.some((node: string): boolean => typeof node !== 'string' || !node)) {
    throw new Error(parseFailure(result.code, result, filtered));
  }
  return { nodes: result.nodes, vpn: result.vpn, types: result.types ?? [], transports: result.transports ?? [],
    security: result.security ?? [], warnings: result.warnings ?? [], omissions: nodeOmissions(result) };
}

function checkRouteType(profile: VpnProfile, parsed: ParsedNodes): void {
  if (parsed.types.includes('direct') !== !!profile.serverless) {
    throw new Error('出站方式已改变，请单独导入新配置');
  }
}

export class ProfileStore {
  private context: common.Context;

  constructor(context: common.Context) {
    // The VPN core and rule picker both use the entry module's filesDir.
    // ApplicationContext.filesDir is a different sandbox directory.
    this.context = context;
  }

  private async database(): Promise<relationalStore.RdbStore> {
    try {
      if (!opening) {
        opening = openStore(this.context.getApplicationContext());
      }
      return await opening;
    } catch {
      opening = undefined;
      throw new Error('无法打开配置库，请解锁设备后重试');
    }
  }

  async list(): Promise<VpnProfile[]> {
    const store = await this.database();
    const profiles: VpnProfile[] = [];
    try {
      const rows = await store.queryByStep('SELECT ' + FIELDS + ' FROM profiles' + ORDER);
      try {
        while (rows.goToNextRow()) {
          profiles.push(summary(rows));
        }
      } finally {
        rows.close();
      }
      return profiles;
    } catch {
      throw new Error('读取配置列表失败');
    }
  }

  async active(): Promise<SessionProfile> {
    const store = await this.database();
    try {
      const rows = await store.queryByStep('SELECT id, body, selected, nodes, updated, usage FROM profiles' + ORDER + ' LIMIT 1');
      let active: SessionProfile | undefined = undefined;
      let revision = 0;
      try {
        if (rows.goToNextRow()) {
          const usage = JSON.parse(rows.getString(5)) as StoredUsage;
          active = { id: rows.getString(0), content: vpnBody(rows.getString(1), usage), selected: rows.getString(2),
            protectedConfig: usage.protectedConfig || protectedContent(rows.getString(1)),
            nodes: JSON.parse(rows.getString(3)) as string[], bestIndex: -1 };
          if (usage.hints) {
            active.hints = storedProfileHints(usage.hints);
          }
          if (usage.serverless === true) {
            active.serverless = true;
          }
          if (usage.hasVpnLogin) {
            active.hasVpnLogin = true;
          }
          if (usage.keepHeader !== undefined || usage.keepTop || active.nodes.length > DEFAULT_KEEP) {
            active.keepTop = keepSettings(usage.keepTop, usage.keepHeader);
          }
          revision = rows.getLong(4);
          active.updatedAt = revision;
        }
      } finally {
        rows.close();
      }
      if (active) {
        const key = await this.measurementKey();
        const delays = (await this.measurements(active.id, revision, key)).delays;
        active.bestIndex = bestNode(delays);
        if (active.keepTop && delays.length === active.nodes.length) {
          active.keepTop.delays = delays.map((ms: number): number => ms === -2 ? 0 : ms);
          active.bestKey = key;
        }
        if (active.bestIndex >= 0) {
          active.bestKey = key;
        }
        return active;
      }
    } catch {
      throw new Error('无法读取当前配置');
    }
    throw new Error('请先添加订阅');
  }

  // Resolve the additional hop only in the process starting a core. The
  // serialized value must never enter a Want, log, or the settings database.
  async nativeSettings(profile: SessionProfile, settings: AppSettings, resumeProfile: string = '',
    resumeIndex: number = -1, resumeRegion: string = ''): Promise<string> {
    const config = effectiveSettings(settings);
    if (profile.hints) {
      // A subscription can never claim credentials saved for a manually
      // configured service, even if its requested provider happens to match.
      if (config.chainStatus === 'off' && profile.hints.enabled.includes('chain')) {
        config.providerHops = undefined;
      }
      applyProfileHints(config as ProfileRuntime, profile.hints);
    }
    await ensureRules(this.context, config);
    const refs = await ruleVersions(this.context, config);
    const options = runtimeOptions(config, refs);
    if (profile.serverless && (options.killSwitch || options.chainStatus !== 'off')) {
      throw new Error('无服务器直连与断网保护或链式代理不兼容');
    }
    options.serverless = profile.serverless === true ? true : undefined;
    const keep: KeepRuntime = keepSettings(profile.keepTop, profile.keepTop?.count);
    // Recovery can prefer a nearby replacement even without an explicit
    // country filter. These are local label hints, never an IP lookup.
    keep.regions = profile.nodes.map((name: string): string => nodeRegion(name).toUpperCase());
    if ((options.bestIndex ?? -1) >= 0 || profile.keepTop?.delays) {
      if (!profile.bestKey || profile.bestKey !== await this.measurementKey(settings, refs)) {
        options.bestIndex = -1;
      } else {
        keep.delays = profile.keepTop?.delays;
      }
    }
    if (Number.isInteger(resumeIndex) && resumeIndex >= 0 && resumeIndex < profile.nodes.length) {
      if (options.preferSameRegion) {
        options.bestIndex = resumeIndex;
        options.resumeRegion = true;
      }
      if (options.chainStatus === 'off' && /^[A-Z]{2}$/.test(resumeRegion)) {
        keep.observed = profile.nodes.map((_name: string, i: number): string => i === resumeIndex ? resumeRegion : '');
      }
    }
    if ((options.preferSameRegion || options.autoRegions?.length) && profile.updatedAt !== undefined &&
      resumeProfile === profile.id + '/' + profile.updatedAt) {
      // A settings-only rebuild reuses this VPN. Carry the current exit
      // across that rebuild without a lookup, persistent state or IPC.
      const snapshot: Promise<string> = core.command('{"op":"regionSnapshot"}');
      const live = JSON.parse(await snapshot) as RegionSnapshot;
      if (live.code === 0 && live.observed?.length === profile.nodes.length) {
        // In a chain the observed exit can belong to the other provider.
        // Its address is not a stable attribute of the main subscription.
        if (options.chainStatus === 'off') {
          keep.observed = live.observed;
        }
        if (options.preferSameRegion && live.active >= 0 && live.active < profile.nodes.length) {
          options.bestIndex = live.active;
          options.resumeRegion = true;
        }
      }
    }
    options.keepTop = keep;
    if (profile.hasVpnLogin) {
      options.mainProfileId = profile.id;
    }
    if (options.ruleChoices) {
      options.ruleChoices = options.ruleChoices.filter(choice => choice.profile === profile.id);
    }
    if (options.chainMode !== 'profile') {
      return JSON.stringify(options);
    }
    if (options.chainStatus === 'off') {
      return JSON.stringify(options);
    }
    const extra = options.chainProfileId;
    const name = options.chainNode;
    if (extra && name && (name !== AUTO_NODE || options.chainGroup)) {
      options.mainProfileId = profile.id;
      if (extra === profile.id) {
        if (!options.chainGroup && profile.nodes.includes(name)) {
          return JSON.stringify(options);
        }
      } else {
        try {
          const db = await this.database();
          const rows = await db.queryByStep('SELECT body, nodes, usage, updated FROM profiles WHERE id=?', [extra]);
          try {
            if (rows.goToNextRow()) {
              const nodes = JSON.parse(rows.getString(1)) as string[];
              if (!nodes.length || (name !== AUTO_NODE && !nodes.includes(name))) {
                throw new Error(STALE_CHAIN);
              }
              const usage = JSON.parse(rows.getString(2)) as StoredUsage;
              if (usage.serverless) {
                throw new Error(STALE_CHAIN);
              }
              if (options.chainGroup) {
                profile.chainCount = nodes.length;
                profile.chainRevision = rows.getLong(3);
                const group = keepSettings(usage.keepTop, usage.keepHeader);
                if (group.countries.length) {
                  group.regions = nodes.map((tag: string): string => nodeRegion(tag).toUpperCase());
                }
                options.chainKeepTop = group;
              }
              if (usage.protectedConfig || protectedContent(rows.getString(0))) {
                profile.protectedConfig = true;
              }
              if (usage.hasVpnLogin) {
                profile.hasVpnLogin = true;
              }
              options.chainContent = vpnBody(rows.getString(0), usage);
              return JSON.stringify(options);
            }
          } finally {
            rows.close();
          }
        } catch (error) {
          if ((error as Error).message === STALE_CHAIN) {
            throw new Error(STALE_CHAIN);
          }
          throw new Error(READ_CHAIN);
        }
      }
    }
    throw new Error(STALE_CHAIN);
  }

  async nodeMetadata(profile: VpnProfile, index: number): Promise<string> {
    const saved = await this.stored(profile.id);
    if (saved.profile.updatedAt !== profile.updatedAt || index < 0 || !profile.nodes[index] ||
      saved.profile.nodes[index] !== profile.nodes[index]) {
      return '{"code":14}';
    }
    const task: Promise<string> = core.command(JSON.stringify({ op: 'metadata', index: index,
      content: nativeBody(saved.content, saved.profile.filter),
      hidden: !!saved.profile.protectedConfig || protectedContent(saved.content) }));
    return task;
  }

  async catalog(profile: VpnProfile): Promise<NodeCatalog> {
    const parsed = await this.checkedSummary(profile);
    return { types: parsed.types, warnings: parsed.warnings };
  }

  private async checkedSummary(profile: VpnProfile): Promise<ParsedNodes> {
    const saved = await this.stored(profile.id);
    const parsed = await parseSummary(nativeBody(saved.content, saved.profile.filter));
    if (saved.profile.updatedAt !== profile.updatedAt || parsed.nodes.length !== profile.nodes.length ||
      !parsed.nodes.every((name: string, i: number) => name === profile.nodes[i])) {
      throw new Error('配置已更新，请重新打开后编辑');
    }
    return parsed;
  }

  async keepKinds(profile: VpnProfile): Promise<KeepKinds> {
    const parsed = await this.checkedSummary(profile);
    return { types: parsed.types, transports: parsed.transports, security: parsed.security };
  }

  // The live engine reports this mask in status. Derive the static part for
  // an offline list as well, so a user cannot pick an unloaded outbound.
  async keepExcluded(profile: VpnProfile): Promise<number[]> {
    const value = profile.keepTop;
    if (!value) {
      return [];
    }
    const nodes = profile.nodes;
    const selected = new Set<string>(value.tags);
    const hand = selected.size > 0 && nodes.some((node: string): boolean => selected.has(node));
    if (!hand && !value.protocols.length && !value.security.length && !value.transports.length) {
      return [];
    }
    const kinds = hand ? undefined : await this.keepKinds(profile);
    const excluded: number[] = [];
    for (let i = 0; i < nodes.length; ++i) {
      if (kinds ? !keepMatches(kinds, value, i) : !selected.has(nodes[i])) {
        excluded.push(i);
      }
    }
    return excluded.length === nodes.length ? [] : excluded;
  }

  async measurementKey(settings?: AppSettings, refs?: RuleVersions): Promise<string> {
    try {
      const config = effectiveSettings(settings ?? await loadSettings(this.context));
      const options = runtimeOptions(config, refs ?? await ruleVersions(this.context, config));
      let revision = 0;
      if (options.chainStatus !== 'off' && options.chainMode === 'profile') {
        const db = await this.database();
        const rows = await db.queryByStep('SELECT updated FROM profiles WHERE id=?', [options.chainProfileId ?? '']);
        try {
          if (!rows.goToNextRow()) {
            return '';
          }
          revision = rows.getLong(0);
        } finally {
          rows.close();
        }
      }
      const payload = JSON.stringify(options, PROBE_FIELDS) + JSON.stringify(config.rules) +
        JSON.stringify(options.ruleSets) + JSON.stringify(options.ruleOrder) + JSON.stringify(options.libraryRevisions ?? {}) +
        JSON.stringify(options.ruleChoices) + (options.provider ? JSON.stringify(options.provider) : '') +
        String(config.systemDirect) + '#' + revision;
      return await core.digest(payload);
    } catch {
      // If the route cannot be identified, do not read or write a cache.
      return '';
    }
  }

  async measurements(id: string, updated: number, route?: string): Promise<Measurements> {
    try {
      const key = route ?? await this.measurementKey();
      if (!key) {
        return noMeasurements();
      }
      const store = await this.database();
      const rows = await store.queryByStep('SELECT data FROM measurements WHERE profile=? AND revision=? AND tested>?',
        [id, updated, Date.now() - 24 * 3600000]);
      try {
        if (rows.goToNextRow()) {
          const cached = JSON.parse(rows.getString(0)) as CachedMeasurements;
          const sample = cached.values;
          if (cached.key === key && sample && Array.isArray(sample.delays) &&
            Array.isArray(sample.downloads) && Array.isArray(sample.uploads)) {
            return sample;
          }
        }
      } finally {
        rows.close();
      }
    } catch {
      // An expired or damaged measurement cache must not prevent a connection.
    }
    return noMeasurements();
  }

  async remember(profile: VpnProfile, data: Measurements, route?: string): Promise<void> {
    const key = route ?? await this.measurementKey();
    if (!key) {
      return;
    }
    const cached: CachedMeasurements = { key: key, values: data };
    const store = await this.database();
    try {
      await store.executeSql('INSERT OR REPLACE INTO measurements (profile, revision, tested, data) ' +
        'SELECT id, updated, ?, ? FROM profiles WHERE id=? AND updated=?',
        [Date.now(), JSON.stringify(cached), profile.id, profile.updatedAt]);
    } catch {
      // Cache writes are best effort and must never prevent node selection.
    }
  }

  async clearSpeeds(profile: VpnProfile): Promise<void> {
    const store = await this.database();
    const args: relationalStore.ValueType[] = [profile.id, profile.updatedAt];
    try {
      const rows = await store.queryByStep('SELECT data FROM measurements WHERE profile=? AND revision=?', args);
      let old: string;
      try {
        if (!rows.goToNextRow()) {
          return;
        }
        old = rows.getString(0);
      } finally {
        rows.close();
      }
      const cached = JSON.parse(old) as CachedMeasurements;
      cached.values.downloads = [];
      cached.values.uploads = [];
      await store.executeSql('UPDATE measurements SET data=? WHERE profile=? AND revision=? AND data=?',
        [JSON.stringify(cached), profile.id, profile.updatedAt, old]);
    } catch {
      throw new Error('无法清除带宽测速结果');
    }
  }

  async nodeHistory(profile: VpnProfile): Promise<number[]> {
    const store = await this.database();
    const history = new Map<string, number>();
    try {
      const rows = await store.queryByStep('SELECT node, picked FROM node_history WHERE profile=? ' +
        'ORDER BY picked DESC LIMIT 4096', [profile.id]);
      try {
        while (rows.goToNextRow()) {
          history.set(rows.getString(0), rows.getLong(1));
        }
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('无法读取节点使用记录');
    }
    return profile.nodes.map((name: string): number => history.get(name) ?? 0);
  }

  async clearNodeHistory(): Promise<void> {
    const store = await this.database();
    try {
      await store.executeSql('DELETE FROM node_history');
    } catch {
      throw new Error('无法清除节点使用记录');
    }
  }

  private async stored(id: string): Promise<StoredProfile> {
    const store = await this.database();
    try {
      const rows = await store.queryByStep('SELECT ' + FIELDS + ', source, body FROM profiles WHERE id=?', [id]);
      try {
        if (rows.goToNextRow()) {
          const profile = summary(rows);
          const raw = rows.getString(6);
          const usage = JSON.parse(raw) as StoredUsage;
          const source = rows.getString(7);
          const content = rows.getString(8);
          // Also protect profiles created by versions that didn't flag them.
          profile.protectedConfig = profile.protectedConfig || protectedContent(content) || protectedContent(source);
          return { profile: profile, rawUsage: raw, source: source, content: content,
            vpnLogins: usage.vpnLogins, authorization: usage.authorization ?? '' };
        }
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('读取配置失败');
    }
    throw new Error('配置已删除');
  }

  async detail(id: string): Promise<ProfileDetail> {
    const saved = await this.stored(id);
    if (saved.profile.protectedConfig) {
      return { source: '', content: '' };
    }
    return { source: saved.source, content: saved.content };
  }

  async sealedDetail(id: string, version: number): Promise<SharedText> {
    const saved = await this.stored(id);
    if (!saved.profile.protectedConfig || saved.profile.updatedAt !== version) {
      throw new Error('配置已变更，请重新打开');
    }
    const link = protectedContent(saved.source);
    const result = await protectCommand('profileSeal', link ? saved.source : saved.content);
    if (link) {
      // The server response may be completely plain. Only the original
      // encrypted link is eligible to leave this storage boundary.
      return { kind: 'link', text: result.text };
    }
    return result;
  }

  async filterOptions(id: string): Promise<FilterOptions> {
    const saved = await this.stored(id);
    if (saved.profile.protectedConfig) {
      throw new Error('无法筛选受保护的配置');
    }
    // Always use the entire profile so previously excluded protocols and
    // countries can still be selected after reopening this page.
    const all = await parseSummary(nativeBody(saved.content));
    return filterChoices(all.nodes, all.types);
  }

  async findSource(input: string): Promise<string> {
    const sealed = protectedContent(input);
    const source = sealed ? input.trim() : profileSource(input);
    const store = await this.database();
    try {
      // Stable among same-source copies. Activating a copy must not retarget a later import.
      const where = sealed ? "(source=? OR (source='' AND body=?))" :
        (source ? 'source=?' : "source='' AND body=?");
      const rows = await store.queryByStep('SELECT id FROM profiles WHERE ' + where + ' ORDER BY rowid LIMIT 1',
        sealed ? [source, source] : [source || unwrapImport(input)]);
      try {
        return rows.goToNextRow() ? rows.getString(0) : '';
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('查询重复配置失败');
    }
  }

  // All updates replace one row conditionally. A late download or edit cannot
  // undo a selection, overwrite a newer revision, or revive a removed profile.
  private async update(saved: StoredProfile, values: relationalStore.ValuesBucket, job?: SubscriptionJob): Promise<void> {
    const store = await this.database();
    job?.finish();
    try {
      const current = saved.profile;
      const target = new relationalStore.RdbPredicates('profiles');
      target.equalTo('id', current.id).equalTo('source', saved.source).equalTo('updated', current.updatedAt)
        .equalTo('selected', current.selected).equalTo('label', current.name).equalTo('usage', saved.rawUsage);
      if (await store.update(values, target) !== 1) {
        throw new Error('Concurrent change');
      }
    } catch {
      throw new Error('配置未保存，请重试');
    }
  }

  async pin(id: string, pinned: boolean): Promise<void> {
    const saved = await this.stored(id);
    saved.profile.pinned = pinned;
    await this.update(saved, { usage: storedUsage(saved.profile, saved.authorization, saved.vpnLogins) });
  }

  async saveKeep(profile: VpnProfile, value: KeepTop): Promise<void> {
    const saved = await this.stored(profile.id);
    if (saved.profile.updatedAt !== profile.updatedAt ||
      JSON.stringify(saved.profile.keepTop) !== JSON.stringify(profile.keepTop)) {
      throw new Error('配置已更新，请重新打开后编辑');
    }
    const next = keepOverride(value, saved.profile.keepHeader);
    saved.profile.keepTop = next;
    let selected = saved.profile.selected;
    if (selected !== AUTO_NODE && next) {
      const parsed = await parseSummary(nativeBody(saved.content, saved.profile.filter));
      selected = selectedNode(parsed, selected, next);
    }
    // Keep the last successful download time and the measurements that
    // seed a quick scan. needsRestart compares this override separately.
    await this.update(saved, { usage: storedUsage(saved.profile, saved.authorization, saved.vpnLogins), selected: selected });
  }

  private async copyName(title: string): Promise<string> {
    const profiles = await this.list();
    const base = title.slice(0, 84) + ' · 副本';
    let name = base;
    let index = 1;
    while (profiles.some((item: VpnProfile): boolean => item.name === name)) {
      name = base + ' ' + (++index);
    }
    return name;
  }

  // Keep the original active and its timer untouched. No round trip or clipboard
  // transfer is necessary to make a local working copy of a known configuration.
  async duplicate(id: string): Promise<void> {
    const saved = await this.stored(id);
    if (saved.profile.protectedConfig) {
      throw new Error('受保护的配置无法复制');
    }
    const store = await this.database();
    const profile = saved.profile;
    const name = await this.copyName(profile.name);
    profile.pinned = false;
    profile.intervalHours = -1;
    profile.failedSince = 0;
    profile.lastFailure = '';
    profile.lastAttempt = 0;
    try {
      await store.executeSql('INSERT INTO profiles (' + FIELDS +
        ', source, body, chosen) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [util.generateRandomUUID(), name, JSON.stringify(profile.nodes), profile.selected, profile.updatedAt,
          profile.remote ? 1 : 0, storedUsage(profile, saved.authorization, saved.vpnLogins), saved.source, saved.content, 0]);
    } catch {
      throw new Error('无法创建副本');
    }
  }

  async saveLocalNode(parent: VpnProfile, name: string, content: string): Promise<VpnProfile> {
    const current = await this.stored(parent.id);
    if (current.profile.protectedConfig || parent.protectedConfig || current.profile.updatedAt !== parent.updatedAt ||
      protectedContent(content)) {
      throw new Error('配置不可用，请重新打开');
    }
    checkSize(content);
    // Never run subscription detection or download a link when saving a node.
    const sub: Subscription = { source: '', title: '', content, usage: { upload: 0, download: 0, total: 0, expire: 0 } };
    const parsed = await readNodes(sub);
    const label = await this.copyName(name.trim() || '本地节点');
    return this.save(sub, parsed, label, '', false, undefined, name);
  }

  async edit(id: string, name: string, content: string, intervalHours: number, expectedUpdatedAt: number,
    auth?: ProfileAuth, filter?: ProfileFilter, enabledHints?: string[]): Promise<void> {
    const label = name.trim();
    if (!label || label.length > 100 || /[\x00-\x1f\x7f]/.test(label)) {
      throw new Error('请填写配置名称，最多 100 字');
    }
    if (!Number.isInteger(intervalHours) || intervalHours < -1 || intervalHours > MAX_INTERVAL_HOURS) {
      throw new Error('请检查更新间隔');
    }
    const saved = await this.stored(id);
    const profile = saved.profile;
    if (profile.updatedAt !== expectedUpdatedAt) {
      throw new Error('配置已更新，请重新打开后编辑');
    }
    const authorization = auth ? authHeader(saved.source, auth) : saved.authorization;
    const body = content.trim();
    const next = filter ? normalizedFilter(filter) : profile.filter;
    const filterChanged = JSON.stringify(next) !== JSON.stringify(profile.filter);
    const editFields = !!profile.protectedConfig && !!body && !protectedContent(saved.source) &&
      saved.content.trimStart().startsWith('{') && body.startsWith('{') &&
      protectedContent(saved.content) && protectedContent(body);
    if (profile.protectedConfig && ((body && !editFields) || filterChanged)) {
      throw new Error('受保护的配置无法修改内容');
    }
    if (editFields && body !== saved.content) {
      checkSize(body);
      const sealed = await protectCommand('profileSeal', body);
      if (sealed.kind !== 'fields') {
        throw new Error('请保留受保护的字段');
      }
    }
    const changes: relationalStore.ValuesBucket = { label: label };
    if (profile.hints && enabledHints && JSON.stringify(enabledHints) !== JSON.stringify(profile.hints.enabled)) {
      profile.hints.enabled = enabledHints.slice();
      changes['updated'] = Math.max(Date.now(), profile.updatedAt + 1);
    }
    if ((!profile.protectedConfig || editFields) && (body !== saved.content || filterChanged)) {
      checkSize(body);
      if (!body || body.includes('\0') || (profileSource(body) && !mayBeHttpProxy(body))) {
        throw new Error('请填写配置内容，不能填写订阅链接');
      }
      const parsed = await parseSummary(nativeBody(body, next), !!next);
      checkRouteType(profile, parsed);
      saved.vpnLogins = retainLogins(profile, parsed, saved);
      const nodes = parsed.nodes;
      profile.omissions = parsed.omissions;
      profile.filter = next;
      changes['body'] = body;
      changes['nodes'] = JSON.stringify(nodes);
      changes['selected'] = selectedNode(parsed, profile.selected, profile.keepTop);
      changes['updated'] = Math.max(Date.now(), profile.updatedAt + 1);
      profile.protectedConfig = protectedContent(body);
    }
    const interval = profile.remote ? intervalHours : -1;
    if (interval !== profile.intervalHours || authorization !== saved.authorization || filterChanged) {
      profile.failedSince = 0;
      profile.lastAttempt = 0;
      profile.lastFailure = '';
    }
    profile.intervalHours = interval;
    changes['usage'] = storedUsage(profile, authorization, saved.vpnLogins);
    await this.update(saved, changes);
  }

  async unlock(id: string, password: string, version: number): Promise<void> {
    const saved = await this.stored(id);
    const profile = saved.profile;
    if (!profile.protectedConfig || profile.updatedAt !== version || protectedContent(saved.source)) {
      throw new Error('配置已变更，请重新打开');
    }
    const plain = await reveal(saved.content, password);
    const parsed = await parseSummary(nativeBody(plain, profile.filter), !!profile.filter);
    checkRouteType(profile, parsed);
    const nodes = parsed.nodes;
    profile.omissions = parsed.omissions;
    profile.protectedConfig = false;
    await this.update(saved, {
      body: plain, nodes: JSON.stringify(nodes), selected: selectedNode(parsed, profile.selected, profile.keepTop),
      updated: Math.max(Date.now(), version + 1), usage: storedUsage(profile, saved.authorization,
        retainLogins(profile, parsed, saved))
    });
  }

  async importProfile(input: string, name: string, userAgent: string = '', copy: boolean = false,
    auth?: ProfileAuth, password?: string, subscriptionLink: boolean = false, job?: SubscriptionJob,
    interval?: number, features?: string[], consent?: () => Promise<boolean>): Promise<VpnProfile> {
    job?.check();
    checkSize(input);
    const decoded = await receiveShare(this.context, unwrapImport(input), password);
    const value = decoded.text ?? input;
    const encryptedLink = decoded.kind === 'link';
    const source = encryptedLink ? value : profileSource(value);
    if (subscriptionLink && !source && mayBeHttpProxy(input)) {
      throw new Error('请检查订阅链接');
    }
    const id = source && !copy ? await this.findSource(input) : '';
    const saved = id ? await this.stored(id) : undefined;
    const authorization = auth ? authHeader(source, auth) : saved?.authorization ?? '';
    // Never let a failed refresh or an explicitly wrapped subscription turn
    // the saved subscription URL into a different, local profile.
    const sub = await readSubscription(value, userAgent, authorization, this.context,
      !saved && !subscriptionLink && !password && /^https?:\/\//i.test(input.trim()), encryptedLink, job);
    const filter = saved?.profile.filter;
    const parsed = await readNodes(sub, filter, password, this.context);
    if (saved) {
      checkRouteType(saved.profile, parsed);
    }
    if (parsed.types.includes('direct')) {
      job?.finish();
      if (!consent || !await consent()) {
        throw new Error('未同意无服务器直连');
      }
    }
    let label = name.trim().slice(0, 100);
    if (copy && !label) {
      const original = await this.findSource(input);
      label = await this.copyName(original ? (await this.stored(original)).profile.name : sub.title || '本地配置');
    }
    return this.save(sub, parsed, label, authorization, true, saved, '', job, interval, features, parsed.types.includes('direct'));
  }

  async refresh(id: string, userAgent: string = '', auth?: ProfileAuth, password?: string, job?: SubscriptionJob,
    interval?: number, features?: string[]): Promise<VpnProfile> {
    job?.check();
    const saved = await this.stored(id);
    if (!saved.source) {
      throw new Error('本地配置不支持刷新');
    }
    const authorization = auth ? authHeader(saved.source, auth) : saved.authorization;
    let sub: Subscription;
    let parsed: ParsedNodes;
    try {
      sub = await readSubscription(saved.source, userAgent, authorization, this.context, false,
        protectedContent(saved.source), job);
      const filter = saved.profile.filter;
      parsed = await readNodes(sub, filter, password, this.context);
      checkRouteType(saved.profile, parsed);
    } catch (error) {
      // Only sanitized application errors from download/parse go into the
      // status. Preserve both the last successful payload and its revision.
      job?.check();
      const profile = saved.profile;
      profile.failedSince = failureStart(profile);
      profile.lastAttempt = Date.now();
      profile.lastFailure = profileFailure((error as Error)?.message, '订阅更新失败');
      await this.update(saved, { usage: storedUsage(profile, saved.authorization, saved.vpnLogins) }, job);
      if (error instanceof ProfileAccessError) {
        throw error;
      }
      throw new Error(profile.lastFailure);
    }
    return this.save(sub, parsed, '', authorization, false, saved, '', job, interval, features);
  }

  private async save(sub: Subscription, parsed: ParsedNodes, label: string, authorization: string, activate: boolean,
    saved?: StoredProfile, preferred: string = '', job?: SubscriptionJob, interval?: number, features?: string[],
    directConsent: boolean = false): Promise<VpnProfile> {
    job?.check();
    if (interval !== undefined && (!Number.isInteger(interval) || interval < -1 || interval > MAX_INTERVAL_HOURS)) {
      throw new Error('请检查自动更新周期');
    }
    const nodes = parsed.nodes;
    const previous = saved?.profile;
    if (parsed.types.includes('direct') && !directConsent && !previous?.serverless) {
      throw new Error('请单独导入无服务器直连配置');
    }
    let initial = previous?.selected ?? preferred;
    if (!previous && activate && nodes.length > 1) {
      initial = AUTO_NODE;
    }
    const now = Math.max(Date.now(), (previous?.updatedAt ?? 0) + 1);
    const profile: VpnProfile = {
      id: previous?.id ?? util.generateRandomUUID(), name: label || previous?.name || sub.title || '本地配置',
      nodes: nodes, selected: selectedNode(parsed, initial, previous?.keepTop), omissions: parsed.omissions,
      updatedAt: now, remote: sub.source.length > 0, pinned: previous?.pinned ?? false,
      serverless: parsed.types.includes('direct') || undefined,
      hints: acceptedHints(sub.hints, previous?.hints, sub.source ? features : undefined),
      intervalHours: sub.source ? (interval ?? previous?.intervalHours ?? 0) : -1, serverHours: sub.serverHours ?? 0,
      lastAttempt: sub.source ? now : 0, failedSince: 0, lastFailure: '', hasAuth: authorization.length > 0,
      keepHeader: sub.keepHeader, keepTop: previous?.keepTop ? keepOverride(previous.keepTop, sub.keepHeader) : undefined,
      upload: sub.usage.upload, download: sub.usage.download, total: sub.usage.total, expire: sub.usage.expire,
      unlimited: sub.usage.unlimited,
      filter: previous?.filter, protectedConfig: protectedContent(sub.content) || protectedContent(sub.source),
      contentChanged: saved?.content !== sub.content
    };
    const usage = storedUsage(profile, authorization, retainLogins(profile, parsed, saved));
    if (saved) {
      const values: relationalStore.ValuesBucket = {
        label: profile.name, nodes: JSON.stringify(nodes), selected: profile.selected, updated: now,
        usage: usage, body: sub.content
      };
      if (activate) {
        values['chosen'] = now;
      }
      await this.update(saved, values, job);
    } else {
      const store = await this.database();
      job?.finish();
      try {
        await store.executeSql('INSERT INTO profiles (' + FIELDS +
          ', source, body, chosen) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [profile.id, profile.name, JSON.stringify(nodes), profile.selected, now, profile.remote ? 1 : 0,
            usage, sub.source, sub.content, activate ? now : 0]);
      } catch {
        throw new Error('配置未保存，请重试');
      }
    }
    if (sub.downloadNotice) {
      profile.downloadNotice = sub.downloadNotice;
    }
    return profile;
  }

  async vpnPrompt(id: string, failed?: VpnHint): Promise<LoginPrompt | undefined> {
    if (failed && failed.profile !== id) {
      return undefined;
    }
    const saved = await this.stored(id);
    if (!failed && !saved.profile.needsLogin) {
      return undefined;
    }
    const parsed = await parseSummary(vpnBody(saved.content, JSON.parse(saved.rawUsage) as StoredUsage));
    const match = parsed.vpn?.find((item: VpnHint) => failed ?
      item.key === failed.key && item.protocol === failed.protocol : item.missing === true);
    if (!match) {
      return undefined;
    }
    const fingerprint = failed?.fingerprint ?? '';
    if (fingerprint && !/^([0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(fingerprint)) {
      return undefined;
    }
    return {
      id: id, version: saved.profile.updatedAt, key: match.key, revision: match.revision, protocol: match.protocol,
      name: saved.profile.protectedConfig ? saved.profile.name : (match.name || saved.profile.name),
      fingerprint: fingerprint, changed: !!failed?.changed
    };
  }

  async saveVpnLogin(prompt: LoginPrompt, user: string, password: string): Promise<void> {
    const saved = await this.stored(prompt.id);
    const profile = saved.profile;
    if (profile.updatedAt !== prompt.version) {
      throw new Error('配置已更新，请重试');
    }
    const digest = prompt.fingerprint ?? '';
    if (digest ? !/^([0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(digest) :
      (!user.trim() || !password || user.length > 256 || password.length > 1024 ||
        /[\x00-\x1f\x7f-\x9f]/.test(user + password))) {
      throw new Error('凭据无效，请重试');
    }
    const parsed = await parseSummary(nativeBody(saved.content, profile.filter));
    if (!parsed.vpn?.some((item: VpnHint) => item.key === prompt.key && item.revision === prompt.revision)) {
      throw new Error('配置已更新，请重试');
    }
    const values = saved.vpnLogins ?? [];
    const previous = values.find((item: VpnLogin) => item.key === prompt.key);
    const next = values.filter((item: VpnLogin) => item.key !== prompt.key);
    next.push({ key: prompt.key, revision: prompt.revision, username: digest ? (previous?.username ?? '') : user,
      password: digest ? (previous?.password ?? '') : password, fingerprint: digest || previous?.fingerprint || '' });
    saved.vpnLogins = next;
    const login = retainLogins(profile, parsed, saved);
    const usage = storedUsage(profile, saved.authorization, login);
    // Validate the exact private runtime frame before replacing the stored revision.
    await parseSummary(vpnBody(saved.content, JSON.parse(usage) as StoredUsage));
    await this.update(saved, { usage: usage, updated: Math.max(Date.now(), profile.updatedAt + 1) });
  }

  async select(id: string, node: string, expected?: string): Promise<void> {
    const profiles = await this.list();
    const current = profiles.find((item: VpnProfile): boolean => item.id === id);
    if (!current || (expected !== undefined && (profiles[0].id !== id || current.selected !== expected)) ||
      (node !== AUTO_NODE && !current.nodes.includes(node))) {
      throw new Error('所选节点已失效，请重新选择');
    }
    const store = await this.database();
    try {
      const target = new relationalStore.RdbPredicates('profiles');
      target.equalTo('id', id).equalTo('updated', current.updatedAt).equalTo('selected', current.selected);
      if (await store.update({ selected: node, chosen: Date.now() }, target) !== 1) {
        throw new Error('Selection changed');
      }
      if (node !== AUTO_NODE && node !== current.selected && expected === undefined) {
        try {
          await store.executeSql('INSERT OR REPLACE INTO node_history (profile,node,picked) ' +
            'SELECT id, selected, ? FROM profiles WHERE id=? AND selected=? AND updated=?',
            [Date.now(), id, node, current.updatedAt]);
        } catch {
          // A history write must never roll back a successfully applied selection.
        }
      }
    } catch {
      throw new Error('无法保存所选节点');
    }
  }

  async removeFailed(selected: VpnProfile[]): Promise<void> {
    if (!selected.length) {
      return;
    }
    const settings = await loadSettings(this.context);
    const all = await this.list();
    const now = Date.now();
    const checks: string[] = [];
    const bindings: relationalStore.ValueType[] = [];
    for (const item of selected) {
      const row = all.find(p => p.id === item.id);
      if (!row || !isStale(row, now) || row.updatedAt !== item.updatedAt || row.id === all[0].id ||
        row.id === settings.chainProfileId || item.failedSince !== row.failedSince) {
        throw new Error('配置已更新，请重新打开后编辑');
      }
      const saved = await this.stored(item.id);
      if (saved.profile.updatedAt !== row.updatedAt || saved.profile.failedSince !== row.failedSince) {
        throw new Error('配置已更新，请重新打开后编辑');
      }
      checks.push('(id=? AND updated=? AND usage=?)');
      bindings.push(row.id, row.updatedAt, saved.rawUsage);
    }
    const db = await this.database();
    try {
      // One statement also protects against a selection made after the dialog opened.
      await db.executeSql('DELETE FROM profiles WHERE remote=1 AND id<>(SELECT id FROM profiles' + ORDER +
        ' LIMIT 1) AND (' + checks.join(' OR ') + ')', bindings);
      const ids = selected.map(row => row.id);
      const scope = ' WHERE profile IN (' + ids.map(() => '?').join(',') +
        ') AND profile NOT IN (SELECT id FROM profiles)';
      await db.executeSql('DELETE FROM measurements' + scope, ids);
      await db.executeSql('DELETE FROM node_history' + scope, ids);
      if ((await this.list()).some(row => selected.some(p => p.id === row.id))) {
        throw new Error('配置已更新，请重新打开后编辑');
      }
    } catch {
      throw new Error('无法删除配置');
    }
  }

  async remove(id: string): Promise<void> {
    const store = await this.database();
    try {
      await store.executeSql('DELETE FROM measurements WHERE profile=?', [id]);
      await store.executeSql('DELETE FROM node_history WHERE profile=?', [id]);
      await store.executeSql('DELETE FROM profiles WHERE id=?', [id]);
    } catch {
      throw new Error('无法删除配置');
    }
  }
}
