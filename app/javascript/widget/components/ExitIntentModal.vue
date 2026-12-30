<script setup>
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { useStore } from 'vuex';
import { reminderDefaults } from 'shared/constants/telegramReminder';
import { IFrameHelper } from '../helpers/utils';
import { MESSAGE_TYPE } from '../helpers/constants';
import {
  CLOSE_REQUEST,
  rememberReminder,
  telegramUrl,
  wasReminded,
} from '../helpers/telegramReminder';

const store = useStore();
const channel = window.chatwootWebChannel;
const settings = computed(() => ({
  ...reminderDefaults,
  ...channel.telegramReminder,
}));
const url = computed(() => telegramUrl(channel.telegramGroupUrl));
const key = `cw:telegram-reminder:${channel.websiteToken}`;
const visible = ref(false);
const pageVisible = ref(document.visibilityState !== 'hidden');
const closing = ref(false);
const open = computed(
  () => !IFrameHelper.isIFrame() || store.getters['appConfig/getIsWidgetOpen']
);
const waiting = computed(() => {
  if (
    !settings.value.enabled ||
    !url.value ||
    !open.value ||
    !pageVisible.value
  )
    return null;
  const { id, status } = store.state.conversationAttributes;
  if (
    !id ||
    status !== 'open' ||
    store.getters['conversation/getIsAgentTyping']
  )
    return null;
  const last = store.getters['conversation/getLastMessage'];
  if (
    last.conversation_id !== id ||
    last.private ||
    last.content_attributes?.deleted ||
    ['failed', 'in_progress'].includes(last.status)
  )
    return null;
  const handoff =
    [MESSAGE_TYPE.OUTGOING, 'outgoing'].includes(last.message_type) &&
    last.content_attributes?.captain_handoff;
  if (
    !handoff &&
    ![MESSAGE_TYPE.INCOMING, 'incoming'].includes(last.message_type)
  )
    return null;
  const age = Date.now() - Number(last.created_at) * 1000;
  if (!Number.isFinite(age) || age > 86400000) return null;
  return last;
});
let timer;
function armClose(armed) {
  if (IFrameHelper.isIFrame())
    IFrameHelper.sendMessage({ event: 'reminderArmed', armed });
}
function show(onClose = false) {
  if (
    !waiting.value ||
    visible.value ||
    wasReminded(key, settings.value.cooldown_hours)
  )
    return false;
  clearTimeout(timer);
  rememberReminder(key);
  armClose(false);
  closing.value = onClose;
  visible.value = true;
  return true;
}
function beforeClose(event) {
  if (settings.value.on_close && show(true)) event.preventDefault();
}
function dismiss() {
  visible.value = false;
  if (closing.value) IFrameHelper.sendMessage({ event: 'closeWindow' });
}
function stay() {
  visible.value = false;
  document.getElementById('chat-input')?.focus();
}
function join() {
  rememberReminder(key, true);
  dismiss();
}
function syncVisibility() {
  pageVisible.value = document.visibilityState !== 'hidden';
}
watch(
  [waiting, settings, url],
  ([message]) => {
    clearTimeout(timer);
    visible.value = false;
    armClose(false);
    if (!message || wasReminded(key, settings.value.cooldown_hours)) return;
    const seconds = message.content_attributes?.captain_handoff
      ? settings.value.handoff_seconds
      : settings.value.wait_seconds;
    const elapsed = Math.max(0, Date.now() - Number(message.created_at) * 1000);
    if (settings.value.on_close) armClose(true);
    timer = setTimeout(() => show(), Math.max(0, seconds * 1000 - elapsed));
  },
  { immediate: true }
);
onMounted(() => {
  window.addEventListener(CLOSE_REQUEST, beforeClose);
  document.addEventListener('visibilitychange', syncVisibility);
});
onUnmounted(() => {
  clearTimeout(timer);
  armClose(false);
  window.removeEventListener(CLOSE_REQUEST, beforeClose);
  document.removeEventListener('visibilitychange', syncVisibility);
});
</script>
<template>
  <div
    v-if="visible"
    class="absolute inset-0 z-50 flex items-center justify-center bg-black/40 p-4"
    @keydown.esc.stop="dismiss"
  >
    <section
      role="dialog"
      aria-labelledby="cw-invite-title"
      class="relative flex max-h-full w-full max-w-xs flex-col gap-3 overflow-auto rounded-2xl border border-n-weak bg-n-background p-5 text-center shadow-xl"
    >
      <button
        type="button"
        class="absolute end-3 top-3 text-n-slate-11"
        :aria-label="$t('UNREAD_VIEW.CLOSE_MESSAGES_BUTTON')"
        @click="dismiss"
      >
        <span class="i-lucide-x size-4" />
      </button>
      <span class="i-lucide-send mx-auto size-7 text-n-blue-text" />
      <h3
        id="cw-invite-title"
        class="break-words text-base font-semibold text-n-slate-12"
      >
        {{ settings.title || $t('TELEGRAM_REMINDER.TITLE') }}
      </h3>
      <p class="whitespace-pre-line break-words text-sm text-n-slate-11">
        {{ settings.description || $t('TELEGRAM_REMINDER.DESCRIPTION') }}
      </p>
      <a
        :href="url"
        target="_blank"
        rel="noopener noreferrer"
        class="break-words rounded-xl !bg-woot-700 px-3 py-2.5 text-sm font-semibold !text-white !no-underline hover:!bg-woot-800 active:!bg-woot-900"
        @click="join"
        >{{ settings.join_label || $t('TELEGRAM_REMINDER.JOIN') }}</a
      >
      <button
        type="button"
        class="break-words rounded-xl bg-n-slate-2 px-3 py-2 text-sm text-n-slate-12"
        @click="stay"
      >
        {{ settings.stay_label || $t('TELEGRAM_REMINDER.STAY') }}
      </button>
      <button
        v-if="closing"
        type="button"
        class="text-xs text-n-slate-11"
        @click="dismiss"
      >
        {{ $t('TELEGRAM_REMINDER.CLOSE') }}
      </button>
    </section>
  </div>
</template>
