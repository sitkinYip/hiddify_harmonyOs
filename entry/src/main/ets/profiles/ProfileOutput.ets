import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { generateBarcode, scanCore } from '@kit.ScanKit';
import { systemShare } from '@kit.ShareKit';

function encoded(text: string): ArrayBuffer {
  const bytes = util.TextEncoder.create('utf-8').encodeInto(text);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
}

export async function copyProfileText(text: string): Promise<void> {
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    const property = data.getProperty();
    property.shareOption = pasteboard.ShareOption.LOCALDEVICE;
    data.setProperty(property);
    await pasteboard.getSystemPasteboard().setData(data);
  } catch {
    throw new Error('复制失败，请尝试保存文件');
  }
}

export async function profileQr(text: string): Promise<image.PixelMap> {
  if (!canIUse('SystemCapability.Multimedia.Scan.GenerateBarcode')) {
    throw new Error('此设备不支持生成二维码');
  }
  // The string overload and ArkUI QRCode cap content at 512 characters.
  // Never emit a valid-looking code for a truncated subscription.
  if (text.length > 2048) {
    throw new Error('内容过长，请改用复制或文件分享');
  }
  const bytes = encoded(text);
  if (bytes.byteLength > 2048) {
    throw new Error('内容过长，请改用复制或文件分享');
  }
  const options: generateBarcode.CreateOptions = {
    scanType: scanCore.ScanType.QR_CODE,
    width: 900, height: 900, margin: 4, level: generateBarcode.ErrorCorrectionLevel.LEVEL_M
  };
  try {
    return await generateBarcode.createBarcode(bytes, options);
  } catch {
    throw new Error('无法生成二维码，请改用复制或文件分享');
  }
}

export async function shareProfileText(context: common.UIAbilityContext, text: string, link: boolean): Promise<void> {
  try {
    const shared = new systemShare.SharedData({
      utd: link ? uniformTypeDescriptor.UniformDataType.HYPERLINK : uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
      title: link ? 'Hiddify 订阅链接' : 'Hiddify 配置文件', content: text
    });
    const panel = new systemShare.ShareController(shared);
    await panel.show(context, { selectionMode: systemShare.SelectionMode.SINGLE });
  } catch {
    throw new Error('无法打开分享面板，请尝试保存文件');
  }
}

export function profileShareLink(source: string, name: string): string {
  if (!name.trim() || !/^https?:\/\//i.test(source)) {
    return source;
  }
  try {
    return source.split('#')[0] + '#' + encodeURIComponent(name.trim());
  } catch {
    return source;
  }
}

export function compactQrText(text: string): string {
  if (text.length > 256 * 1024 || !/^\s*[\[{]/.test(text)) {
    return text;
  }
  // Preserve the exact spelling of numbers, duplicate keys, escapes and
  // quoted whitespace. Never rewrite a YAML/INI document that looks like JSON.
  try {
    JSON.parse(text);
    return text.replace(/"(?:[^"\\]|\\.)*"|\s+/g, (value: string): string => value.startsWith('"') ? value : '');
  } catch {
    return text;
  }
}

export function profileFilename(text: string): string {
  let suffix = '.txt';
  if (/^\s*[\[{]/.test(text)) {
    try {
      JSON.parse(text);
      suffix = '.json';
    } catch {
      // YAML and INI can also start with '['.
    }
  } else if (/^proxies\s*:/m.test(text)) {
    suffix = '.yaml';
  }
  return 'Hiddify' + suffix;
}

export async function exportProfileFile(context: common.UIAbilityContext, text: string): Promise<boolean> {
  return saveTextFile(context, text, profileFilename(text));
}

async function writeTextFile(path: string, text: string, create: boolean): Promise<void> {
  try {
    const data = encoded(text);
    const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC |
      (create ? fileIo.OpenMode.CREATE : 0));
    try {
      let written = 0;
      while (written < data.byteLength) {
        const n = await fileIo.write(file.fd, written === 0 ? data : data.slice(written));
        if (n <= 0) {
          throw new Error('未写入文件');
        }
        written += n;
      }
    } finally {
      await fileIo.close(file);
    }
  } catch {
    throw new Error('文件未保存，请检查存储空间');
  }
}

// ShareKit grants the recipient read access after the panel closes. Allow
// time to open the file, then remove only our private handoff directory.
const TTL = 5 * 60 * 1000;

async function removeHandoff(path: string): Promise<void> {
  try {
    await fileIo.rmdir(path);
  } catch {
    // Already removed or evicted by the system.
  }
}

export async function clearExpiredShares(context: common.UIAbilityContext): Promise<void> {
  try {
    const root = context.cacheDir + '/hdy-outgoing';
    const entries = await fileIo.listFile(root);
    for (const name of entries) {
      if (!/^\d{13}-[a-f0-9-]{36}$/i.test(name)) {
        continue;
      }
      const remaining = Number(name.slice(0, 13)) + TTL - Date.now();
      if (remaining <= 0 || remaining > TTL) {
        await removeHandoff(root + '/' + name);
      } else {
        setTimeout((): void => { removeHandoff(root + '/' + name); }, remaining);
      }
    }
  } catch {
    // No previous file transfers.
  }
}

export async function shareTextFile(context: common.UIAbilityContext, text: string, filename: string): Promise<void> {
  if (!/^[a-z0-9_-][a-z0-9_ -]{0,99}\.(?:txt|html|json|yaml)$/i.test(filename)) {
    throw new Error('文件名无效');
  }
  const directory = context.cacheDir + '/hdy-outgoing/' + Date.now() + '-' + util.generateRandomUUID();
  const path = directory + '/' + filename;
  try {
    await fileIo.mkdir(directory, true);
    await writeTextFile(path, text, true);
    const data = new systemShare.SharedData({
      utd: uniformTypeDescriptor.UniformDataType.FILE, uri: fileUri.getUriFromPath(path), title: filename
    });
    const panel = new systemShare.ShareController(data);
    await panel.show(context, { selectionMode: systemShare.SelectionMode.SINGLE });
    setTimeout((): void => { removeHandoff(directory); }, TTL);
  } catch {
    await removeHandoff(directory);
    throw new Error('无法分享文件，请尝试保存文件');
  }
}

export async function saveTextFile(context: common.UIAbilityContext, text: string, filename: string): Promise<boolean> {
  try {
    const uris = await new picker.DocumentViewPicker(context).save({ newFileNames: [filename] });
    if (!uris.length) {
      return false;
    }
    await writeTextFile(uris[0], text, false);
    return true;
  } catch {
    throw new Error('文件未保存，请检查存储空间');
  }
}
