<script setup>
import { useI18n } from 'vue-i18n';
import en from './en.json';

const settings = defineModel('settings', { type: Object, required: true });
const url = defineModel('url', { type: String, required: true });
const { t } = useI18n({
  messages: { en },
  fallbackLocale: 'en',
  useScope: 'local',
});
</script>

<template>
  <fieldset class="grid gap-3 text-sm text-n-slate-12">
    <label class="flex items-center gap-2">
      <input v-model="settings.enabled" type="checkbox" />
      {{ t('reminder.enabled') }}
    </label>
    <template v-if="settings.enabled">
      <label class="grid gap-1">
        {{ t('reminder.url') }}
        <input
          v-model.trim="url"
          type="url"
          pattern="https://(t\.me|telegram\.me)/[A-Za-z0-9_+].*"
        />
      </label>
      <p class="text-xs text-n-slate-11">{{ t('reminder.hint') }}</p>
      <label class="flex items-center gap-2">
        <input v-model="settings.on_close" type="checkbox" />
        {{ t('reminder.on_close') }}
      </label>
      <div class="grid gap-3 sm:grid-cols-3">
        <label
          v-for="key in ['wait_seconds', 'handoff_seconds', 'cooldown_hours']"
          :key="key"
          class="grid gap-1"
        >
          {{ t(`reminder.${key}`) }}
          <input
            v-model.number="settings[key]"
            type="number"
            required
            :min="key === 'cooldown_hours' ? 1 : 5"
            :max="key === 'cooldown_hours' ? 720 : 3600"
          />
        </label>
      </div>
      <label
        v-for="key in ['title', 'description', 'join_label', 'stay_label']"
        :key="key"
        class="grid gap-1"
      >
        {{ t(`reminder.${key}`) }}
        <textarea
          v-if="key === 'description'"
          v-model.trim="settings[key]"
          rows="3"
          maxlength="500"
        />
        <input
          v-else
          v-model.trim="settings[key]"
          :maxlength="key === 'title' ? 80 : 60"
        />
      </label>
    </template>
  </fieldset>
</template>
