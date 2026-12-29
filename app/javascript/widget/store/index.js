import { createStore } from 'vuex';

import agent from 'widget/store/modules/agent';
import appConfig from 'widget/store/modules/appConfig';
import contacts from 'widget/store/modules/contacts';
import conversation from 'widget/store/modules/conversation';
import conversationAttributes from 'widget/store/modules/conversationAttributes';
import conversationLabels from 'widget/store/modules/conversationLabels';
import events from 'widget/store/modules/events';
import globalConfig from 'shared/store/globalConfig';
import message from 'widget/store/modules/message';
import campaign from 'widget/store/modules/campaign';
import article from 'widget/store/modules/articles';

import {
  CONVERSATION_HEADER,
  setHeader,
  removeHeader,
} from 'widget/helpers/axios';

const store = createStore({
  modules: {
    agent,
    appConfig,
    contacts,
    conversation,
    conversationAttributes,
    conversationLabels,
    events,
    globalConfig,
    message,
    campaign,
    article,
  },
});

// Pin every widget request (including uploads, typing and read receipts) to the selected thread.
store.watch(
  state => state.conversationAttributes.id,
  id => {
    if (id) setHeader(id, CONVERSATION_HEADER);
    else removeHeader(CONVERSATION_HEADER);
  },
  { flush: 'sync' }
);

let retrying = false;
window.addEventListener('online', async () => {
  if (retrying) return;
  retrying = true;
  try {
    await store.dispatch('conversation/retryOffline');
  } finally {
    retrying = false;
  }
});
export default store;
