<script setup>
import { hotQuestions } from '../helpers/hotQuestions';
import { soundEnabled } from '../helpers/WidgetAudioNotificationHelper';
import { defineAsyncComponent, computed, onUnmounted, ref, watch } from 'vue';
import { useStore } from 'vuex';
import { useRouter } from 'vue-router';
import { useI18n } from 'vue-i18n';
import { emitter } from 'shared/helpers/mitt';
import { getHistoryAPI } from 'widget/api/conversation';
import { ON_HISTORY_CHANGED } from 'widget/constants/widgetBusEvents';
import { IFrameHelper } from 'widget/helpers/utils';
import TeamAvailability from 'widget/components/TeamAvailability.vue';
const ArticleContainer = defineAsyncComponent(
  () => import('../components/pageComponents/Home/Article/ArticleContainer.vue')
);

const store = useStore();
const router = useRouter();
const { locale } = useI18n();
const tab = ref('HOME');
const portalSlug = computed(() => window.chatwootWebChannel?.portal?.slug);
const tabs = computed(() =>
  window.chatwootWebChannel?.portal
    ? ['HOME', 'MESSAGES', 'HELP']
    : ['HOME', 'MESSAGES']
);
watch(tabs, keys => {
  if (!keys.includes(tab.value)) tab.value = 'HOME';
});
const shortcuts = computed(() =>
  hotQuestions(locale.value.startsWith('zh')).slice(0, 4)
);
function ask(index) {
  store.dispatch('campaign/resetCampaign');
  router.replace({ name: 'prechat-form', query: { shortcut: String(index) } });
}
const availableAgents = computed(() => store.getters['agent/availableAgents']);
const visible = computed(
  () => !IFrameHelper.isIFrame() || store.getters['appConfig/getIsWidgetOpen']
);
const profile = computed(
  () => store.state.contacts?.currentUser?.profile || {}
);
const refreshing = ref(false);
async function refreshProfile() {
  refreshing.value = true;
  await store.dispatch('contacts/get', true);
  refreshing.value = false;
}
const history = ref([]);
const page = ref(0);
const hasMore = ref(false);
const loading = ref(false);
const failed = ref(false);
const opening = ref(false);
const hasConversation = computed(() =>
  Boolean(
    history.value.length ||
    store.state.conversationAttributes.id ||
    store.getters['conversation/getConversationSize']
  )
);
const single = computed(
  () => window.chatwootWebChannel?.lockToSingleConversation
);
const canStart = computed(
  () =>
    !single.value || (!hasConversation.value && !loading.value && !failed.value)
);
const dateFormat = computed(
  () =>
    new Intl.DateTimeFormat(locale.value.replace('_', '-'), {
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    })
);
let request;

async function loadHistory(nextPage = 1) {
  if (!visible.value || document.visibilityState === 'hidden') return;
  request?.abort();
  request = new AbortController();
  const { signal } = request;
  loading.value = true;
  failed.value = false;
  try {
    const { data } = await getHistoryAPI(nextPage, signal);
    if (signal.aborted) return;
    history.value =
      nextPage === 1
        ? data.items
        : [
            ...new Map(
              [...history.value, ...data.items].map(item => [item.id, item])
            ).values(),
          ];
    hasMore.value = data.has_more;
    page.value = nextPage;
    updateUnreadDot();
  } catch {
    if (!signal.aborted) failed.value = true;
  } finally {
    if (!signal.aborted) loading.value = false;
  }
}

function updateUnreadDot(readId) {
  if (!IFrameHelper.isIFrame()) return;
  const unreadMessageCount = history.value.reduce(
    (count, item) => count + (item.id === readId ? 0 : item.unread_count),
    0
  );
  IFrameHelper.sendMessage({
    event: 'handleNotificationDot',
    unreadMessageCount,
  });
}

const refresh = () => loadHistory();
watch(
  visible,
  isVisible => {
    if (!isVisible) return;
    // Only the server can confirm that this session has no prior conversations.
    if (window.chatwootNewVisitor && !hasConversation.value) {
      window.chatwootNewVisitor = false;
      return;
    }
    refresh();
  },
  { immediate: true }
);
watch(
  () => store.state.conversation.meta,
  () => {
    if (opening.value && store.state.conversationAttributes.id) return;
    request?.abort();
    history.value = [];
    page.value = 0;
    hasMore.value = false;
    refresh();
  }
);
let timer;
function scheduleRefresh(message) {
  if (!visible.value || document.visibilityState === 'hidden') return;
  const index = history.value.findIndex(
    item => item.id === message?.conversation_id
  );
  if (
    index >= 0 &&
    !loading.value &&
    !message.private &&
    !message.content_attributes?.deleted
  ) {
    const [item] = history.value.splice(index, 1);
    item.preview = message.content?.slice(0, 100);
    item.updated_at = message.created_at || item.updated_at;
    if (message.message_type === 1) item.unread_count += 1;
    history.value.unshift(item);
    updateUnreadDot();
    return;
  }
  clearTimeout(timer);
  timer = setTimeout(refresh, 350);
}
document.addEventListener('visibilitychange', scheduleRefresh);
emitter.on(ON_HISTORY_CHANGED, scheduleRefresh);
onUnmounted(() => {
  request?.abort();
  clearTimeout(timer);
  document.removeEventListener('visibilitychange', scheduleRefresh);
  emitter.off(ON_HISTORY_CHANGED, scheduleRefresh);
});

function startConversation() {
  const useForm =
    hasConversation.value ||
    loading.value ||
    failed.value ||
    window.chatwootWebChannel.preChatFormEnabled;
  if (useForm) store.dispatch('campaign/resetCampaign');
  router.replace({ name: useForm ? 'prechat-form' : 'messages' });
}

