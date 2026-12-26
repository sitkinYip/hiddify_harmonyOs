// The native reader returns bounded plain-text, hyperlink, URI and HTML
// plain-text alternatives. Never interpret a file reference or HTML as a link.
export function profileText(values: string[]): string {
  for (const value of values) {
    const text = value.trim();
    if (text && !/^(?:file:|content:|datashare:|intent:|<\s*[a-z!])/i.test(text)) {
      return text;
    }
  }
  return '';
}

export function pasteError(code: number): string {
  switch (code) {
    case 201: return '未获得粘贴授权，请长按输入框粘贴';
    case -8: return '剪贴板内容超过 8 MiB';
    case 12900003:
    case 27787277: return '剪贴板正在使用，请稍后重试';
    default: return '未能读取剪贴板，请重新复制后重试';
  }
}
