import { ref } from 'vue';
import { IFrameHelper } from 'widget/helpers/utils';

export const soundEnabled = ref(true);
export const playNewMessageNotificationInWidget = () => {
  if (soundEnabled.value) IFrameHelper.sendMessage({ event: 'playAudio' });
};
