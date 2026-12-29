import endPoints from 'widget/api/endPoints';
import { API, CONVERSATION_HEADER } from 'widget/helpers/axios';

async function sendWithRetry(
  { url, params },
  echoId,
  { create = false, timeout = 30000 } = {}
) {
  const headers = { ...API.defaults.headers.common };
  const send = () => API.post(url, params, { headers, timeout });
  try {
    return await send();
  } catch (error) {
    const current = API.defaults.headers.common;
    if (
      !echoId ||
      error.response ||
      !navigator.onLine ||
      (!create && !headers[CONVERSATION_HEADER]) ||
      headers['X-Auth-Token'] !== current['X-Auth-Token'] ||
      headers[CONVERSATION_HEADER] !== current[CONVERSATION_HEADER]
    )
      throw error;
    return send();
  }
}

const createConversationAPI = content =>
  sendWithRetry(endPoints.createConversation(content), content.echoId, {
    create: true,
  });

const sendMessageAPI = (content, replyTo = null, echoId) => {
  const urlData = endPoints.sendMessage(content, replyTo);
  if (echoId) urlData.params.message.echo_id = echoId;
  return sendWithRetry(urlData, echoId);
};

const sendAttachmentAPI = attachment =>
  sendWithRetry(endPoints.sendAttachment(attachment), attachment.echoId, {
    timeout: 120000,
  });

export const getHistoryAPI = (page, signal) =>
  API.get(`/api/v1/widget/conversations/history${window.location.search}`, {
    params: { page },
    signal,
  });

const pendingReads = new Map();
function readOnce(url, options = {}) {
  const headers = API.defaults.headers.common;
  const key = JSON.stringify([
    url,
    headers['X-Auth-Token'],
    headers[CONVERSATION_HEADER],
    options,
  ]);
  if (!pendingReads.has(key))
    pendingReads.set(
      key,
      API.get(url, options).finally(() => pendingReads.delete(key))
    );
  return pendingReads.get(key);
}

const getMessagesAPI = async ({ before, after, conversationId }) => {
  const urlData = endPoints.getConversation({ before, after });
  return readOnce(urlData.url, {
    params: urlData.params,
    ...(conversationId && {
      headers: { [CONVERSATION_HEADER]: conversationId },
    }),
  });
};

const getConversationAPI = async () => {
  return readOnce(`/api/v1/widget/conversations${window.location.search}`);
};

const toggleTyping = async ({ typingStatus, typingText }) => {
  return API.post(
    `/api/v1/widget/conversations/toggle_typing${window.location.search}`,
    { typing_status: typingStatus, typing_text: typingText }
  );
};

const setUserLastSeenAt = async ({ lastSeen }) => {
  return API.post(
    `/api/v1/widget/conversations/update_last_seen${window.location.search}`,
    { contact_last_seen_at: lastSeen }
  );
};
const sendEmailTranscript = async () => {
  return API.post(
    `/api/v1/widget/conversations/transcript${window.location.search}`
  );
};
const toggleStatus = async () => {
  return API.get(
    `/api/v1/widget/conversations/toggle_status${window.location.search}`
  );
};

const setCustomAttributes = async customAttributes => {
  return API.post(
    `/api/v1/widget/conversations/set_custom_attributes${window.location.search}`,
    {
      custom_attributes: customAttributes,
    }
  );
};

const deleteCustomAttribute = async customAttribute => {
  return API.post(
    `/api/v1/widget/conversations/destroy_custom_attributes${window.location.search}`,
    {
      custom_attribute: [customAttribute],
    }
  );
};

export {
  createConversationAPI,
  sendMessageAPI,
  getConversationAPI,
  getMessagesAPI,
  sendAttachmentAPI,
  toggleTyping,
  setUserLastSeenAt,
  sendEmailTranscript,
  toggleStatus,
  setCustomAttributes,
  deleteCustomAttribute,
};
