import { throwErrorMessage } from 'dashboard/store/utils/api';
import ConversationApi from '../../../../api/inbox/conversation';
import mutationTypes from '../../../mutation-types';

export default {
  markMessagesRead: async ({ commit }, data) => {
    try {
      const {
        data: { id, agent_last_seen_at: lastSeen },
      } = await ConversationApi.markMessageRead(data);
      setTimeout(
        () =>
          commit(mutationTypes.UPDATE_MESSAGE_UNREAD_COUNT, { id, lastSeen }),
        4000
      );
    } catch (error) {
      // Handle error
    }
  },

  markMessagesUnread: async ({ commit }, { id }) => {
    try {
      const {
        data: { agent_last_seen_at: lastSeen, unread_count: unreadCount },
      } = await ConversationApi.markMessagesUnread({ id });
      commit(mutationTypes.UPDATE_MESSAGE_UNREAD_COUNT, {
        id,
        lastSeen,
        unreadCount,
      });
    } catch (error) {
      throwErrorMessage(error);
    }
  },

  markAllConversationsRead: async ({ commit, state }, params = {}) => {
    try {
      await ConversationApi.readAll(params);
      const now = Math.floor(Date.now() / 1000);
      state.allConversations.forEach(conversation => {
        if (
          !params.conversation_ids ||
          params.conversation_ids.length === 0 ||
          params.conversation_ids.includes(conversation.id)
        ) {
          if (conversation.unread_count > 0) {
            commit(mutationTypes.UPDATE_MESSAGE_UNREAD_COUNT, {
              id: conversation.id,
              lastSeen: now,
              unreadCount: 0,
            });
          }
        }
      });
    } catch (error) {
      throwErrorMessage(error);
    }
  },

  markAllConversationsResolved: async ({ commit, state }, params = {}) => {
    try {
      await ConversationApi.resolveAll(params);
      const now = Math.floor(Date.now() / 1000);
      state.allConversations.forEach(conversation => {
        if (
          !params.conversation_ids ||
          params.conversation_ids.length === 0 ||
          params.conversation_ids.includes(conversation.id)
        ) {
          commit(mutationTypes.CHANGE_CONVERSATION_STATUS, {
            conversationId: conversation.id,
            status: 'resolved',
          });
          if (conversation.unread_count > 0) {
            commit(mutationTypes.UPDATE_MESSAGE_UNREAD_COUNT, {
              id: conversation.id,
              lastSeen: now,
              unreadCount: 0,
            });
          }
        }
      });
    } catch (error) {
      throwErrorMessage(error);
    }
  },
};
