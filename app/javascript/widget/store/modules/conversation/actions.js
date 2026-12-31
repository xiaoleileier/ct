import {
  createConversationAPI,
  sendMessageAPI,
  getMessagesAPI,
  sendAttachmentAPI,
  toggleTyping,
  setUserLastSeenAt,
  toggleStatus,
  setCustomAttributes,
  deleteCustomAttribute,
} from 'widget/api/conversation';

import { ON_CONVERSATION_CREATED } from 'widget/constants/widgetBusEvents';
import { createTemporaryMessage, getNonDeletedMessages } from './helpers';
import { emitter } from 'shared/helpers/mitt';
import {
  SET_CONVERSATION_ATTRIBUTES,
  CLEAR_CONVERSATION_ATTRIBUTES,
} from '../../types';

// Clearing a thread replaces its meta object. Ignore late responses from the previous thread.
const setAttributes = (commit, conversation) => {
  commit(
    `conversationAttributes/${SET_CONVERSATION_ATTRIBUTES}`,
    conversation,
    { root: true }
  );
};

export const actions = {
  openConversation: async ({ state, commit }, conversationId) => {
    const current = state.meta;
    const { data } = await getMessagesAPI({ conversationId });
    if (current !== state.meta || data.meta.id !== conversationId) return false;
    commit('clearConversations');
    setAttributes(commit, data.meta);
    commit('setMetaUserLastSeenAt', data.meta.contact_last_seen_at);
    commit(
      'setMessagesInConversation',
      getNonDeletedMessages({ messages: data.payload })
    );
    return true;
  },
  createConversation: async ({ state, commit }, params) => {
    const current = state?.meta;
    if (state?.uiFlags?.isCreating) return;
    commit('setConversationUIFlag', { isCreating: true });
    try {
      const { data } = await createConversationAPI(params);
      if (current !== state?.meta) return;
      if (data.id) {
        commit('clearConversations');
        setAttributes(commit, data);
      }
      const { messages } = data;
      if (messages?.length > 1) {
        commit(
          'setMessagesInConversation',
          getNonDeletedMessages({ messages })
        );
      } else {
        commit('pushMessageToConversation', messages?.[0] || {});
      }
      // Emit event to notify that conversation is created and show the chat screen
      emitter.emit(ON_CONVERSATION_CREATED);
      return true;
    } catch (error) {
      if (current === state?.meta)
        commit('setConversationUIFlag', { createFailed: true });
    } finally {
      commit('setConversationUIFlag', { isCreating: false });
    }
  },
  retryOffline: async ({ state, rootState, dispatch }) => {
    const current = state.meta;
    const token = window.authToken;
    const thread = rootState.conversationAttributes.id;
    if (!thread || !token) return;
    const pending = Object.values(state.conversations)
      .filter(item => item.offline && item.status === 'failed')
      .sort((a, b) => a.created_at - b.created_at);
    for (const message of pending) {
      if (
        current !== state.meta ||
        thread !== rootState.conversationAttributes.id ||
        token !== window.authToken ||
        !navigator.onLine
      )
        break;
      if (state.conversations[message.id] !== message) continue;
      await dispatch('retryMessage', message);
    }
  },
  retryMessage: ({ dispatch }, message) =>
    message.retryUpload
      ? dispatch('sendAttachment', message.retryUpload)
      : dispatch('sendMessageWithData', message),
  sendMessage: async ({ dispatch }, params) => {
    const { content, replyTo } = params;
    const message = createTemporaryMessage({ content, replyTo });
    return dispatch('sendMessageWithData', message);
  },
  sendMessageWithData: async ({ state, commit, rootState }, message) => {
    const current = state?.meta;
    const { id, content, replyTo, meta = {} } = message;

    if (state?.conversations?.[id]?.status === 'in_progress') return;
    commit('pushMessageToConversation', { ...message, status: 'in_progress' });
    commit('updateMessageMeta', { id, meta: { ...meta, error: '' } });
    try {
      const { data } = await sendMessageAPI(content, replyTo, id);
      if (current !== state?.meta) return;

      if (
        data.conversation_id &&
        rootState &&
        !rootState.conversationAttributes.id
      )
        setAttributes(commit, {
          id: data.conversation_id,
          status: data.conversation_status,
        });
      commit('pushMessageToConversation', { ...data, status: 'sent' });
    } catch (error) {
      if (current !== state?.meta) return;
      if (state?.conversations && !state.conversations[id]) return;
      commit('pushMessageToConversation', {
        ...message,
        status: 'failed',
        ...(!navigator.onLine && { offline: true }),
      });
      commit('updateMessageMeta', {
        id,
        meta: { ...meta, error: '' },
      });
    }
  },

  setLastMessageId: async ({ commit }) => {
    commit('setLastMessageId');
  },

  sendAttachment: async ({ state, commit, rootState }, params) => {
    const current = state?.meta;
    const {
      attachment: { thumbUrl, fileType },
      meta = {},
    } = params;
    const attachment = {
      thumb_url: thumbUrl,
      data_url: thumbUrl,
      file_type: fileType,
      status: 'in_progress',
    };
    const tempMessage = createTemporaryMessage({
      attachments: [attachment],
      replyTo: params.replyTo,
    });
    if (state?.conversations?.[params.echoId]?.status === 'in_progress') return;
    if (params.echoId) tempMessage.id = params.echoId;
    const upload = { ...params, echoId: tempMessage.id };
    commit('pushMessageToConversation', tempMessage);
    try {
      const { data } = await sendAttachmentAPI(upload);
      if (thumbUrl?.startsWith('blob:')) URL.revokeObjectURL(thumbUrl);
      if (current !== state?.meta) return;
      commit('updateAttachmentMessageStatus', {
        message: data,
        tempId: tempMessage.id,
      });
      if (
        data.conversation_id &&
        rootState &&
        !rootState.conversationAttributes.id
      )
        setAttributes(commit, {
          id: data.conversation_id,
          status: data.conversation_status,
        });
      commit('pushMessageToConversation', { ...data, status: 'sent' });
    } catch (error) {
      if (
        current !== state?.meta ||
        (state?.conversations && !state.conversations[tempMessage.id])
      ) {
        if (thumbUrl?.startsWith('blob:')) URL.revokeObjectURL(thumbUrl);
        return;
      }
      commit('pushMessageToConversation', {
        ...tempMessage,
        status: 'failed',
        retryUpload: upload,
        offline: !navigator.onLine,
      });
      commit('updateMessageMeta', {
        id: tempMessage.id,
        meta: { ...meta, error: '' },
      });
      // Show error
    }
  },
  fetchOldConversations: async ({ state, commit }, { before } = {}) => {
    const current = state?.meta;
    try {
      commit('setConversationListLoading', true);
      const {
        data: { payload, meta },
      } = await getMessagesAPI({ before });
      if (current !== state?.meta) return;
      if (!before && meta.id) setAttributes(commit, meta);
      const { contact_last_seen_at: lastSeen } = meta;
      const formattedMessages = getNonDeletedMessages({ messages: payload });
      commit('conversation/setMetaUserLastSeenAt', lastSeen, { root: true });
      commit('setMessagesInConversation', formattedMessages);
      commit('setConversationListLoading', false);
    } catch (error) {
      if (current !== state?.meta) return;
      commit('setConversationListLoading', false);
    }
  },

  syncLatestMessages: async ({ state, commit }) => {
    try {
      const { lastMessageId, conversations } = state;

      const {
        data: { payload, meta },
      } = await getMessagesAPI({ after: lastMessageId });
      if (conversations !== state.conversations) return;

      const { contact_last_seen_at: lastSeen } = meta;
      const formattedMessages = getNonDeletedMessages({ messages: payload });
      const missingMessages = formattedMessages.filter(
        message => conversations?.[message.id] === undefined
      );
      if (!missingMessages.length) return;
      missingMessages.forEach(message => {
        if (message.source_id?.startsWith('widget:'))
          delete conversations[message.source_id.slice(7)];
        conversations[message.id] = message;
      });
      // Sort conversation messages by created_at
      const updatedConversation = Object.fromEntries(
        Object.entries(conversations).sort(
          (a, b) => a[1].created_at - b[1].created_at
        )
      );
      commit('conversation/setMetaUserLastSeenAt', lastSeen, { root: true });
      commit('setMissingMessagesInConversation', updatedConversation);
    } catch (error) {
      // IgnoreError
    }
  },

  clearConversations: ({ commit }) => {
    commit(`conversationAttributes/${CLEAR_CONVERSATION_ATTRIBUTES}`, null, {
      root: true,
    });
    commit('clearConversations');
  },

  addOrUpdateMessage: async ({ commit }, data) => {
    const { id, content_attributes } = data;
    if (content_attributes && content_attributes.deleted) {
      commit('deleteMessage', id);
      return;
    }
    commit('pushMessageToConversation', data);
  },

  toggleAgentTyping({ commit }, data) {
    commit('toggleAgentTypingStatus', data);
  },

  toggleUserTyping: async (_, data) => {
    try {
      await toggleTyping(data);
    } catch (error) {
      // IgnoreError
    }
  },

  setUserLastSeen: async ({ commit, getters: appGetters }) => {
    if (!appGetters.getConversationSize) {
      return;
    }

    const lastSeen = Date.now() / 1000;
    try {
      commit('setMetaUserLastSeenAt', lastSeen);
      await setUserLastSeenAt({ lastSeen });
    } catch (error) {
      // IgnoreError
    }
  },

  resolveConversation: async () => {
    await toggleStatus();
  },

  setCustomAttributes: async (_, customAttributes = {}) => {
    try {
      await setCustomAttributes(customAttributes);
    } catch (error) {
      // IgnoreError
    }
  },

  deleteCustomAttribute: async (_, customAttribute) => {
    try {
      await deleteCustomAttribute(customAttribute);
    } catch (error) {
      // IgnoreError
    }
  },
};
