import core from 'libhiddify.so';
import { ProfileDocument } from './ProfileDocument';
import { checkSize, protectedContent, unwrapImport } from './Subscription';

interface EditorResult {
  code: number;
  document?: string;
}

function checkEditorInput(raw: string): void {
  checkSize(raw);
  if (!raw.trim() || protectedContent(raw) || raw.includes('#!hdy-local-')) {
    throw new Error('无法读取空白或受保护的配置');
  }
}

// All conversion is local. In particular this entry does not forward links
// from the clipboard or a QR code to the subscription downloader.
export async function editorJson(content: string, query: string = '', yaml: boolean = false): Promise<string> {
  checkEditorInput(content);
  const task: Promise<string> = core.command(JSON.stringify({ op: 'editDocument', content, query, id: yaml ? 'yaml' : '' }));
  const reply = JSON.parse(await task) as EditorResult;
  if (reply.code || !reply.document) {
    throw new Error('未找到可用节点');
  }
  checkEditorInput(reply.document);
  return reply.document;
}

export function needsConversion(raw: string, doc: ProfileDocument): boolean {
  return !doc.rows.length || /"protocol"\s*:/.test(raw) && doc.rows.length === doc.unreadable.length;
}

export async function editableSource(raw: string): Promise<string> {
  const text = raw.trim();
  if (/^[ \t]*proxies[ \t]*:/m.test(text)) {
    return editorJson(text, '', true);
  }
  if (/^\{/.test(text) && !/"(?:outbounds|endpoints|proxies)"\s*:/.test(text)) {
    const single = JSON.parse(text) as Record<string, Object>;
    if (typeof single['type'] === 'string') {
      const endpoint = ['wireguard', 'openvpn-client', 'sstp-client'].includes(single['type'] as string);
      return endpoint ? JSON.stringify({ endpoints: [single] }) : JSON.stringify({ outbounds: [single] });
    }
  }
  return editorJson(text);
}

export async function appendNodes(current: ProfileDocument, body: string, input: string): Promise<string> {
  const raw = unwrapImport(input.trim());
  checkEditorInput(raw);
  let added = new ProfileDocument(raw);
  if (needsConversion(raw, added)) {
    added = new ProfileDocument(await editableSource(raw));
  }
  if (added.format === 'link') {
    // Validate URI input even when both sides are line lists.
    const parsed = await editorJson(raw);
    if (current.format !== 'link') {
      added = new ProfileDocument(parsed);
    }
  }
  let base = current;
  if (base.format !== added.format) {
    if (base.format !== 'json') {
      base = new ProfileDocument(await editorJson(body));
    }
    if (added.format !== 'json') {
      added = new ProfileDocument(await editorJson(raw));
    }
  }
  const result = base.append(added);
  checkEditorInput(result);
  return result;
}
