<script setup>
import { computed, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { useStore } from 'vuex';
import messages from './en.json';

const props = defineProps({
  botUsername: { type: String, default: '' },
  accountId: { type: [String, Number], required: true },
});
const bindings = defineModel({ type: String, default: null });
const { t } = useI18n({ messages, fallbackLocale: 'en', useScope: 'local' });
const store = useStore();
const agents = computed(() =>
  store.getters['agents/getAgents'].filter(
    agent => Number(agent.account_id) === Number(props.accountId)
  )
);
const loading = computed(() => store.getters['agents/getUIFlags'].isFetching);
function loadAgents() {
  store.dispatch('agents/get');
}
onMounted(loadAgents);

// Keep the existing wire format; IDs must never be rounded by Number().
const rows = computed(() =>
  (bindings.value || '')
    .split('\n')
    .map(line => line.trim())
    .filter(Boolean)
    .map(line => {
      const [telegram, agent] = line.split('=');
      return { telegram, agent };
    })
);
function update(list) {
  bindings.value = list
    .map(row => [row.telegram, row.agent].join('='))
    .join('\n');
}
function edit(index, field, value) {
  const cleanValue = value.includes('=') ? '' : value.trim();
  const list = [...rows.value];
  list[index] = { ...list[index], [field]: cleanValue };
  update(list);
}
function error(row, index) {
  if (!row.agent || !row.telegram) return 'incomplete';
  if (!/^[1-9]\d{0,18}$/.test(row.telegram)) return 'invalidId';
  if (rows.value.slice(0, index).some(other => other.telegram === row.telegram))
    return 'duplicate';
  if (!agents.value.some(agent => String(agent.id) === row.agent))
    return 'missing';
  return '';
}
const valid = computed(
  () =>
    bindings.value !== null &&
    rows.value.every((row, index) => !error(row, index))
);
defineExpose({ valid });
</script>

<template>
  <fieldset class="min-w-0 space-y-3 text-sm">
    <legend class="font-medium">{{ t('relay.bindings') }}</legend>
    <p class="text-xs leading-5 text-n-slate-11">{{ t('relay.idHelp') }}</p>
    <a
      v-if="botUsername"
      :href="`https://t.me/${botUsername}?start=id`"
      target="_blank"
      rel="noopener noreferrer"
      class="inline-flex items-center gap-1 font-medium text-n-blue-text"
    >
      <span class="i-lucide-external-link size-4" />
      {{ t('relay.openBot') }}
    </a>
    <div
      v-for="(row, index) in rows"
      :key="index"
      class="rounded-xl border border-n-weak p-3"
    >
      <div class="flex items-center gap-2">
        <div class="grid min-w-0 flex-1 gap-2 sm:grid-cols-2">
          <select
            class="min-w-0 w-full truncate rounded-lg bg-n-background text-sm"
            :aria-label="t('relay.agent')"
            :value="row.agent"
            required
            @change="edit(index, 'agent', $event.target.value)"
          >
            <option value="" disabled>{{ t('relay.agent') }}</option>
            <option
              v-if="row.agent && !agents.some(a => String(a.id) === row.agent)"
              :value="row.agent"
              disabled
            >
              {{ t('relay.unavailable', { id: row.agent }) }}
            </option>
            <option
              v-for="agent in agents"
              :key="agent.id"
              :value="String(agent.id)"
            >
              {{ agent.name }} · {{ agent.email }}
            </option>
          </select>
          <input
            type="text"
            inputmode="numeric"
            autocomplete="off"
            required
            class="min-w-0 w-full rounded-lg font-mono text-sm"
            :placeholder="t('relay.telegramId')"
            :aria-label="t('relay.telegramId')"
            :value="row.telegram"
            @input="edit(index, 'telegram', $event.target.value)"
          />
        </div>
        <button
          type="button"
          class="flex size-8 shrink-0 items-center justify-center rounded-lg text-n-slate-11 hover:text-n-ruby-11"
          :aria-label="t('relay.remove')"
          @click="update(rows.filter((_, i) => i !== index))"
        >
          <span class="i-lucide-trash-2 size-4" />
        </button>
      </div>
      <p
        v-if="!loading && error(row, index)"
        class="mt-1 text-xs text-n-ruby-11"
        role="alert"
      >
        {{ t('relay.' + error(row, index)) }}
      </p>
    </div>
    <p v-if="bindings === null">{{ t('relay.loading') }}</p>
    <button
      v-else-if="agents.length"
      type="button"
      class="inline-flex items-center gap-1 font-medium text-n-blue-text"
      @click="update([...rows, { agent: '', telegram: '' }])"
    >
      <span class="i-lucide-plus size-4" />{{ t('relay.add') }}
    </button>
    <button
      v-else
      type="button"
      :disabled="loading"
      class="text-n-blue-text"
      @click="loadAgents"
    >
      {{ t(loading ? 'relay.loading' : 'relay.retry') }}
    </button>
  </fieldset>
</template>
