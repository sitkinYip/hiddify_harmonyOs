import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { detectBarcode, scanBarcode, scanCore } from '@kit.ScanKit';
import { BAD_LINK, readProfileFiles } from './ProfileFiles';

export interface ProfileInput {
  name: string;
  text: string;
  error?: string;
  fileName?: string;
  subscriptionLink?: boolean;
}

const IMPORT_SCHEME = /^(hiddify|v2ray|v2rayn|v2rayng|clash|clashmeta|sing-box):\/\//i;
const ROUTE_PATH = /^hiddify:\/\/\/settings\/routing-options\?/i;
const SUBSCRIPTION = /^https?:\/\/[^/\s?#]+(?:[/?#][^\s]*)?$/i;
const NODE_SCHEME = /^(ss|trojan|vless|vmess|hysteria|hysteria2|hy2|tuic|anytls|socks5?|snell|wg|ovpn):\/\//i;

function decoded(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    throw new Error(BAD_LINK);
  }
}

function queryValue(query: string, key: string): string {
  for (const field of query.split('&')) {
    const separator = field.indexOf('=');
    if (separator > 0 && field.substring(0, separator) === key) {
      // Some subscription tokens contain a literal +, not a form-encoded space.
      return decoded(field.substring(separator + 1));
    }
  }
  return '';
}

// Keep a URL's own query intact in hiddify://import/https://...?... . Decode
// exactly one outer layer for the install-config?url=... form and its aliases.
export function normalizeProfileLink(input: string): string {
  const text = input.trim();
  // A decoded QR or a picked document is never an instruction to navigate.
  // Reject browser payloads, intents and local paths before showing the draft.
  if (/^(?:<\s*[a-z!/?]|(?:javascript|data|file|content|datashare|intent|resource|about|mailto|tel|sms):)/i.test(text) ||
    text.includes('\0') || /^(?:https?):(?:[^/]|\/[^/])/i.test(text)) {
    throw new Error(BAD_LINK);
  }
  if (!IMPORT_SCHEME.test(text)) {
    return text;
  }
  if (ROUTE_PATH.test(text) || text.length > 65536 || /[\r\n\0]/.test(text)) {
    throw new Error(BAD_LINK);
  }
  const hash = text.indexOf('#');
  const base = hash < 0 ? text : text.substring(0, hash);
  let fragment = hash < 0 ? '' : text.substring(hash + 1);
  const path = /^hiddify:\/\/(?:import|install-config)\/(.+)$/i.exec(base);
  let target: string;
  if (path && !path[1].startsWith('?')) {
    target = /^[a-z][a-z0-9+.-]*%3A/i.test(path[1]) ? decoded(path[1]) : path[1];
  } else {
    const question = base.indexOf('?');
    const query = question < 0 ? '' : base.substring(question + 1);
    target = queryValue(query, 'url');
    const title = queryValue(query, 'name');
    if (title) {
      fragment = encodeURIComponent(title);
    }
  }
  // Fragments name a URL, but must not become bytes of a base64 seal.
  if (/^(?:henc:\/\/|hiddify-enc:|gz:\/\/|zstd:\/\/)[A-Za-z0-9+/_-]+={0,2}$/.test(target)) {
    return target;
  }
  if ((!SUBSCRIPTION.test(target) && !NODE_SCHEME.test(target)) || /[\u0000-\u001f\u007f<>]/.test(target)) {
    throw new Error(BAD_LINK);
  }
  if (!fragment) {
    return target;
  }
  const existing = target.indexOf('#');
  return (existing < 0 ? target : target.substring(0, existing)) + '#' + fragment;
}

export function wrappedSubscription(input: string): boolean {
  if (!IMPORT_SCHEME.test(input.trim())) {
    return false;
  }
  try {
    return SUBSCRIPTION.test(normalizeProfileLink(input));
  } catch {
    return false;
  }
}

export async function scanProfile(context: common.UIAbilityContext, album: boolean): Promise<ProfileInput[]> {
  if (!canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
    throw new Error('当前设备不支持扫码，请使用粘贴或文件导入');
  }
  let scan: scanBarcode.ScanResult;
  try {
    if (album) {
      const selection = await new photoAccessHelper.PhotoViewPicker().select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE, maxSelectNumber: 1
      });
      if (!selection.photoUris.length) {
        return [];
      }
      return readImage(selection.photoUris[0]);
    }
    scan = await scanBarcode.startScanForResult(context, {
      scanTypes: [scanCore.ScanType.QR_CODE], enableAlbum: true, enableMultiMode: true
    });
  } catch (error) {
    if ((error as BusinessError).code === 1000500002) {
      return [];
    }
    throw new Error(album ? '无法识别图片，请选择清晰的二维码' : '无法扫码，请重试或从相册选择');
  }
  return scanned([scan]);
}