async function openConversation(item) {
  opening.value = true;
  try {
    if (await store.dispatch('conversation/openConversation', item.id)) {
      updateUnreadDot(item.id);
      await router.replace({ name: 'messages' });
    }
  } catch {
    failed.value = true;
  } finally {
    opening.value = false;
  }
}
</script>

<template>
  <div class="z-50 flex flex-col flex-1 w-full p-4 gap-4">
    <section
      v-if="tab === 'HOME' && Object.keys(profile).length"
      class="rounded-xl bg-n-background p-4 shadow text-sm text-n-slate-12"
    >
      <div class="flex items-center justify-between mb-2">
        <h2 class="font-medium">{{ $t('PROFILE.TITLE') }}</h2>
        <button
          type="button"
          :disabled="refreshing"
          :aria-label="$t('PROFILE.REFRESH')"
          class="flex p-1"
          @click="refreshProfile"
        >
          <span
            class="i-lucide-refresh-cw size-4"
            :class="{ 'animate-spin': refreshing }"
          />
        </button>
      </div>
      <dl class="space-y-2">
        <div
          v-for="(value, field) in profile"
          :key="field"
          class="flex flex-wrap justify-between gap-1"
        >
          <dt class="text-n-slate-11">{{ $t(`PROFILE.${field}`) }}</dt>
          <dd v-if="field !== 'stale'" class="break-all">{{ value }}</dd>
          <progress
            v-if="field === 'traffic_percent'"
            class="w-full h-1.5"
            max="100"
            :value="parseFloat(value)"
          />
        </div>
      </dl>
    </section>
    <TeamAvailability
      v-if="tab !== 'HELP'"
      :available-agents="availableAgents"
      :has-conversation="hasConversation"
      :can-start="canStart"
      :disabled="opening"
      @start-conversation="startConversation"
    />
    <div v-if="tab === 'HOME' && canStart" class="flex flex-wrap gap-2">
      <button
        v-for="(question, index) in shortcuts"
        :key="index"
        type="button"
        class="rounded-xl bg-n-background px-3 py-2 text-sm text-n-slate-12 shadow-sm"
        :disabled="opening"
        @click="ask(index)"
      >
        {{ question }}
      </button>
    </div>
    <button
      v-if="tab !== 'HELP' && single && !history.length && hasConversation"
      type="button"
      class="rounded-xl bg-n-background p-4 text-start text-sm text-n-slate-12 shadow"
      @click="router.replace({ name: 'messages' })"
    >
      {{ $t('CONTINUE_CONVERSATION') }}
    </button>
    <section
      v-if="tab !== 'HELP' && history.length"
      class="rounded-xl bg-n-background shadow divide-y divide-n-container"
    >
      <h2 class="px-4 py-3 text-sm font-medium text-n-slate-12">
        {{ $t('CONTINUE_CONVERSATION') }}
      </h2>
      <button
        v-for="item in tab === 'HOME' ? history.slice(0, 3) : history"
        :key="item.id"
        type="button"
        :disabled="opening"
        class="flex w-full items-center gap-3 px-4 py-3 text-start hover:bg-n-slate-3"
        @click="openConversation(item)"
      >
        <span
          :class="
            item.status === 'resolved'
              ? 'i-lucide-circle-check text-n-teal-10'
              : 'i-lucide-message-circle text-n-slate-10'
          "
          class="size-5 shrink-0"
          :title="
            $t(
              item.status === 'resolved' ? 'HISTORY.RESOLVED' : 'HISTORY.ACTIVE'
            )
          "
        />
        <span class="min-w-0 flex-1">
          <span class="block truncate text-sm text-n-slate-12">{{
            item.preview || $t('CONTINUE_CONVERSATION')
          }}</span>
          <span class="block text-xs text-n-slate-10"
            >#{{ item.id }} ·
            {{ dateFormat.format(item.updated_at * 1000) }}</span
          >
        </span>
        <span
          v-if="item.unread_count"
          class="rounded-full bg-n-blue-9 px-2 py-0.5 text-xs font-medium text-white"
          >{{ item.unread_count }}</span
        >
        <span
          class="i-lucide-chevron-right size-4 shrink-0 text-n-slate-10 rtl:rotate-180"
        />
      </button>
    </section>
    <button
      v-if="tab !== 'HELP' && (failed || (hasMore && tab === 'MESSAGES'))"
      type="button"
      class="text-sm text-n-slate-11"
      :disabled="loading || opening"
      @click="loadHistory(failed ? 1 : page + 1)"
    >
      {{ failed ? $t('COMPONENTS.MESSAGE_BUBBLE.RETRY') : $t('HISTORY.MORE') }}
    </button>
    <ArticleContainer v-if="tab === 'HELP'" :key="portalSlug" />
    <nav
      class="sticky bottom-0 mt-auto flex items-center justify-around rounded-xl bg-n-background p-3 shadow"
    >
      <button
        v-for="key in tabs"
        :key="key"
        type="button"
        class="text-sm"
        :class="
          tab === key ? 'text-n-blue-text font-medium' : 'text-n-slate-11'
        "
        :aria-pressed="tab === key"
        @click="tab = key"
      >
        {{ $t(`NAV.${key}`)
        }}<span
          v-if="key === 'MESSAGES' && history.some(item => item.unread_count)"
          class="inline-block size-2 rounded-full bg-n-brand"
        />
      </button>
      <button
        type="button"
        :aria-label="$t('NAV.SOUND')"
        :aria-pressed="soundEnabled"
        @click="soundEnabled = !soundEnabled"
      >
        <i
          :class="soundEnabled ? 'i-lucide-volume-2' : 'i-lucide-volume-x'"
          class="size-5"
        />
      </button>
    </nav>
  </div>
</template>
