<script setup>
import { ref, watch } from 'vue';
import axios from 'axios';
import { useI18n } from 'vue-i18n';
import messages from './en.json';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n({
  messages,
  fallbackLocale: 'en',
  useScope: 'local',
});
const days = ref(1);
const questions = ref(false);
const draft = ref(null);
const metrics = ref([]);
const loading = ref(false);
const failed = ref(false);
watch(
  () => props.accountId,
  () => {
    metrics.value = [];
    draft.value = null;
    refresh();
  },
  { immediate: true }
);
async function publish() {
  const account = props.accountId;
  const item = draft.value;
  loading.value = true;
  failed.value = false;
  try {
    await axios.post(
      `/api/v1/accounts/${props.accountId}/captain/assistant_responses`,
      {
        assistant_response: {
          assistant_id: item.assistant,
          question: item.question.trim(),
          answer: item.answer.trim(),
          status: 1,
        },
      }
    );
    if (account !== props.accountId) return;
    item.source.saved = true;
    draft.value = null;
  } catch {
    if (account === props.accountId) failed.value = true;
  } finally {
    if (account === props.accountId) loading.value = false;
  }
}
async function refresh() {
  const account = props.accountId;
  draft.value = null;
  loading.value = true;
  failed.value = false;
  try {
    const { data } = await axios.get(`/api/v1/accounts/${props.accountId}`, {
      params: {
        support_metrics: 1,
        days: days.value,
        questions: Number(questions.value),
      },
    });
    if (account === props.accountId) metrics.value = data;
  } catch {
    if (account === props.accountId) failed.value = true;
  } finally {
    if (account === props.accountId) loading.value = false;
  }
}
</script>
<template>
  <div class="w-full space-y-4 text-sm">
    <div class="flex items-center justify-between">
      <h2 class="text-xl font-semibold">{{ t('report') }}</h2>
      <RouterLink
        :to="{ name: 'general_settings_index', params: { accountId } }"
        >{{ t('settings') }}</RouterLink
      >
    </div>
    <select v-model="days" :disabled="loading" :aria-label="t('period')">
      <option v-for="n in [1, 7, 30]" :key="n" :value="n">
        {{ t(`period${n}`) }}
      </option>
    </select>
    <label class="flex gap-2"
      ><input v-model="questions" type="checkbox" :disabled="loading" />{{
        t('questions')
      }}</label
    >
    <button
      type="button"
      class="text-n-blue-text"
      :disabled="loading"
      @click="refresh"
    >
      {{ t('stats') }}
    </button>
    <p v-if="failed">{{ t('failed') }}</p>
    <div
      v-for="(row, index) in metrics"
      :key="index"
      class="rounded-lg border border-n-weak p-3"
    >
      <h4 class="font-medium">{{ row.name }}</h4>
      <dl class="grid grid-cols-1 md:grid-cols-2 gap-x-8 gap-y-1">
        <div
          v-for="key in Object.keys(messages.en.counts)"
          :key="key"
          class="flex justify-between gap-2"
        >
          <dt>{{ t(`counts.${key}`) }}</dt>
          <dd>{{ row.counts[key] ?? 0 }}</dd>
        </div>
      </dl>
      <details v-if="row.visitors?.length" class="mt-3">
        <summary>{{ t('visitors') }}</summary>
        <p v-for="item in row.visitors" :key="item.id">
          {{ t('visitor', item) }}
        </p>
      </details>
      <details v-if="row.faq_outcomes?.length" class="mt-3">
        <summary>{{ t('faqOutcomes') }}</summary>
        <p v-for="item in row.faq_outcomes" :key="item.id">
          {{ t('faqRate', item) }}
        </p>
      </details>
      <details v-if="row.trend.length > 1" class="mt-3">
        <summary>{{ t('trend') }}</summary>
        <div
          v-for="[date, counts] in row.trend"
          :key="date"
          class="flex justify-between tabular-nums"
        >
          <span>{{ date }}</span><span>{{
            counts
              ? `${counts.replies || 0} / ${counts.local_replies || 0} / ${counts.handoffs || 0}`
              : '—'
          }}</span>
        </div>
      </details>
      <div
        v-for="item in row.questions"
        :key="item.question"
        class="mt-2 border-t border-n-weak py-2"
      >
        <p class="break-words">
          {{ item.question }} · {{ t('frequency', item) }}
        </p>
        <button
          v-if="row.assistant_id"
          type="button"
          class="text-n-blue-text"
          :disabled="loading || item.saved"
          @click="
            draft = {
              source: item,
              question: item.question,
              answer: item.draft || '',
              assistant: row.assistant_id,
            }
          "
        >
          {{ t(item.saved ? 'saved' : 'draft') }}
        </button>
        <div v-if="draft?.source === item" class="grid gap-2">
          <p>{{ t('review', { id: draft.assistant }) }}</p>
          <input v-model="draft.question" :aria-label="t('question')" />
          <textarea v-model="draft.answer" :aria-label="t('answer')" rows="4" />
          <button
            type="button"
            class="text-n-blue-text"
            :disabled="
              loading || !draft.answer.trim() || !draft.question.trim()
            "
            @click="publish"
          >
            {{ t('publish') }}
          </button>
        </div>
      </div>
    </div>
  </div>
</template>
