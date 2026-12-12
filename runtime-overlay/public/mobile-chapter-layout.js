// 只在测量用的输入框中取得软换行，实际正文、批注和选区仍使用原来的逻辑行。
export function chapterRowOffsets(lines, wrapped) {
  if (typeof wrapped !== "string") return null;
  const rows = wrapped.split(/\r?\n/u);
  const offsets = [0];
  let row = 0;
  for (const line of lines) {
    let length = 0;
    do {
      if (row >= rows.length) return null;
      length += rows[row].length;
      row += 1;
    } while (length < line.length);
    if (length !== line.length) return null;
    offsets.push(row);
  }
  return row === rows.length ? offsets : null;
}

export function measureMobileChapter(measure, value, lineHeight) {
  let form = measure.querySelector("form");
  if (!form) {
    form = document.createElement("form");
    form.inert = true;
    const field = document.createElement("textarea");
    field.name = "wrapped";
    field.wrap = "hard";
    field.rows = 1;
    field.readOnly = true;
    field.tabIndex = -1;
    form.append(field);
    measure.replaceChildren(form);
  }
  const field = form.elements.namedItem("wrapped");
  field.value = value;
  // 读取浏览器排版后的文本，不提交表单。用实际总高度分摊亚像素，避免逐行取整。
  const measureHeight = field.scrollHeight;
  const lines = value.split("\n");
  const offsets = chapterRowOffsets(lines, new FormData(form).get("wrapped"));
  if (!offsets || measureHeight === 0) return null;
  const rowHeight = measureHeight / offsets.at(-1);
  // 部分 WebView 不序列化软换行，此时沿用原有的文本测量层。
  if (Math.abs(rowHeight - lineHeight) > 1.5) return null;
  return {
    lines,
    measureHeight,
    getLineBounds(index) {
      return { top: offsets[index] * rowHeight, bottom: offsets[index + 1] * rowHeight };
    }
  };
}
