// Imported links may contain credentials. Keep only aggregate counters and a
// known reason code. A filter is a user choice, not a parser failure.
export interface NodeOmissions {
  invalid: number;
  unsupported: number;
  dependent: number;
  filtered: number;
  reason?: string;
}

function count(value: number): number {
  return Number.isSafeInteger(value) && value > 0 ? value : 0;
}

function firstReason(reason?: string): string {
  switch (reason) {
    case 'unsupportedScheme': return '不支持该链接协议';
    case 'transport': return '不支持该传输方式';
    case 'invalidLink': return '链接格式或参数有误';
    case 'html': return '收到的是网页，请使用订阅链接';
    case 'nested': return '不支持嵌套订阅';
    case 'dependency': return '节点依赖缺失或形成循环';
    case 'hostKey': return '请提供经核实的服务器主机公钥';
    default: return '';
  }
}

export function skippedNodes(issues?: NodeOmissions): number {
  return issues ? issues.invalid + issues.unsupported + issues.dependent : 0;
}

// Construct a fresh object at both boundaries. Never persist a native error,
// the original link, a node name or an unrecognised reason from a newer core.
export function nodeOmissions(raw?: NodeOmissions): NodeOmissions | undefined {
  if (!raw) {
    return undefined;
  }
  const result: NodeOmissions = {
    invalid: count(raw.invalid), unsupported: count(raw.unsupported),
    dependent: count(raw.dependent), filtered: count(raw.filtered)
  };
  if (!skippedNodes(result) && !result.filtered) {
    return undefined;
  }
  if (skippedNodes(result) && firstReason(raw.reason)) {
    result.reason = raw.reason;
  }
  return result;
}

function categories(issues: NodeOmissions): string {
  const reasons: string[] = [];
  if (issues.invalid) {
    reasons.push('无法解析 ' + issues.invalid);
  }
  if (issues.unsupported) {
    reasons.push('协议或选项不支持 ' + issues.unsupported);
  }
  if (issues.dependent) {
    reasons.push('依赖其他节点 ' + issues.dependent);
  }
  return reasons.join('、');
}

export function nodeReport(usable: number, issues?: NodeOmissions, compact: boolean = false): string {
  let text = usable + ' 个节点';
  if (!issues) {
    return text;
  }
  const skipped = skippedNodes(issues);
  if (skipped) {
    text += '，跳过 ' + skipped + ' 个';
  }
  if (issues.filtered) {
    text += '，按规则筛除 ' + issues.filtered + ' 个';
  }
  if (skipped) {
    const first = firstReason(issues.reason);
    text += '\n' + (compact && first ? '首个问题 · ' + first : categories(issues));
    if (!compact && first) {
      text += '\n首个问题 · ' + first;
    }
  }
  return text;
}

export function parseFailure(code: number, raw: NodeOmissions, filtering: boolean): string {
  if (code === 18) {
    return '订阅过大，请将节点数减至 4096 个以内';
  }
  const issues = nodeOmissions(raw);
  const first = firstReason(raw.reason);
  if (code !== 13 && !issues) {
    return first || '无法解析订阅，请检查链接或配置格式';
  }
  const filtered = issues?.filtered || (filtering && raw.filtered === undefined);
  const title = filtered ? '筛选后没有可用节点，请调整条件' : '订阅中没有可用节点';
  if (!issues) {
    return first ? title + '，' + first : title;
  }
  const skipped = skippedNodes(issues);
  const counts = (skipped ? '跳过 ' + skipped + ' 个，' + categories(issues) : '') +
    (issues.filtered ? (skipped ? '，' : '') + '按规则筛除 ' + issues.filtered + ' 个' : '');
  return title + '\n' + counts + (first ? '\n首个问题 · ' + first : '');
}

export enum ProfileAccess {
  Login,
  Password,
  WrongPassword
}

// Only a trusted protocol handler can request credentials. The localized
// message is for display and may change without changing the action.
export class ProfileAccessError extends Error {
  readonly kind: ProfileAccess;

  constructor(kind: ProfileAccess) {
    super(kind === ProfileAccess.Login ? '订阅需要用户名和密码' :
      kind === ProfileAccess.Password ? '请使用服务商提供的解锁密码' :
        '解锁失败，请检查密码和应用密钥是否匹配');
    this.kind = kind;
  }
}

export function profileChallenge(error: Error, withLogin: boolean = false): string {
  if (!(error instanceof ProfileAccessError)) {
    return '';
  }
  return error.kind === ProfileAccess.Login ? 'auth' : withLogin ? 'both' : 'unlock';
}

// Never surface an unexpected system exception as an import result. Expected
// diagnostics are local Chinese strings, counters and a handful of units.
export function profileFailure(message: string, fallback: string): string {
  if (!message || typeof message !== 'string' || message.length > 180) {
    return fallback;
  }
  const local = message.replace(/HTTPS?|User-Agent| MB/g, '');
  return /[^\u4e00-\u9fff0-9 、，。·（）–\n]/.test(local) ? fallback : message;
}

// A display name comes from a document picker or external application. A
// decoded path, deep link or token must not become a result label.
export function importLabel(name: string, index: number): string {
  const title = name.trim();
  if (!title || /[\/\\@?&#%=:\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(title) ||
    /[a-zA-Z0-9_-]{32,}/.test(title)) {
    return '配置文件 ' + (index + 1);
  }
  return title.slice(0, 120);
}
