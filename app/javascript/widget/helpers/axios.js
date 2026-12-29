import axios from 'axios';
import { sendMessage } from './utils';
import { APP_BASE_URL } from 'widget/helpers/constants';

export const CONVERSATION_HEADER = 'X-Widget-Conversation-Id';

export const API = axios.create({
  baseURL: APP_BASE_URL,
  withCredentials: false,
  timeout: 30000,
});

API.interceptors.response.use(undefined, error => {
  if (error.code === 'ECONNABORTED') {
    sendMessage({ event: 'diagnostic', name: 'api_timeout' });
  }
  return Promise.reject(error);
});

export const setHeader = (value, key = 'X-Auth-Token') => {
  API.defaults.headers.common[key] = value;
};

export const removeHeader = key => {
  delete API.defaults.headers.common[key];
};
