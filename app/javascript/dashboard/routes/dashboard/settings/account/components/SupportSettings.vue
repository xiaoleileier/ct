<script setup>
import { useI18n } from 'vue-i18n';
import messages from './en.json';

defineProps({
  accountId: { type: [String, Number], required: true },
});
const mode = defineModel('mode', { type: String, required: true });
const fields = defineModel('fields', { type: Array, required: true });
const { t } = useI18n({
  messages,
  fallbackLocale: 'en',
  useScope: 'local',
});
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
    <RouterLink
      class="text-n-blue-text"
      :to="{ name: 'support_report', params: { accountId } }"
      >{{ t('report') }}</RouterLink
    >
  </div>
</template>
