import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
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

// No plaintext draft or share cache is left in the application's sandbox.
export async function exportProfileFile(context: common.UIAbilityContext, text: string): Promise<boolean> {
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
  return saveTextFile(context, text, 'Hiddify' + suffix);
}

export async function saveTextFile(context: common.UIAbilityContext, text: string, filename: string): Promise<boolean> {
  try {
    const uris = await new picker.DocumentViewPicker(context).save({ newFileNames: [filename] });
    if (!uris.length) {
      return false;
    }
    const data = encoded(text);
    const file = await fileIo.open(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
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
    return true;
  } catch {
    throw new Error('文件未保存，请检查存储空间');
  }
}
