<script setup>
import { ref, onMounted, onUnmounted } from 'vue';
import axios from 'axios';
import { useI18n } from 'vue-i18n';
import messages from '../../settings/account/components/en.json';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
  conversationId: { type: [String, Number], required: true },
});
const { t } = useI18n({
  messages,
  fallbackLocale: 'en',
  useScope: 'local',
});
const data = ref({});
const loading = ref(false);
const controller = new AbortController();
async function load(force = false) {
  loading.value = true;
  try {
    const response = await axios.get(
      `/api/v1/accounts/${props.accountId}/conversations/${props.conversationId}`,
      {
        params: { account_snapshot: 1, refresh_account: force ? 1 : 0 },
        signal: controller.signal,
      }
    );
    data.value = response.data.account_snapshot || {};
  } catch {
    if (Object.keys(data.value).length) data.value.stale = true;
  } finally {
    loading.value = false;
  }
}
onMounted(() => load());
onUnmounted(() => controller.abort());
</script>
<template>
  <section
    v-if="Object.keys(data).length"
    class="m-2 rounded-lg border border-n-weak p-3 text-sm"
  >
    <dl class="space-y-1">
      <div
        v-for="(value, key) in data"
        :key="key"
        class="flex flex-wrap justify-between gap-1"
      >
        <dt>{{ t(key in messages.en.fields ? `fields.${key}` : key) }}</dt>
        <dd v-if="key !== 'stale'" class="break-all">{{ value }}</dd>
      </div>
    </dl>
    <button
      type="button"
      class="mt-2 text-n-blue-11"
      :disabled="loading"
      @click="load(true)"
    >
      {{ t('refresh') }}
    </button>
  </section>
</template>
