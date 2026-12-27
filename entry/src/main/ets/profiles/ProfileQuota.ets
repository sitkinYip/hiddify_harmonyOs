import { Usage } from './Subscription';

export function noQuotaLimit(data: Usage): boolean {
  return data.unlimited === true || data.total > 10 * 1099511627776;
}

export function quotaWarning(data: Usage, now: number): boolean {
  return (data.expire > 0 && data.expire * 1000 <= now) ||
    (!noQuotaLimit(data) && data.total > 0 && data.upload + data.download >= data.total);
}

export function quotaStatus(data: Usage, now: number, english: boolean = false): string {
  if (quotaWarning(data, now)) {
    if (data.expire > 0 && data.expire * 1000 <= now) {
      return english ? 'Expired' : '已过期';
    }
    return english ? 'Data limit reached' : '流量已用尽';
  }
  if (!data.expire && !data.total && !data.unlimited) {
    return '';
  }
  const days = Math.floor((data.expire * 1000 - now) / 86400000);
  if (!data.expire || days > 365) {
    if (english) {
      return data.expire ? 'Over a year left' : 'No expiry';
    }
    return '长期有效';
  }
  if (english) {
    return days > 0 ? days + (days === 1 ? ' day left' : ' days left') : 'Less than a day left';
  }
  return days > 0 ? '剩余 ' + days + ' 天' : '不足 1 天';
}

export function updatedAgo(time: number, now: number, english: boolean = false): string {
  if (time <= 0) {
    return '';
  }
  const minutes = Math.floor((now - time) / 60000);
  if (minutes < 1) {
    return english ? 'Just now' : '刚刚';
  }
  if (minutes < 60) {
    return minutes + (english ? ' min ago' : ' 分钟前');
  }
  if (minutes < 1440) {
    return Math.floor(minutes / 60) + (english ? ' hr ago' : ' 小时前');
  }
  const days = Math.floor(minutes / 1440);
  return english ? days + (days === 1 ? ' day ago' : ' days ago') : days + ' 天前';
}
