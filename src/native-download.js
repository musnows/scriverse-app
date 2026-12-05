import { encodeBytes } from "./native-fetch.js";

export async function saveNativeDownload(response, native, suggestedName) {
  if (!response.ok) throw new Error("导出失败，请重试");
  const disposition = response.headers.get("content-disposition") ?? "";
  const encoded = disposition.match(/filename\*=UTF-8''([^;]+)/iu)?.[1];
  let name = suggestedName || disposition.match(/filename="?([^";]+)/iu)?.[1];
  if (!suggestedName && encoded) {
    try { name = decodeURIComponent(encoded); } catch { /* 使用普通文件名 */ }
  }
  const bytes = new Uint8Array(await response.arrayBuffer());
  await native.saveFile({
    name: name?.split(/[\\/]/u).pop()?.trim() || "scriverse-export",
    mimeType: response.headers.get("content-type") || "application/octet-stream",
    body: encodeBytes(bytes)
  });
}
