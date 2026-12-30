<script setup>
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue';
import { useStore } from 'vuex';
import { emitter } from 'shared/helpers/mitt';
import ChatMessage from 'widget/components/ChatMessage.vue';
import AgentTypingBubble from 'widget/components/AgentTypingBubble.vue';
import DateSeparator from 'shared/components/DateSeparator.vue';
import Spinner from 'shared/components/Spinner.vue';
import { useDarkMode } from 'widget/composables/useDarkMode';
import { MESSAGE_TYPE } from 'shared/constants/messages';

const props = defineProps({
  groupedMessages: { type: Array, default: () => [] },
});
const { darkMode } = useDarkMode();
const store = useStore();
const chat = computed(
  () => store.getters['conversationAttributes/getConversationParams']
);
const last = computed(() => store.getters['conversation/getLastMessage']);
const fetching = computed(
  () => store.getters['conversation/getIsFetchingList']
);
const typing = computed(() => store.getters['conversation/getIsAgentTyping']);
const pending = computed(
  () =>
    chat.value.status === 'pending' &&
    last.value.message_type === MESSAGE_TYPE.INCOMING
);
const container = ref(null);
const preview = ref('');
let timer;
function clearPreview() {
  clearTimeout(timer);
  preview.value = '';
}
function onPreview(data) {
  if (!data) return clearPreview();
  if (data.trigger !== last.value.id || !pending.value) return;
  clearPreview();
  preview.value = data.text || '';
  timer = setTimeout(clearPreview, 12000);
}

const rows = computed(() =>
  props.groupedMessages.flatMap(({ date, messages }) => [
    { key: 'date-' + date, date },
    ...messages.map((message, index) => ({
      key: String(message.id),
      message,
      spaced:
        index > 0 && messages[index - 1].message_type !== message.message_type,
    })),
  ])
);
const heights = new Map();
const revision = ref(0);
const layout = computed(() => {
  let total = 0;
  const offsets = rows.value.map(row => {
    const start = total;
    total += heights.get(row.key) || (row.message ? 78 : 40);
    return start;
  });
  return { offsets, total, revision: revision.value };
});
function indexAt(y) {
  const { offsets } = layout.value;
  let low = 0;
  let high = offsets.length;
  while (low + 1 < high) {
    const mid = Math.floor((low + high) / 2);
    if (offsets[mid] <= y) low = mid;
    else high = mid;
  }
  return low;
}
const top = ref(0);
const viewport = ref(600);
const canMeasure = typeof ResizeObserver !== 'undefined';
const range = computed(() => {
  if (!canMeasure) return { visible: rows.value, before: 0, after: 0 };
  const start = Math.max(0, indexAt(top.value) - 10);
  const end = indexAt(top.value + viewport.value) + 11;
  const { offsets, total } = layout.value;
  return {
    visible: rows.value.slice(start, end),
    before: offsets[start] || 0,
    after: total - (offsets[end] ?? total),
  };
});
let following = true;
function syncScroll() {
  const el = container.value;
  if (!el) return;
  viewport.value = el.clientHeight;
  top.value = el.scrollTop;
  following = el.scrollHeight - el.scrollTop - el.clientHeight < 72;
}
function move(y) {
  top.value = y;
  nextTick(() => {
    const el = container.value;
    if (!el) return;
    el.scrollTop = y === Infinity ? el.scrollHeight : y;
    syncScroll();
  });
}
function onScroll() {
  syncScroll();
  if (
    top.value >= 100 ||
    fetching.value ||
    store.getters['conversation/getAllMessagesLoaded']
  )
    return;
  const before = store.getters['conversation/getEarliestMessage'].id;
  if (before) store.dispatch('conversation/fetchOldConversations', { before });
}

// Keep the first visible message stationary when media loads or a page is prepended.
const observer =
  canMeasure &&
  new ResizeObserver(entries => {
    const index = indexAt(top.value);
    const prior = layout.value.offsets[index] || 0;
    let changed = false;
    for (const { target } of entries) {
      const key = target.dataset.row;
      const height = target.offsetHeight;
      if (key && height && heights.get(key) !== height) {
        heights.set(key, height);
        changed = true;
      }
    }
    if (changed) revision.value += 1;
    if (following) move(Infinity);
    else if (changed)
      move(top.value + (layout.value.offsets[index] || 0) - prior);
    else syncScroll();
  });
const vMeasure = {
  mounted: el => observer && observer.observe(el),
  unmounted: el => observer && observer.unobserve(el),
};
watch(rows, (current, previous) => {
  const first = previous.find(row => row.message);
  const index = first ? current.findIndex(row => row.key === first.key) : -1;
  if (index > 1) {
    move(
      top.value +
        layout.value.offsets[index] -
        (heights.get(previous[0].key) || 40)
    );
  } else if (following || last.value.status === 'in_progress') move(Infinity);
});
watch([() => last.value.id, () => chat.value.status], clearPreview);
watch(
  () => chat.value.id,
  () => {
    clearPreview();
    heights.clear();
    revision.value += 1;
    move(Infinity);
  }
);
watch([preview, typing], () => {
  if (following) move(Infinity);
});
function jump(id) {
  const index = rows.value.findIndex(row => row.key === String(id));
  if (index >= 0) move(layout.value.offsets[index]);
}
onMounted(() => {
  emitter.on('captain.preview', onPreview);
  emitter.on('conversation.jump', jump);
  if (observer) observer.observe(container.value);
  move(Infinity);
});
onUnmounted(() => {
  emitter.off('captain.preview', onPreview);
  emitter.off('conversation.jump', jump);
  if (observer) observer.disconnect();
  clearTimeout(timer);
});
</script>

<template>
  <div
    ref="container"
    class="conversation--container flex-1 min-h-0 overflow-y-auto [overflow-anchor:none]"
    :class="
      darkMode === 'dark' ? '[color-scheme:dark]' : '[color-scheme:light]'
    "
    @scroll.passive="onScroll"
  >
    <div
      class="conversation-wrap relative px-2 pt-8 pb-2"
      :class="{ 'is-typing': typing }"
    >
      <div v-if="fetching" class="absolute inset-x-0 top-0 text-center">
        <Spinner />
      </div>
      <svg
        v-if="range.before"
        width="1"
        :height="range.before"
        aria-hidden="true"
        class="block"
      />
      <div
        v-for="row in range.visible"
        :key="row.key"
        v-measure
        :data-row="row.key"
        class="flow-root"
        :class="{ 'pt-4': row.spaced }"
      >
        <ChatMessage v-if="row.message" :message="row.message" />
        <DateSeparator v-else :date="row.date" />
      </div>
      <svg
        v-if="range.after"
        width="1"
        :height="range.after"
        aria-hidden="true"
        class="block"
      />
      <div
        v-if="preview"
        class="my-2 ms-8 max-w-[85%] w-fit whitespace-pre-wrap break-words rounded-2xl bg-n-background px-4 py-3 text-sm text-n-slate-12 shadow-sm"
      >
        {{ preview }}
      </div>
      <AgentTypingBubble v-else-if="typing || pending" />
    </div>
  </div>
</template>
