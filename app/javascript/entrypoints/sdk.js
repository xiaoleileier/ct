import Cookies from 'js-cookie';
import { IFrameHelper } from '../sdk/IFrameHelper';
import {
  getBubbleView,
  getDarkMode,
  getWidgetStyle,
} from '../sdk/settingsHelper';
import {
  computeHashForUserData,
  getUserCookieName,
  hasUserKeys,
} from '../sdk/cookieHelpers';
import {
  addClasses,
  removeClasses,
  restoreWidgetInDOM,
} from '../sdk/DOMHelpers';
import { SDK_SET_BUBBLE_VISIBILITY } from 'shared/constants/sharedFrameEvents';

const runSDK = ({ baseUrl, websiteToken }) => {
  if (!document.body) {
    // A deferred host bundle can hold DOMContentLoaded long after <body> exists.
    let observer;
    const mount = () => {
      if (!document.body) return;
      observer?.disconnect();
      document.removeEventListener('DOMContentLoaded', mount);
      runSDK({ baseUrl, websiteToken });
    };
    if (window.MutationObserver && document.documentElement) {
      observer = new MutationObserver(mount);
      observer.observe(document.documentElement, { childList: true });
    }
    document.addEventListener('DOMContentLoaded', mount, { once: true });
    return;
  }

  const existing = window.$chatwoot;
  if (existing) {
    if (
      existing.websiteToken === websiteToken &&
      existing.baseUrl === baseUrl
    ) {
      existing.ensureWidget?.();
    }
    return;
  }

  // if this is a Rails Turbo app
  document.addEventListener('turbo:before-render', event => {
    // when morphing the page, this typically happens on reload like events
    // say you update a "Customer" on a form and it reloads the page
    // We have already added data-turbo-permananent to true. This
    // will ensure that the widget it preserved
    // Read more about morphing here: https://turbo.hotwired.dev/handbook/page_refreshes#morphing
    // and peristing elements here: https://turbo.hotwired.dev/handbook/building#persisting-elements-across-page-loads
    if (event.detail.renderMethod === 'morph') return;

    restoreWidgetInDOM(event.detail.newBody);
  });

  if (window.Turbolinks) {
    document.addEventListener('turbolinks:before-render', event => {
      restoreWidgetInDOM(event.data.newBody);
    });
  }

  // if this is an astro app
  document.addEventListener('astro:before-swap', event =>
    restoreWidgetInDOM(event.newDocument.body)
  );

  const chatwootSettings = window.chatwootSettings || {};
  let locale = chatwootSettings.locale;
  let baseDomain = chatwootSettings.baseDomain;

  if (chatwootSettings.useBrowserLanguage) {
    locale = window.navigator.language.replace('-', '_');
  }

  let sessionChannel;
  try {
    sessionChannel = new window.BroadcastChannel(`cw:${websiteToken}`);
    sessionChannel.onmessage = ({ data }) => {
      if (data === 'reset') window.$chatwoot.reset(false);
    };
  } catch {
    // Storage may be disabled in embedded browsers.
  }
  window.$chatwoot = {
    baseUrl,
    baseDomain,
    hasLoaded: false,
    hideMessageBubble: chatwootSettings.hideMessageBubble || false,
    isOpen: false,
    position: chatwootSettings.position === 'left' ? 'left' : 'right',
    websiteToken,
    locale,
    useBrowserLanguage: chatwootSettings.useBrowserLanguage || false,
    type: getBubbleView(chatwootSettings.type),
    launcherTitle: chatwootSettings.launcherTitle || '',
    showPopoutButton: chatwootSettings.showPopoutButton || false,
    showUnreadMessagesDialog: chatwootSettings.showUnreadMessagesDialog ?? true,
    widgetStyle: getWidgetStyle(chatwootSettings.widgetStyle) || 'standard',
    resetTriggered: false,
    darkMode: getDarkMode(chatwootSettings.darkMode),
    welcomeTitle: chatwootSettings.welcomeTitle || '',
    welcomeDescription: chatwootSettings.welcomeDescription || '',
    availableMessage: chatwootSettings.availableMessage || '',
    unavailableMessage: chatwootSettings.unavailableMessage || '',
    enableFileUpload: chatwootSettings.enableFileUpload ?? true,
    enableEmojiPicker: chatwootSettings.enableEmojiPicker ?? true,
    enableEndConversation: chatwootSettings.enableEndConversation ?? true,

    ensureWidget: IFrameHelper.ensureWidget,
    toggle(state) {
      IFrameHelper.ensureWidget();
      IFrameHelper.events.toggleBubble(state);
    },

    toggleBubbleVisibility(visibility) {
      if (!IFrameHelper.ensureWidget()) return;
      let widgetElm = document.querySelector('.woot--bubble-holder');
      let widgetHolder = document.querySelector('.woot-widget-holder');
      if (visibility === 'hide') {
        addClasses(widgetHolder, 'woot-widget--without-bubble');
        addClasses(widgetElm, 'woot-hidden');
        window.$chatwoot.hideMessageBubble = true;
      } else if (visibility === 'show') {
        removeClasses(widgetElm, 'woot-hidden');
        removeClasses(widgetHolder, 'woot-widget--without-bubble');
        window.$chatwoot.hideMessageBubble = false;
      }
      IFrameHelper.sendMessage(SDK_SET_BUBBLE_VISIBILITY, {
        hideMessageBubble: window.$chatwoot.hideMessageBubble,
      });
    },

    popoutChatWindow() {
      IFrameHelper.events.popoutChatWindow({
        baseUrl: window.$chatwoot.baseUrl,
        websiteToken: window.$chatwoot.websiteToken,
        locale,
      });
    },

    setUser(identifier, user) {
      if (typeof identifier !== 'string' && typeof identifier !== 'number') {
        throw new Error('Identifier should be a string or a number');
      }

      if (!hasUserKeys(user)) {
        throw new Error(
          'User object should have one of the keys [avatar_url, email, name]'
        );
      }

      if (
        window.$chatwoot.identifier != null &&
        String(window.$chatwoot.identifier) !== String(identifier)
      ) {
        window.$chatwoot.reset();
      }
      IFrameHelper.ensureWidget();
      if (!window.$chatwoot.hasLoaded) {
        const { pendingUser } = IFrameHelper;
        if (pendingUser && pendingUser.identifier !== identifier) {
          IFrameHelper.pendingAttributes = null;
        }
        IFrameHelper.pendingUser = { identifier, user };
        return;
      }

      const fingerprint = computeHashForUserData({ identifier, user });
      if (IFrameHelper.userFingerprint === fingerprint) return;
      IFrameHelper.userFingerprint = fingerprint;
      window.$chatwoot.identifier = identifier;
      window.$chatwoot.user = user;
      IFrameHelper.sendMessage('set-user', { identifier, user });
    },

    setCustomAttributes(customAttributes = {}) {
      if (!customAttributes || !Object.keys(customAttributes).length) {
        throw new Error('Custom attributes should have atleast one key');
      }
      IFrameHelper.ensureWidget();
      if (!window.$chatwoot.hasLoaded) {
        IFrameHelper.pendingAttributes = {
          ...IFrameHelper.pendingAttributes,
          ...customAttributes,
        };
        return;
      }
      IFrameHelper.sendMessage('set-custom-attributes', { customAttributes });
    },

    deleteCustomAttribute(customAttribute = '') {
      if (!customAttribute) {
        throw new Error('Custom attribute is required');
      } else {
        IFrameHelper.sendMessage('delete-custom-attribute', {
          customAttribute,
        });
      }
    },

    setConversationCustomAttributes(customAttributes = {}) {
      if (!customAttributes || !Object.keys(customAttributes).length) {
        throw new Error('Custom attributes should have atleast one key');
      } else {
        IFrameHelper.sendMessage('set-conversation-custom-attributes', {
          customAttributes,
        });
      }
    },

    deleteConversationCustomAttribute(customAttribute = '') {
      if (!customAttribute) {
        throw new Error('Custom attribute is required');
      } else {
        IFrameHelper.sendMessage('delete-conversation-custom-attribute', {
          customAttribute,
        });
      }
    },

    setLabel(label = '') {
      IFrameHelper.sendMessage('set-label', { label });
    },

    removeLabel(label = '') {
      IFrameHelper.sendMessage('remove-label', { label });
    },

    setLocale(localeToBeUsed = 'en') {
      IFrameHelper.sendMessage('set-locale', { locale: localeToBeUsed });
    },

    setColorScheme(darkMode = 'light') {
      IFrameHelper.sendMessage('set-color-scheme', {
        darkMode: getDarkMode(darkMode),
      });
    },

    reset(notify = true) {
      if (notify) sessionChannel?.postMessage('reset');
      if (window.$chatwoot.isOpen) {
        IFrameHelper.events.toggleBubble();
      }

      IFrameHelper.pendingUser = null;
      IFrameHelper.pendingAttributes = null;
      window.$chatwoot.user = null;
      window.$chatwoot.identifier = null;
      IFrameHelper.userFingerprint = null;
      window.$chatwoot.hasLoaded = false;
      IFrameHelper.passiveReset = !notify;
      if (notify)
        [
          'cw_conversation',
          getUserCookieName(),
          `cw_conversation_${websiteToken}`,
        ].forEach(name => {
          Cookies.remove(name);
          if (baseDomain) Cookies.remove(name, { domain: baseDomain });
        });

      window.$chatwoot.resetTriggered = true;
      IFrameHelper.frame?.remove();
      IFrameHelper.ensureWidget();
      if (notify) IFrameHelper.loadPendingFrame?.();
    },
  };

  IFrameHelper.ensureWidget();
};

window.chatwootSDK = {
  run: runSDK,
};
