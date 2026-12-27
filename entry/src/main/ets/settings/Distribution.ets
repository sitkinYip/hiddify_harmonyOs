import { bundleManager, common } from '@kit.AbilityKit';
import { updateManager } from '@kit.AppGalleryKit';
import { http } from '@kit.NetworkKit';
import { publicUrls } from '../profiles/PublicGithub';
import { newerRelease, PROJECT_URL, RELEASE_API, ReleaseInfo } from './ReleaseInfo';

export enum Channel {
  Community = 'community',
  AppGallery = 'appgallery',
  AppTest = 'apptest',
  Unconfigured = 'unconfigured'
}

// These are published, public links in the signed package. Never take a
// support destination from a subscription, settings import or release notes.
export interface ChannelLinks {
  feedback?: string;
  privacy?: string;
  terms?: string;
  testPage?: string;
}

const COMMUNITY_LINKS: ChannelLinks = { feedback: PROJECT_URL + '/issues' };
const GALLERY_LINKS: ChannelLinks = {};
const TEST_LINKS: ChannelLinks = {};

export function channelLinks(channel: Channel): ChannelLinks {
  switch (channel) {
    case Channel.Community: return COMMUNITY_LINKS;
    case Channel.AppGallery: return GALLERY_LINKS;
    case Channel.AppTest: return TEST_LINKS;
    default: return {};
  }
}

// A test task can use a market profile. Neither a release build flag nor
// the package that happened to install the HAP identifies a distribution.
export function resolveChannel(build: string, distribution: string, provision: string): Channel {
  if (build === 'apptest' || distribution === 'internaltesting' || distribution === 'crowdtesting') {
    return Channel.AppTest;
  }
  if (build === 'appgallery' || distribution === 'app_gallery') {
    return Channel.AppGallery;
  }
  if (build === 'auto' && (distribution === 'none' || distribution === 'developer_id') &&
    (provision === 'debug' || provision === 'release')) {
    return Channel.Community;
  }
  return Channel.Unconfigured;
}

export function installedChannel(context: common.UIAbilityContext): Channel {
  try {
    const build = context.resourceManager.getStringByNameSync('hdy_distribution');
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    return resolveChannel(build, info.appInfo.appDistributionType, info.appInfo.appProvisionType);
  } catch {
    // Keep local diagnostics available but never guess a public endpoint.
    return Channel.Unconfigured;
  }
}

export enum GalleryCheck {
  Unavailable,
  Current,
  DialogShown
}

// Only an explicit tap may open the market's native upgrade dialog.
export async function checkGallery(channel: Channel, context: common.UIAbilityContext,
  active: () => boolean): Promise<GalleryCheck> {
  if (channel !== Channel.AppGallery || !canIUse('SystemCapability.AppGalleryService.Distribution.Update')) {
    return GalleryCheck.Unavailable;
  }
  try {
    const result = await updateManager.checkAppUpdate(context);
    if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_NOT_EXIST) {
      return GalleryCheck.Current;
    }
    if (result.updateAvailable !== updateManager.UpdateAvailableCode.LATER_VERSION_EXIST || !active()) {
      return GalleryCheck.Unavailable;
    }
    const dialog = await updateManager.showUpdateDialog(context);
    return dialog === updateManager.ShowUpdateResultCode.SHOW_DIALOG_SUCCESS ?
      GalleryCheck.DialogShown : GalleryCheck.Unavailable;
  } catch {
    // Offline, rate limited, no market client or the UI moved to the background.
    return GalleryCheck.Unavailable;
  }
}

// The foreground check and the About button can overlap on resume.
const releaseChecks = new Map<string, Promise<ReleaseInfo | undefined>>();

export async function queryRelease(channel: Channel, version: string, beta: boolean): Promise<ReleaseInfo | undefined> {
  if (channel !== Channel.Community) {
    throw new Error('community releases disabled');
  }
  const mirror = AppStorage.get<string>('hdyGithubMirror') ?? '';
  const key = JSON.stringify([version, beta, mirror]);
  const pending = releaseChecks.get(key);
  if (pending) {
    return pending;
  }
  const request = fetchRelease(version, beta, mirror);
  releaseChecks.set(key, request);
  try {
    return await request;
  } finally {
    releaseChecks.delete(key);
  }
}

async function fetchRelease(version: string, beta: boolean, mirror: string): Promise<ReleaseInfo | undefined> {
  const sources = publicUrls(RELEASE_API, mirror);
  for (const address of sources) {
    let request: http.HttpRequest | undefined;
    try {
      request = http.createHttp();
      const reply = await request.request(address, {
        method: http.RequestMethod.GET, usingCache: false, maxRedirects: 0,
        expectDataType: http.HttpDataType.STRING, maxLimit: 1024 * 1024,
        header: { 'Accept': 'application/vnd.github+json', 'User-Agent': 'Hiddify-HarmonyOS' },
        connectTimeout: 5000, readTimeout: 9000
      });
      if (reply.responseCode === 200 && typeof reply.result === 'string') {
        return newerRelease(reply.result, version, beta);
      }
    } catch {
      // Only fall back to a mirror explicitly configured by this user.
    } finally {
      request?.destroy();
    }
  }
  throw new Error('releases');
}
