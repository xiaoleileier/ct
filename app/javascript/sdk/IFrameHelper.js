import Cookies from 'js-cookie';
import {
  addClasses,
  loadCSS,
  removeClasses,
  onLocationChangeListener,
  injectPreconnect,
} from './DOMHelpers';
import {
  widgetHolder,
  createBubbleHolder,
  createBubbleIcon,
  bubbleSVG,
  chatBubble,
  closeBubble,
  bubbleHolder,
  onClickChatBubble,
  onBubbleClick,
  setBubbleText,
  addUnreadClass,
  removeUnreadClass,
} from './bubbleHelpers';
import { isWidgetColorLighter } from 'shared/helpers/colorHelper';
import { dispatchWindowEvent } from 'shared/helpers/CustomEventHelper';
import {
  CHATWOOT_ERROR,
  CHATWOOT_POSTBACK,
  CHATWOOT_READY,
} from '../widget/constants/sdkEvents';
import { SET_USER_ERROR } from '../widget/constants/errorTypes';
import { getUserCookieName, setCookieWithDomain } from './cookieHelpers';
import {
  getAlertAudio,
  initOnEvents,
} from 'shared/helpers/AudioNotificationHelper';
import { isFlatWidgetStyle } from './settingsHelper';
import { popoutChatWindow } from '../widget/helpers/popoutHelper';

const conversationKey = () =>
  `cw_conversation_${window.$chatwoot.websiteToken}`;
const readCookie = () =>
  Cookies.get(conversationKey()) ||
  (window.chatwootSettings?.migrateLegacyCookie &&
    Cookies.get('cw_conversation'));
const report = event => {
  const { baseUrl, websiteToken } = window.$chatwoot;
  navigator.sendBeacon?.(
    `${baseUrl}/api/v1/widget/metrics`,
    new URLSearchParams({ website_token: websiteToken, event })
  );
};

const updateAuthCookie = (cookieContent, baseDomain = '') => {
  if (IFrameHelper.passiveReset) return;
  setCookieWithDomain(conversationKey(), cookieContent, { baseDomain });
};

const updateCampaignReadStatus = baseDomain => {
  const expireBy = new Date(Date.now() + 60 * 60 * 1000);
  setCookieWithDomain('cw_snooze_campaigns_till', Number(expireBy), {
    expires: expireBy,
    baseDomain,
  });
};

const colorKey = () => 'cw:color:' + window.$chatwoot.websiteToken;
const validColor = value => /^#(?:[a-f0-9]{3}|[a-f0-9]{6})$/i.test(value);
const initialColor = () => {
  try {
    const cached = localStorage.getItem(colorKey());
    if (validColor(cached)) return cached;
  } catch {
    // Storage may be blocked by the host browser.
  }
  const configured = window.chatwootSettings?.widgetColor;
  return validColor(configured) ? configured : undefined;
};

