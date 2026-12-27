import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { saveTextFile } from '../profiles/ProfileOutput';
import { readListFile } from './AppCatalog';

export async function chooseListFile(context: common.UIAbilityContext,
  limit: number = 4 * 1024 * 1024): Promise<string | undefined> {
  try {
    const files = await new picker.DocumentViewPicker(context).select({
      maxSelectNumber: 1, fileSuffixFilters: ['.json']
    });
    return files.length ? await readListFile(files[0], limit) : undefined;
  } catch {
    throw new Error('请选择不超过 ' + Math.floor(limit / (1024 * 1024)) + ' MB 的 JSON 文件');
  }
}

export async function saveListFile(context: common.UIAbilityContext, text: string, filename: string): Promise<boolean> {
  return saveTextFile(context, text, filename);
}
