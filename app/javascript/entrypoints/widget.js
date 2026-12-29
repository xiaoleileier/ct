import { createApp, shallowReactive } from 'vue';
import { createI18n } from 'vue-i18n';

import VueDOMPurifyHTML from 'vue-dompurify-html';
import store from '../widget/store';
import App from '../widget/App.vue';
import ActionCableConnector from '../widget/helpers/actionCable';
import en from '../widget/i18n/locale/en.json';
import zhCN from '../widget/i18n/locale/zh_CN.json';
import supplement from '../widget/i18n/supplement/en.json';
import {
  initialWidgetLocale,
  normalizeWidgetLocale,
} from '../widget/helpers/widgetLocale';
import router from '../widget/router';
import { directive as onClickaway } from 'vue3-click-away';
import { domPurifyConfig } from '../shared/helpers/HTMLSanitizer';

import {
  startsWithPlus,
  isPhoneNumberValidWithDialCode,
} from 'shared/helpers/Validators';

window.chatwootWebChannel = shallowReactive(window.chatwootWebChannel);
const initialLocale = initialWidgetLocale(
  window.chatwootWebChannel.locale,
  navigator.language
);
const i18n = createI18n({
  legacy: false, // https://github.com/intlify/vue-i18n/issues/1902
  locale: normalizeWidgetLocale(initialLocale) === 'zh_CN' ? 'zh_CN' : 'en',
  fallbackLocale: 'en',
  messages: { en, zh_CN: { ...zhCN, ...supplement.zh_CN } },
});

const app = createApp(App);
app.use(i18n);
app.use(store);
let formKitInstalled = false;
router.beforeEach(async to => {
  if (to.name !== 'prechat-form' || formKitInstalled) return;

  const [{ plugin, defaultConfig }] = await Promise.all([
    import('@formkit/vue'),
    import('../widget/views/PreChatForm.vue'),
  ]);
  app.use(
    plugin,
    defaultConfig({
      rules: {
        startsWithPlus: ({ value }) => startsWithPlus(value),
        isValidPhoneNumber: ({ value }) =>
          isPhoneNumberValidWithDialCode(value),
      },
    })
  );

  formKitInstalled = true;
});
app.use(router);
app.use(VueDOMPurifyHTML, domPurifyConfig);
app.directive('on-clickaway', onClickaway);

window.WOOT_WIDGET = app.mount('#app');
window.actionCable = new ActionCableConnector(
  window.WOOT_WIDGET,
  window.chatwootPubsubToken
);
