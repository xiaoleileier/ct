<script setup>
import { ref } from 'vue';
import { API } from 'widget/helpers/axios';

const props = defineProps({
  message: { type: Object, required: true },
});
const saved = ref(false);
const failed = ref(false);
const busy = ref(false);
async function vote(value) {
  if (busy.value) return;
  busy.value = true;
  failed.value = false;
  try {
    await API.patch(
      `/api/v1/widget/messages/${props.message.id}${window.location.search}`,
      { captain_feedback: value }
    );
    saved.value = true;
  } catch {
    failed.value = true;
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <div class="flex items-center gap-2 text-xs text-n-slate-11">
    <span v-if="saved || message.content_attributes.captain_feedback">
      {{ $t('CAPTAIN_VOTE.THANKS') }}
    </span>
    <template v-else>
      <button
        v-for="value in ['yes', 'no']"
        :key="value"
        type="button"
        class="flex items-center gap-1 rounded-lg px-1 py-1 hover:bg-n-alpha-2"
        :disabled="busy"
        @click="vote(value)"
      >
        <span
          :class="
            value === 'yes' ? 'i-lucide-thumbs-up' : 'i-lucide-thumbs-down'
          "
        />
        {{ $t(`CAPTAIN_VOTE.${value}`) }}
      </button>
      <span v-if="failed" role="alert">{{ $t('CAPTAIN_VOTE.RETRY') }}</span>
    </template>
  </div>
</template>
