<script setup>
import { ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { hotQuestions } from '../../helpers/hotQuestions';

const props = defineProps({
  busy: Boolean,
  failed: Boolean,
  initialMessage: { type: String, default: '' },
});
const emit = defineEmits(['send']);
const { locale } = useI18n();
const draft = ref(props.initialMessage);
function send() {
  const message = draft.value.trim();
  if (message && !props.busy) emit('send', message);
}
function onEnter(event) {
  if (event.isComposing || event.keyCode === 229) return;
  event.preventDefault();
  send();
}
</script>

<template>
  <div class="flex min-h-0 flex-1 flex-col gap-3 p-4 text-n-slate-12">
    <div class="flex flex-1 flex-col overflow-y-auto">
      <div class="my-auto flex flex-col items-center gap-3 py-6">
        <span
          class="flex size-12 items-center justify-center rounded-2xl bg-n-blue-3 text-n-blue-text"
        >
          <span class="i-lucide-messages-square size-6" />
        </span>
        <h2 class="text-center text-lg font-semibold">
          {{ $t('FIRST_MESSAGE.TITLE') }}
        </h2>
        <slot />
        <div class="flex w-full flex-col gap-2">
          <button
            v-for="(question, index) in hotQuestions(
              locale.startsWith('zh')
            ).slice(0, 4)"
            :key="index"
            type="button"
            :disabled="busy"
            class="flex items-center justify-between gap-2 rounded-xl bg-n-background px-4 py-3 text-start text-sm shadow-sm hover:bg-n-slate-3"
            @click="
              draft = question;
              send();
            "
          >
            <span class="[overflow-wrap:anywhere]">{{ question }}</span>
            <span
              class="i-lucide-arrow-up-right size-4 shrink-0 text-n-slate-10"
            />
          </button>
        </div>
      </div>
    </div>
    <p v-if="failed" role="alert" class="text-sm text-n-ruby-11">
      {{ $t('CREATE_FAILED') }}
    </p>
    <form
      class="flex shrink-0 items-end gap-2 rounded-2xl border border-n-weak bg-n-background p-2 shadow-sm focus-within:border-n-blue-8"
      @submit.prevent="send"
    >
      <textarea
        v-model="draft"
        rows="2"
        :readonly="busy"
        :aria-label="$t('CHAT_PLACEHOLDER')"
        :placeholder="$t('CHAT_PLACEHOLDER')"
        class="min-w-0 flex-1 resize-none border-0 bg-transparent p-2 text-base focus:ring-0"
        @keydown.enter.exact="onEnter"
      />
      <button
        type="submit"
        :aria-label="$t('FIRST_MESSAGE.SEND')"
        :disabled="busy || !draft.trim()"
        class="flex size-10 shrink-0 items-center justify-center rounded-full bg-n-slate-12 text-n-background disabled:opacity-40"
      >
        <span
          :class="
            busy ? 'i-lucide-loader-circle animate-spin' : 'i-lucide-arrow-up'
          "
          class="size-5"
        />
      </button>
    </form>
  </div>
</template>
