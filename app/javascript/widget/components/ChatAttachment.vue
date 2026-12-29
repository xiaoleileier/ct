<script>
import { resizeJpeg } from '../helpers/resizeJpeg';
import FileUpload from 'vue-upload-component';
import Spinner from 'shared/components/Spinner.vue';
import { checkFileSizeLimit } from 'shared/helpers/FileHelper';
import {
  MAXIMUM_FILE_UPLOAD_SIZE,
  ALLOWED_FILE_TYPES,
} from 'shared/constants/messages';
import { BUS_EVENTS } from 'shared/constants/busEvents';
import FluentIcon from 'shared/components/FluentIcon/Index.vue';
import { DirectUpload } from 'activestorage';
import { mapGetters } from 'vuex';
import { emitter } from 'shared/helpers/mitt';

export default {
  components: { FluentIcon, FileUpload, Spinner },
  props: {
    onAttach: {
      type: Function,
      default: () => {},
    },
  },
  data() {
    return { isUploading: false };
  },
  computed: {
    ...mapGetters({
      globalConfig: 'globalConfig/get',
      shouldShowFilePicker: 'appConfig/getShouldShowFilePicker',
    }),
    fileUploadSizeLimit() {
      return MAXIMUM_FILE_UPLOAD_SIZE;
    },
    allowedFileTypes() {
      return ALLOWED_FILE_TYPES;
    },
  },
  mounted() {
    document.addEventListener('paste', this.handleClipboardPaste);
  },
  unmounted() {
    document.removeEventListener('paste', this.handleClipboardPaste);
  },
  methods: {
    handleClipboardPaste(e) {
      // If file picker is not enabled, do not allow paste
      if (!this.shouldShowFilePicker) return;

      const items = (e.clipboardData || e.originalEvent.clipboardData).items;
      // items is a DataTransferItemList object which does not have forEach method
      const itemsArray = Array.from(items);
      itemsArray.forEach(item => {
        if (item.kind === 'file') {
          e.preventDefault();
          const file = item.getAsFile();
          this.$refs.upload.add(file);
        }
      });
    },
    getFileType(fileType) {
      return fileType.includes('image') ? 'image' : 'file';
    },
    async onFileUpload(item) {
      if (!item?.file) return;
      if (!checkFileSizeLimit(item, MAXIMUM_FILE_UPLOAD_SIZE)) {
        emitter.emit(BUS_EVENTS.SHOW_ALERT, {
          message: this.$t('FILE_SIZE_LIMIT', {
            MAXIMUM_FILE_UPLOAD_SIZE: this.fileUploadSizeLimit,
          }),
        });
        return;
      }
      const token = window.authToken;
      const current = this.$store.state.conversation.meta;
      const active = () =>
        current === this.$store.state.conversation.meta &&
        token === window.authToken;
      this.isUploading = true;
      try {
        const file = await resizeJpeg(item.file);
        if (!active()) return;
        let attachment = file;
        if (this.globalConfig.directUploadsEnabled && navigator.onLine) {
          try {
            attachment = await this.uploadBlob(file, token);
          } catch {
            // The normal multipart endpoint still supports the original file.
            attachment = file;
          }
        }
        if (active())
          await this.onAttach({
            file: attachment,
            ...this.getLocalFileAttributes({ file, type: file.type }),
          });
      } finally {
        this.isUploading = false;
      }
    },
    uploadBlob(file, token) {
      const { websiteToken } = window.chatwootWebChannel;
      return new Promise((resolve, reject) => {
        const upload = new DirectUpload(
          file,
          `/api/v1/widget/direct_uploads?website_token=${websiteToken}`,
          {
            directUploadWillCreateBlobWithXHR: xhr =>
              xhr.setRequestHeader('X-Auth-Token', token),
          }
        );
        upload.create((error, blob) => {
          if (error) reject(error);
          else resolve(blob.signed_id);
        });
      });
    },
    getLocalFileAttributes(file) {
      return {
        thumbUrl: window.URL.createObjectURL(file.file),
        fileType: this.getFileType(file.type),
      };
    },
  },
};
</script>

<template>
  <FileUpload
    ref="upload"
    :size="4096 * 2048"
    :accept="allowedFileTypes"
    :data="{
      direct_upload_url: '/api/v1/widget/direct_uploads',
      direct_upload: true,
    }"
    @input-file="onFileUpload"
  >
    <button class="min-h-8 min-w-8 flex items-center justify-center">
      <FluentIcon v-if="!isUploading" icon="attach" />
      <Spinner v-if="isUploading" size="small" />
    </button>
  </FileUpload>
</template>
