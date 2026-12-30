import BaseActionCableConnector from '../../shared/helpers/BaseActionCableConnector';
import { playNewMessageNotificationInWidget } from 'widget/helpers/WidgetAudioNotificationHelper';
import {
  ON_AGENT_MESSAGE_RECEIVED,
  ON_HISTORY_CHANGED,
} from '../constants/widgetBusEvents';
import { IFrameHelper } from 'widget/helpers/utils';
import { shouldTriggerMessageUpdateEvent } from './IframeEventHelper';
import { MESSAGE_TYPE } from './constants';
import { CHATWOOT_ON_MESSAGE } from '../constants/sdkEvents';
import { emitter } from '../../shared/helpers/mitt';

class ActionCableConnector extends BaseActionCableConnector {
  constructor(app, pubsubToken) {
    super(app, pubsubToken);
    this.isAValidEvent = () => !this.disposed && !this.app.identifying;
    this.events = {
      'captain.preview': this.onCaptainPreview,
      'message.created': this.onMessageCreated,
      'message.updated': this.onMessageUpdated,
      'conversation.typing_on': this.onTypingOn,
      'conversation.typing_off': this.onTypingOff,
      'conversation.status_changed': this.onStatusChange,
      'conversation.created': this.onConversationCreated,
      'presence.update': this.onPresenceUpdate,
      'widget.settings_changed': this.onWidgetSettings,
      'contact.merged': this.onContactMerge,
    };
  }

  presenceInterval() {
    return document.hidden ? 60000 : 20000;
  }

  get activeConversationId() {
    return this.app.$store.getters[
      'conversationAttributes/getConversationParams'
    ].id;
  }

  isOtherConversation(id) {
    return this.activeConversationId && id !== this.activeConversationId;
  }

  onCaptainPreview = data => {
    if (data.id === this.activeConversationId)
      emitter.emit('captain.preview', data);
  };

  onDisconnected = () => {
    emitter.emit('captain.preview', null);
    IFrameHelper.sendMessage({ event: 'diagnostic', name: 'disconnected' });
    this.setLastMessageId();
  };

  onWidgetSettings = settings => {
    const previous = window.chatwootWebChannel.widgetProfileFields;
    Object.assign(window.chatwootWebChannel, settings);
    if (
      JSON.stringify(previous) !== JSON.stringify(settings.widgetProfileFields)
    ) {
      this.app.$store.dispatch('contacts/reloadProfile');
    }
    const { widgetColor } = settings;
    this.app.$store.dispatch('appConfig/setWidgetColor', widgetColor);
    IFrameHelper.sendMessage({ event: 'widgetColorChanged', widgetColor });
  };

  onReconnect = () => {
    this.subscription.perform('refresh_widget_settings');
    IFrameHelper.sendMessage({ event: 'diagnostic', name: 'reconnected' });
    this.syncLatestMessages();
    emitter.emit(ON_HISTORY_CHANGED);
  };

  setLastMessageId = () => {
    this.app.$store.dispatch('conversation/setLastMessageId');
  };

  syncLatestMessages = () => {
    this.app.$store.dispatch('conversation/syncLatestMessages');
  };

  onStatusChange = data => {
    emitter.emit(ON_HISTORY_CHANGED);
    if (this.isOtherConversation(data.id)) return;
    if (data.status === 'resolved') {
      this.app.$store.dispatch('campaign/resetCampaign');
    }
    this.app.$store.dispatch('conversationAttributes/update', data);
  };

  onMessageCreated = data => {
    emitter.emit(ON_HISTORY_CHANGED, data);
    if (this.isOtherConversation(data.conversation_id)) {
      if (data.message_type === MESSAGE_TYPE.OUTGOING) {
        IFrameHelper.sendMessage({
          event: 'handleNotificationDot',
          unreadMessageCount: 1,
        });
      }
      return;
    }

    this.app.$store
      .dispatch('conversation/addOrUpdateMessage', data)
      .then(() => emitter.emit(ON_AGENT_MESSAGE_RECEIVED));

    IFrameHelper.sendMessage({
      event: 'onEvent',
      eventIdentifier: CHATWOOT_ON_MESSAGE,
      data,
    });
    if (data.sender_type === 'User') {
      playNewMessageNotificationInWidget();
    }
  };

  onMessageUpdated = data => {
    emitter.emit(ON_HISTORY_CHANGED);
    if (this.isOtherConversation(data.conversation_id)) {
      return;
    }

    if (shouldTriggerMessageUpdateEvent(data)) {
      IFrameHelper.sendMessage({
        event: 'onEvent',
        eventIdentifier: CHATWOOT_ON_MESSAGE,
        data,
      });
    }

    this.app.$store.dispatch('conversation/addOrUpdateMessage', data);
  };

  onConversationCreated = () => {
    emitter.emit(ON_HISTORY_CHANGED);
    if (this.activeConversationId) return;
    this.app.$store.dispatch('conversationAttributes/getAttributes');
  };

  onPresenceUpdate = data => {
    this.app.$store.dispatch('agent/updatePresence', data.users);
  };

  refreshConnector(pubsubToken) {
    if (!pubsubToken || window.chatwootPubsubToken === pubsubToken) return;
    this.clearTimer();
    this.isAValidEvent = () => !this.disposed && !this.app.identifying;
    this.events = {};
    this.disconnect();
    window.chatwootPubsubToken = pubsubToken;
    window.actionCable = new ActionCableConnector(this.app, pubsubToken);
  }

  onContactMerge = data => {
    const { pubsub_token: pubsubToken } = data;
    this.refreshConnector(pubsubToken);
  };

  onTypingOn = data => {
    const isUserTypingOnAnotherConversation =
      data.conversation && data.conversation.id !== this.activeConversationId;

    if (isUserTypingOnAnotherConversation || data.is_private) {
      return;
    }
    this.clearTimer();
    this.app.$store.dispatch('conversation/toggleAgentTyping', {
      status: 'on',
    });
    this.initTimer();
  };

  onTypingOff = data => {
    if (data?.conversation && this.isOtherConversation(data.conversation.id))
      return;
    this.clearTimer();
    this.app.$store.dispatch('conversation/toggleAgentTyping', {
      status: 'off',
    });
  };

  clearTimer = () => {
    if (this.CancelTyping) {
      clearTimeout(this.CancelTyping);
      this.CancelTyping = null;
    }
  };

  initTimer = () => {
    // Turn off typing automatically after 30 seconds
    this.CancelTyping = setTimeout(() => {
      this.onTypingOff();
    }, 30000);
  };
}

export default ActionCableConnector;