// Some document providers expose only a file descriptor or a MIME type that
// the URI decoder doesn't recognize. Feed the first frame to Scan Kit in
// memory without ever writing subscription QR images to the cache.
async function scanFrame(uri: string): Promise<scanBarcode.ScanResult[]> {
  try {
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(file.fd);
      if (!stat.isFile() || stat.size <= 0 || stat.size > 16 * 1024 * 1024) {
        return [];
      }
      const source = image.createImageSource(file.fd);
      try {
        const size = (await source.getImageInfo(0)).size;
        if (size.width < 16 || size.height < 16 || size.width * size.height > 32000000) {
          return [];
        }
        const scale = Math.min(1, 2048 / Math.max(size.width, size.height));
        const width = Math.floor(size.width * scale / 2) * 2;
        const height = Math.floor(size.height * scale / 2) * 2;
        if (width < 16 || height < 16) {
          return [];
        }
        const pixel = await source.createPixelMapUsingAllocator({
          index: 0, desiredSize: { width: width, height: height },
          desiredPixelFormat: image.PixelMapFormat.RGBA_8888, editable: true
        });
        try {
          await pixel.convertPixelFormat(image.PixelMapFormat.NV21);
          const actual = await pixel.getImageInfo();
          if (actual.size.width !== width || actual.size.height !== height ||
            pixel.getPixelBytesNumber() !== width * height * 3 / 2) {
            return [];
          }
          const buffer = new ArrayBuffer(width * height * 3 / 2);
          await pixel.readPixelsToBuffer(buffer);
          const result = await detectBarcode.decodeImage({
            byteBuffer: buffer, width: width, height: height, format: detectBarcode.ImageFormat.NV21
          }, { scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: true });
          return result.scanResults;
        } finally {
          await pixel.release();
        }
      } finally {
        await source.release();
      }
    } finally {
      await fileIo.close(file);
    }
  } catch {
    throw new Error('未识别到二维码');
  }
}

async function readImage(uri: string): Promise<ProfileInput[]> {
  if (!canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
    throw new Error('当前设备不支持扫码');
  }
  let scans: scanBarcode.ScanResult[] = [];
  try {
    scans = await detectBarcode.decode({ uri: uri }, {
      scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: true
    });
  } catch {
    // Try the granted descriptor below.
  }
  if (!scans.length && /\.(gif|bmp|webp)(?:$|[?#])/i.test(uri)) {
    scans = await scanFrame(uri);
  }
  return scanned(scans);
}

function scanned(scans: scanBarcode.ScanResult[]): ProfileInput[] {
  const result: ProfileInput[] = [];
  const seen = new Set<string>();
  for (const scan of scans) {
    try {
      const text = normalizeProfileLink(scan.originalValue ?? '');
      if (text && !seen.has(text)) {
        seen.add(text);
        const item: ProfileInput = { name: '', text: text };
        if (wrappedSubscription(scan.originalValue ?? '')) {
          item.subscriptionLink = true;
        }
        result.push(item);
      }
    } catch {
      if (scans.length === 1) {
        throw new Error(BAD_LINK);
      }
      result.push({ name: '', text: '', error: BAD_LINK });
    }
  }
  if (!result.length) {
    throw new Error('未识别到二维码');
  }
  return result;
}

export async function pickProfiles(context: common.UIAbilityContext): Promise<ProfileInput[]> {
  let files: string[];
  try {
    files = await new picker.DocumentViewPicker(context).select({
      maxSelectNumber: 16,
      fileSuffixFilters: ['配置文件|.txt,.json,.yaml,.yml,.conf,.ovpn,.zip',
        '二维码|.png,.jpeg,.jpg,.bmp,.gif,.webp', '所有文件|.*']
    });
  } catch {
    throw new Error('无法打开文件选择器');
  }
  return readProfileFiles(files, normalizeProfileLink, readImage);
}

// A Want is untrusted. Keep the pending input in memory only and let the
// foreground page confirm it. Never put a subscription in AppStorage or logs.
const pending: string[] = [];
let sequence: number = 0;

// Never pass caller-provided absolute paths, app-private URIs or encoded
// traversal to fileIo. The system broker enforces the document URI grant.
function allowedDocument(uri: string): boolean {
  if (!uri.startsWith('file://docs/') && !uri.startsWith('file://media/Photo/')) {
    return false;
  }
  try {
    const path = decodeURIComponent(uri.split(/[?#]/)[0]);
    return !/[\u0000-\u001f\\]|(?:^|\/)\.\.?(?:\/|$)|%(?:25|2e|2f|5c)/i.test(path);
  } catch {
    return false;
  }
}

export function receiveProfileWant(want: Want): void {
  const uri = want.uri;
  if (typeof uri !== 'string' || !uri || uri.length > 65536) {
    return;
  }
  if (!IMPORT_SCHEME.test(uri)) {
    if (want.action !== 'ohos.want.action.viewData' || !allowedDocument(uri)) {
      return;
    }
  }
  // A file manager can deliver consecutive Wants while the user still has
  // an editor open. Keep a bounded batch until the page can show its preview.
  if (pending.length >= 16 || pending.includes(uri)) {
    return;
  }
  pending.push(uri);
  AppStorage.setOrCreate<number>('hdyIncoming', ++sequence);
}

// Keep route links out of the profile importer and never fetch rule sets
// before the user has reviewed the preview and selected an import mode.
export async function consumeIncoming(previewRoute: (link: string) => void): Promise<ProfileInput[]> {
  if (!pending.length) {
    return [];
  }
  const route = pending.findIndex(uri => ROUTE_PATH.test(uri));
  if (route >= 0) {
    previewRoute(pending.splice(route, 1)[0]);
    return [];
  }
  const incoming = pending.splice(0);
  const result: ProfileInput[] = [];
  const documents: string[] = [];
  for (const uri of incoming) {
    if (IMPORT_SCHEME.test(uri)) {
      try {
        const item: ProfileInput = { name: '', text: normalizeProfileLink(uri) };
        if (SUBSCRIPTION.test(item.text)) {
          item.subscriptionLink = true;
        }
        result.push(item);
      } catch {
        if (incoming.length === 1) {
          throw new Error(BAD_LINK);
        }
        result.push({ name: '', text: '', error: BAD_LINK });
      }
    } else {
      documents.push(uri);
    }
  }
  if (documents.length) {
    const files = await readProfileFiles(documents, normalizeProfileLink, readImage, result.length > 0);
    result.push(...files);
  }
  return result;
}
