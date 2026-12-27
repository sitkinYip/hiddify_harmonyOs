// The encrypted settings store does not own these ArkUI preferences.
// Keep registration and explicit reset in sync without clearing AppStorage.
const PREFERENCES: PersistPropsOptions[] = [
  { key: 'hdyProfileOrder', defaultValue: 'newest' },
  { key: 'hdyGithubMirror', defaultValue: '' },
  { key: 'hdyLanguage', defaultValue: 'system' },
  { key: 'hdyAutoUpdate', defaultValue: false },
  { key: 'hdyBetaUpdate', defaultValue: false },
  { key: 'hdyReleaseChecked', defaultValue: 0 },
  { key: 'hdyIgnoredRelease', defaultValue: '' },
  { key: 'hdyFlagStyle', defaultValue: 'bubble' },
  { key: 'hdyNodeSort', defaultValue: 2 },
  { key: 'hdyHideInvalid', defaultValue: false },
  { key: 'hdyNodeSignal', defaultValue: false },
  { key: 'hdySpeedDirection', defaultValue: 'upload' },
  { key: 'hdySpeedSize', defaultValue: 1 },
  { key: 'hdySpeedLimit', defaultValue: 20 }
];

export function registerPreferences(): void {
  PersistentStorage.persistProps(PREFERENCES);
  // Completing onboarding is installation state, not a setting.
  PersistentStorage.persistProp('hdyIntroDone', false);
}

export function resetPreferences(): void {
  for (const pref of PREFERENCES) {
    AppStorage.setOrCreate(pref.key, pref.defaultValue);
  }
  AppStorage.setOrCreate<string>('hdyReleaseResult', '');
}
