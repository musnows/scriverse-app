import assert from "node:assert/strict";
import test from "node:test";
import { saveNativeDownload } from "../src/native-download.js";

test("native manuscript downloads preserve the attachment name, type and exact bytes", async () => {
  const bytes = Uint8Array.of(0, 80, 75, 255);
  const response = new Response(bytes, { headers: {
    "content-type": "application/epub+zip",
    "content-disposition": "attachment; filename=book.epub; filename*=UTF-8''" + encodeURIComponent("星海纪事.epub")
  } });
  let file;
  await saveNativeDownload(response, { saveFile(value) { file = value; } });
  assert.equal(file.name, "星海纪事.epub");
  assert.equal(file.mimeType, "application/epub+zip");
  assert.deepEqual(Buffer.from(file.body, "base64"), Buffer.from(bytes));
});

test("native exports use a basename and never write a failed response", async () => {
  const files = [];
  const native = { saveFile(file) { files.push(file.name); } };
  await saveNativeDownload(new Response("故事"), native, "../故事.md");
  await assert.rejects(saveNativeDownload(new Response(null, { status: 403 }), native));
  assert.deepEqual(files, ["故事.md"]);
});
