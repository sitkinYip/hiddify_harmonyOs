export function parentSection(section: string, quick: boolean = false): string {
  if (section === 'cards') {
    return 'general';
  }
  if (section === 'feedback') {
    return 'about';
  }
  if (section === 'proxyLocal' || section === 'proxyLan') {
    return quick ? '' : 'inbound';
  }
  if (section === 'chainProfile' || section === 'chainNode') {
    return 'chain';
  }
  if (['rule', 'sets', 'library', 'group', 'exchange'].includes(section) || (!quick && section === 'apps')) {
    return 'routing';
  }
  if (section === 'test' || section === 'filterNet') {
    return 'advanced';
  }
  return '';
}

// A shortcut may open a nested destination without its parent on screen.
// Keep existing ancestors mounted so each Scroll/List retains its own viewport.
export function syncSettingsPath(stack: NavPathStack, section: string, quick: boolean, animate: boolean): void {
  const current = stack.getAllPathName();
  const target: string[] = [];
  let page = section;
  while (page) {
    target.unshift(page);
    // Quick settings has both a direct Apps entry and one inside Routing.
    page = quick && page === 'apps' && current[0] === 'routing' ? 'routing' : parentSection(page, quick);
  }
  let common = 0;
  while (common < current.length && current[common] === target[common]) {
    common++;
  }
  if (common < current.length) {
    if (common === 0) {
      stack.clear(animate && !target.length);
    } else {
      stack.popToIndex(common - 1, animate && common === target.length);
    }
  }
  for (let i = common; i < target.length; i++) {
    stack.pushPathByName(target[i], undefined, animate && i === target.length - 1);
  }
}