export const IFrameHelper = {
  getUrl({ baseUrl, websiteToken }) {
    return `${baseUrl}/widget?website_token=${websiteToken}`;
  },
  ensureWidget: () => {
    const sdk = window.$chatwoot;
    const { frame, frameWindow } = IFrameHelper;
    if (!document.body) {
      sdk.hasLoaded = false;
      return null;
    }
    if (!document.getElementById('cw-widget-styles')) loadCSS();
    if (!bubbleHolder.isConnected) {
      if (bubbleHolder.contains(chatBubble))
        document.body.appendChild(bubbleHolder);
      else IFrameHelper.initBubble(initialColor());
    }
    if (
      frame?.isConnected &&
      frameWindow &&
      frame.contentWindow === frameWindow &&
      frame.parentNode === widgetHolder
    )
      return frame;

    // Reuse the SDK and listeners, but require a fresh handshake for the new window.
    if (sdk.user && !IFrameHelper.pendingUser) {
      IFrameHelper.pendingUser = { identifier: sdk.identifier, user: sdk.user };
    }
    sdk.hasLoaded = false;
    IFrameHelper.reminderArmed = false;
    IFrameHelper.userFingerprint = null;
    window.clearTimeout(IFrameHelper.loadTimer);
    IFrameHelper.loadTimedOut = false;
    frame?.remove();
    IFrameHelper.createFrame(sdk);
    return IFrameHelper.frame;
  },
  watchMount: () => {
    if (!window.MutationObserver) return;
    let repairs = 0;
    let start = 0;
    const observer = new MutationObserver(() => {
      const { frame, frameWindow } = IFrameHelper;
      if (
        !window.document?.body ||
        (bubbleHolder.isConnected &&
          frame?.isConnected &&
          frame.contentWindow === frameWindow)
      )
        return;
      // Stop fighting sites that deliberately remove the launcher.
      const now = Date.now();
      if (now - start > 10000) {
        repairs = 0;
        start = now;
      }
      if (++repairs <= 3) IFrameHelper.ensureWidget();
    });
    IFrameHelper.observeMount = () => {
      observer.disconnect();
      [document.documentElement, document.body, widgetHolder].forEach(node =>
        observer.observe(node, { childList: true })
      );
    };
  },
  createFrame: ({ baseUrl, websiteToken, isOpen }) => {
    const mode = window.chatwootSettings?.loadMode;
    if (mode !== 'click') injectPreconnect(baseUrl);
    const iframe = document.createElement('iframe');
    const cwCookie = !IFrameHelper.passiveReset && readCookie();
    let widgetUrl = IFrameHelper.getUrl({ baseUrl, websiteToken });
    if (cwCookie) {
      widgetUrl = `${widgetUrl}&cw_conversation=${encodeURIComponent(cwCookie)}`;
    }
    iframe.allow =
      'camera;microphone;fullscreen;display-capture;picture-in-picture;clipboard-write;';
    iframe.id = 'chatwoot_live_chat_widget';
    iframe.style.visibility = 'hidden';

    let holderClassName = `woot-widget-holder woot--hide woot-elements--${window.$chatwoot.position}`;
    if (window.$chatwoot.hideMessageBubble) {
      holderClassName += ` woot-widget--without-bubble`;
    }
    if (isFlatWidgetStyle(window.$chatwoot.widgetStyle)) {
      holderClassName += ` woot-widget-holder--flat`;
    }

    addClasses(widgetHolder, holderClassName);
    widgetHolder.id = 'cw-widget-holder';
    widgetHolder.dataset.turboPermanent = true;
    const loadFrame = () => {
      if (
        iframe !== IFrameHelper.frame ||
        !iframe.isConnected ||
        iframe.hasAttribute('src')
      )
        return;
      iframe.src = widgetUrl;
      IFrameHelper.frameWindow = iframe.contentWindow;
      IFrameHelper.loadTimer = window.setTimeout(() => {
        if (
          window.$chatwoot.hasLoaded ||
          !iframe.isConnected ||
          iframe !== IFrameHelper.frame
        )
          return;
        IFrameHelper.loadTimedOut = true;
        report('timeout');
        dispatchWindowEvent({
          eventName: CHATWOOT_ERROR,
          data: { type: 'load_timeout' },
        });
        IFrameHelper.loadPendingFrame = () => {
          IFrameHelper.loadTimedOut = false;
          iframe.removeAttribute('src');
          loadFrame();
        };
      }, 15000);
    };
    widgetHolder.classList.toggle('woot--hide', !isOpen);
    widgetHolder.replaceChildren(iframe);
    if (!widgetHolder.isConnected) document.body.appendChild(widgetHolder);
    IFrameHelper.frame = iframe;
    IFrameHelper.frameWindow = iframe.contentWindow;
    if (!IFrameHelper.listening) {
      IFrameHelper.initPostMessageCommunication();
      IFrameHelper.initWindowSizeListener();
      IFrameHelper.preventDefaultScroll();
      IFrameHelper.watchMount();
      const warmUp = () => {
        if (
          window.chatwootSettings?.loadMode !== 'click' &&
          !IFrameHelper.passiveReset &&
          !IFrameHelper.loadTimedOut
        ) {
          IFrameHelper.loadPendingFrame?.();
        }
      };
      ['pointerenter', 'pointerdown', 'focusin'].forEach(event =>
        bubbleHolder.addEventListener(event, warmUp)
      );
      IFrameHelper.listening = true;
    }
    IFrameHelper.observeMount?.();
    IFrameHelper.loadPendingFrame = loadFrame;
    if (isOpen) {
      loadFrame();
      return;
    }
    if (mode === 'click' || IFrameHelper.passiveReset) return;
    if (
      mode === 'realtime' ||
      cwCookie ||
      Cookies.get('cw_conversation') ||
      !window.requestIdleCallback
    )
      loadFrame();
    else window.requestIdleCallback(loadFrame, { timeout: 250 });
  },
  getAppFrame: () =>
    IFrameHelper.frame?.isConnected ? IFrameHelper.frame : null,
  getBubbleHolder: () => document.getElementsByClassName('woot--bubble-holder'),
  sendMessage: (key, value) => {
    const element = IFrameHelper.ensureWidget();
    if (!element?.contentWindow) return;
    element.contentWindow.postMessage(
      `chatwoot-widget:${JSON.stringify({ event: key, ...value })}`,
      new URL(window.$chatwoot.baseUrl, window.location.href).origin
    );
  },
  initPostMessageCommunication: () => {
    window.addEventListener('message', e => {
      if (
        typeof e.data !== 'string' ||
        !e.data.startsWith('chatwoot-widget:') ||
        (e.origin &&
          e.origin !==
            new URL(window.$chatwoot.baseUrl, window.location.href).origin) ||
        !e.source ||
        e.source !== IFrameHelper.getAppFrame()?.contentWindow
      ) {
        return;
      }
      const message = JSON.parse(e.data.replace('chatwoot-widget:', ''));
      if (typeof IFrameHelper.events[message.event] === 'function') {
        IFrameHelper.events[message.event](message);
      }
    });
  },
  initWindowSizeListener: () => {
    if (!window.matchMedia) return;
    const mobile = window.matchMedia('(max-width: 668px)');
    if (mobile.addEventListener) {
      mobile.addEventListener('change', IFrameHelper.toggleCloseButton);
    } else {
      mobile.addListener(IFrameHelper.toggleCloseButton);
    }
  },
  preventDefaultScroll: () => {
    widgetHolder.addEventListener('wheel', event => {
      const deltaY = event.deltaY;
      const contentHeight = widgetHolder.scrollHeight;
      const visibleHeight = widgetHolder.offsetHeight;
      const scrollTop = widgetHolder.scrollTop;

      if (
        (scrollTop === 0 && deltaY < 0) ||
        (visibleHeight + scrollTop === contentHeight && deltaY > 0)
      ) {
        event.preventDefault();
      }
    });
  },

  setFrameHeightToFitContent: (extraHeight, isFixedHeight) => {
    const iframe = IFrameHelper.getAppFrame();
    const updatedIframeHeight = isFixedHeight ? `${extraHeight}px` : '100%';

    if (iframe)
      iframe.setAttribute('style', `height: ${updatedIframeHeight} !important`);
  },

  setupAudioListeners: () => {
    initOnEvents.forEach(event => {
      document.removeEventListener(event, IFrameHelper.setupAudioListeners);
    });
    getAlertAudio(window.$chatwoot.baseUrl, {
      type: 'widget',
      alertTone: 'ding',
    });
  },

  events: {
    // Reveal only the server-rendered placeholder. Identity and API calls still wait for loaded.
    widgetColorChanged: ({ widgetColor }) =>
      IFrameHelper.applyColor(widgetColor),
    skeletonReady: ({ widgetColor } = {}) => {
      IFrameHelper.applyColor(widgetColor);
      const iframe = IFrameHelper.getAppFrame();
      if (iframe) iframe.style.visibility = '';
    },
    loaded: message => {
      window.clearTimeout(IFrameHelper.loadTimer);
      if (!IFrameHelper.loadTimedOut) report('loaded');
      IFrameHelper.loadTimedOut = false;
      updateAuthCookie(message.config.authToken, window.$chatwoot.baseDomain);
      const campaignsSnoozedTill = Cookies.get('cw_snooze_campaigns_till');
      IFrameHelper.sendMessage('config-set', {
        identifying: Boolean(IFrameHelper.pendingUser),
        locale: window.$chatwoot.locale,
        position: window.$chatwoot.position,
        hideMessageBubble: window.$chatwoot.hideMessageBubble,
        showPopoutButton: window.$chatwoot.showPopoutButton,
        widgetStyle: window.$chatwoot.widgetStyle,
        darkMode: window.$chatwoot.darkMode,
        showUnreadMessagesDialog: window.$chatwoot.showUnreadMessagesDialog,
        campaignsSnoozedTill,
        welcomeTitle: window.$chatwoot.welcomeTitle,
        welcomeDescription: window.$chatwoot.welcomeDescription,
        availableMessage: window.$chatwoot.availableMessage,
        unavailableMessage: window.$chatwoot.unavailableMessage,
        enableFileUpload: window.$chatwoot.enableFileUpload,
        enableEmojiPicker: window.$chatwoot.enableEmojiPicker,
        enableEndConversation: window.$chatwoot.enableEndConversation,
      });
      if (!window.$chatwoot.hasLoaded) {
        IFrameHelper.loadPendingFrame = null;
        if (!IFrameHelper.locationListening) onLocationChangeListener();
        else
          IFrameHelper.events.onLocationChange({
            referrerURL: document.location.href,
            referrerHost: document.location.host,
          });
        IFrameHelper.locationListening = true;
        window.$chatwoot.hasLoaded = true;
      }
      IFrameHelper.onLoad({
        widgetColor: message.config.channelConfig.widgetColor,
      });
      IFrameHelper.toggleCloseButton();

      const { pendingUser, pendingAttributes } = IFrameHelper;
      if (pendingUser) {
        IFrameHelper.pendingUser = null;
        window.$chatwoot.setUser(pendingUser.identifier, pendingUser.user);
      }
      if (pendingAttributes) {
        IFrameHelper.pendingAttributes = null;
        window.$chatwoot.setCustomAttributes(pendingAttributes);
      }

      if (window.$chatwoot.isOpen) {
        IFrameHelper.events.onBubbleToggle(true);
      }

      window.playAudioAlert = () => {};
      initOnEvents.forEach(event => {
        document.addEventListener(event, IFrameHelper.setupAudioListeners, {
          once: true,
        });
      });

      if (!window.$chatwoot.resetTriggered) {
        dispatchWindowEvent({ eventName: CHATWOOT_READY });
      }
    },
    identityFailed: () => window.$chatwoot.reset(),
    diagnostic: ({ name }) => {
      if (['disconnected', 'reconnected', 'api_timeout'].includes(name))
        report(name);
    },
    error: ({ errorType, data }) => {
      dispatchWindowEvent({ eventName: CHATWOOT_ERROR, data: data });

      if (errorType === SET_USER_ERROR) {
        IFrameHelper.userFingerprint = null;
        Cookies.remove(getUserCookieName());
      }
    },
    onEvent({ eventIdentifier: eventName, data }) {
      dispatchWindowEvent({ eventName, data });
    },
    setBubbleLabel(message) {
      setBubbleText(window.$chatwoot.launcherTitle || message.label);
    },

    setAuthCookie({ data: { widgetAuthToken } }) {
      updateAuthCookie(widgetAuthToken, window.$chatwoot.baseDomain);
    },

    setCampaignReadOn() {
      updateCampaignReadStatus(window.$chatwoot.baseDomain);
    },

    postback(data) {
      dispatchWindowEvent({
        eventName: CHATWOOT_POSTBACK,
        data,
      });
    },

    toggleBubble: state => {
      let bubbleState = {};
      if (state === 'open') {
        bubbleState.toggleValue = true;
      } else if (state === 'close') {
        bubbleState.toggleValue = false;
      }

      onBubbleClick(bubbleState);
    },

    popoutChatWindow: ({ baseUrl, websiteToken, locale }) => {
      const cwCookie = readCookie();
      window.$chatwoot.toggle('close');
      popoutChatWindow(baseUrl, websiteToken, locale, cwCookie);
    },

    reminderArmed: ({ armed }) => {
      IFrameHelper.reminderArmed = armed === true && window.$chatwoot.isOpen;
    },
    closeWindow: () => {
      onBubbleClick({ toggleValue: false });
      removeUnreadClass();
    },

    onBubbleToggle: isOpen => {
      if (isOpen) IFrameHelper.ensureWidget();
      else IFrameHelper.reminderArmed = false;
      if (!window.$chatwoot.hasLoaded) {
        if (isOpen) IFrameHelper.loadPendingFrame?.();
        return;
      }
      IFrameHelper.sendMessage('toggle-open', { isOpen });
      if (isOpen) {
        IFrameHelper.pushEvent('webwidget.triggered');
      }
    },
    onLocationChange: ({ referrerURL, referrerHost }) => {
      IFrameHelper.sendMessage('change-url', {
        referrerURL,
        referrerHost,
      });
    },
    updateIframeHeight: message => {
      const { extraHeight = 0, isFixedHeight } = message;

      IFrameHelper.setFrameHeightToFitContent(extraHeight, isFixedHeight);
    },

    setUnreadMode: () => {
      addUnreadClass();
      onBubbleClick({ toggleValue: true });
    },

    resetUnreadMode: () => removeUnreadClass(),
    handleNotificationDot: event => {
      if (window.$chatwoot.hideMessageBubble) {
        return;
      }

      const bubbleElement = document.querySelector('.woot-widget-bubble');
      if (
        event.unreadMessageCount > 0 &&
        !bubbleElement.classList.contains('unread-notification')
      ) {
        addClasses(bubbleElement, 'unread-notification');
      } else if (event.unreadMessageCount === 0) {
        removeClasses(bubbleElement, 'unread-notification');
      }
    },

    closeChat: () => {
      onBubbleClick({ toggleValue: false });
    },

    playAudio: () => {
      window.playAudioAlert();
    },
  },
  pushEvent: eventName => {
    IFrameHelper.sendMessage('push-event', { eventName });
  },

  initBubble: (initialColor = '#1f93ff') => {
    if (IFrameHelper.getBubbleHolder().length) {
      return;
    }
    createBubbleHolder(window.$chatwoot.hideMessageBubble);

    let className = 'woot-widget-bubble';
    let closeBtnClassName = `woot-elements--${window.$chatwoot.position} woot-widget-bubble woot--close woot--hide`;

    if (isFlatWidgetStyle(window.$chatwoot.widgetStyle)) {
      className += ' woot-widget-bubble--flat';
      closeBtnClassName += ' woot-widget-bubble--flat';
    }

    if (isWidgetColorLighter(initialColor)) {
      className += ' woot-widget-bubble-color--lighter';
      closeBtnClassName += ' woot-widget-bubble-color--lighter';
    }

    const chatIcon = createBubbleIcon({
      className,
      path: bubbleSVG,
      target: chatBubble,
    });

    addClasses(closeBubble, closeBtnClassName);

    chatIcon.style.background = initialColor;
    closeBubble.style.background = initialColor;

    bubbleHolder.appendChild(chatIcon);
    bubbleHolder.appendChild(closeBubble);
    onClickChatBubble();
  },

  onLoad: ({ widgetColor }) => {
    const iframe = IFrameHelper.getAppFrame();
    if (iframe) {
      iframe.style.visibility = '';
      iframe.setAttribute('id', `chatwoot_live_chat_widget`);
    }

    if (!IFrameHelper.getBubbleHolder().length) {
      IFrameHelper.initBubble(widgetColor);
    }
    IFrameHelper.applyColor(widgetColor);
  },
  applyColor: color => {
    if (!validColor(color) || IFrameHelper.currentColor === color) return;
    IFrameHelper.currentColor = color;
    const lighter = isWidgetColorLighter(color);
    [chatBubble, closeBubble].forEach(button => {
      button.style.background = color;
      button.classList.toggle('woot-widget-bubble-color--lighter', lighter);
    });
    try {
      localStorage.setItem(colorKey(), color);
    } catch {
      // Color updates still work without persistent storage.
    }
  },
  toggleCloseButton: () => {
    let isMobile = false;
    if (window.matchMedia?.('(max-width: 668px)').matches) {
      isMobile = true;
    }
    IFrameHelper.sendMessage('toggle-close-button', { isMobile });
  },
};
