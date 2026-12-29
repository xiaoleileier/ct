export function normalizeWidgetLocale(value) {
  const code = String(value || '')
    .replaceAll('-', '_')
    .toLowerCase();
  if (!/^zh(_|$)/.test(code)) return code;
  return /_(hant|tw|hk|mo)(_|$)/.test(code) ? 'zh_TW' : 'zh_CN';
}

export function initialWidgetLocale(account, browser) {
  const preferred = normalizeWidgetLocale(browser);
  const configured = normalizeWidgetLocale(account);
  if ((!configured || configured === 'en') && preferred.startsWith('zh_')) {
    return preferred;
  }
  return account || 'en';
}
