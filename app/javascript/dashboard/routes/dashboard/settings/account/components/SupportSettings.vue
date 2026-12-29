<script setup>
import { ref, watch } from 'vue';
import axios from 'axios';
import { useI18n } from 'vue-i18n';
import messages from './en.json';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const mode = defineModel('mode', { type: String, required: true });
const fields = defineModel('fields', { type: Array, required: true });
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
  }
);
async function publish() {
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
    item.source.saved = true;
    draft.value = null;
  } catch {
    failed.value = true;
  } finally {
    loading.value = false;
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
    failed.value = true;
  } finally {
    loading.value = false;
  }
}
</script>
<template>
  <div class="space-y-3 text-sm">
    <label
      >{{ t('mode') }}
      <select v-model="mode">
        <option
          v-for="key in ['smart', 'click', 'realtime']"
          :key="key"
          :value="key"
        >
          {{ t(key) }}
        </option>
      </select>
    </label>
    <fieldset class="grid grid-cols-2 gap-2">
      <legend class="mb-2">{{ t('profile') }}</legend>
      <label
        v-for="key in Object.keys(messages.en.fields)"
        :key="key"
        class="flex items-center gap-2"
      >
        <input v-model="fields" type="checkbox" :value="key" />{{
          t(`fields.${key}`)
        }}
      </label>
    </fieldset>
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
      <dl class="grid grid-cols-2 gap-1">
        <div
          v-for="key in Object.keys(messages.en.counts)"
          :key="key"
          class="flex justify-between gap-2"
        >
          <dt>{{ t(`counts.${key}`) }}</dt>
          <dd>{{ row.counts[key] ?? 0 }}</dd>
        </div>
      </dl>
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
