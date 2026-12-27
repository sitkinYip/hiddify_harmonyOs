import { displaySize } from './HdyProfileCard';
import { useEnglish } from '../settings/Experience';

export function rate(value: number, language?: string): string {
  if (value >= 0) {
    return value > 0 ? displaySize(value) + '/s' : '—';
  }
  const english = useEnglish(language ?? AppStorage.get<string>('hdyLanguage') ?? 'system');
  switch (value) {
    case -3: return english ? 'Queued' : '排队中';
    case -2: return english ? 'Testing' : '测速中';
    case -1: return english ? 'Failed' : '失败';
    default: return '—';
  }
}

export function pairRate(download?: number, upload?: number, language?: string): string {
  return '↓ ' + rate(download ?? 0, language) + '   ↑ ' + rate(upload ?? 0, language);
}
