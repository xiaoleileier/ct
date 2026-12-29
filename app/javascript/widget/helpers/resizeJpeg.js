export async function resizeJpeg(file) {
  if (
    file.type !== 'image/jpeg' ||
    file.size < 1024 * 1024 ||
    !window.createImageBitmap
  )
    return file;
  let bitmap;
  try {
    bitmap = await window.createImageBitmap(file);
    const scale = Math.min(1, 2048 / Math.max(bitmap.width, bitmap.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(bitmap.width * scale);
    canvas.height = Math.round(bitmap.height * scale);
    canvas
      .getContext('2d')
      .drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise(resolve =>
      canvas.toBlob(resolve, 'image/jpeg', 0.88)
    );
    if (blob?.type === file.type && blob.size && blob.size < file.size) {
      return new File([blob], file.name, {
        type: blob.type,
        lastModified: file.lastModified,
      });
    }
    return file;
  } catch {
    return file;
  } finally {
    bitmap?.close();
  }
}
