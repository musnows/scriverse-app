// 只在测量用的输入框中取得软换行，实际正文、批注和选区仍使用原来的逻辑行。
export function chapterRowOffsets(lines, wrapped, rowStarts) {
  if (typeof wrapped !== "string") return null;
  const rows = wrapped.split(/\r?\n/u);
  const offsets = [0];
  let row = 0;
  let offset = 0;
  for (const line of lines) {
    let length = 0;
    do {
      if (row >= rows.length) return null;
      rowStarts?.push(offset + length);
      length += rows[row].length;
      row += 1;
    } while (length < line.length);
    if (length !== line.length) return null;
    offsets.push(row);
    offset += line.length + 1;
  }
  return row === rows.length ? offsets : null;
}

// 自动折行不占用正文字符，光标偏移和 textarea 的 selectionEnd 都以 UTF-16 计数。
export function caretRowAt(rowStarts, offset) {
  let low = 0;
  let high = rowStarts.length;
  while (low + 1 < high) {
    const mid = Math.floor((low + high) / 2);
    if (rowStarts[mid] <= offset) low = mid;
    else high = mid;
  }
  return low;
}

// 预览态的默认光标可能还在章末。保留显式选区和可见光标，只为屏外的旧光标找落点。
export function focusMobileChapter(input, { getBottom, lineHeight }) {
  const top = input.scrollTop;
  const offset = input.selectionEnd;
  const bottom = getBottom(offset);
  if (input.selectionStart === offset && (bottom <= top || bottom > top + input.clientHeight)) {
    const target = top + Math.min(lineHeight * 2, input.clientHeight / 2);
    let low = 0;
    let high = input.value.length;
    while (low < high) {
      const mid = Math.floor((low + high) / 2);
      if (getBottom(mid) < target) low = mid + 1;
      else high = mid;
    }
    input.setSelectionRange(low, low);
  }
  input.focus({ preventScroll: true });
  input.scrollTop = top;
}

// 键盘缩小视口或粘贴多行时，只滚动到足以看清插入点的位置。
export function revealMobileCaret(input, { getBottom, lineHeight }) {
  if (input.selectionStart !== input.selectionEnd || !input.clientHeight) return;
  const bottom = getBottom(input.selectionEnd);
  const top = bottom - lineHeight;
  if (bottom > input.scrollTop + input.clientHeight) {
    input.scrollTop = bottom - input.clientHeight + lineHeight / 2;
  } else if (top < input.scrollTop) {
    input.scrollTop = Math.max(0, top - lineHeight / 2);
  }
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
  const rowStarts = [];
  const offsets = chapterRowOffsets(lines, new FormData(form).get("wrapped"), rowStarts);
  if (!offsets || measureHeight === 0) return null;
  const rowHeight = measureHeight / offsets.at(-1);
  // 部分 WebView 不序列化软换行，此时沿用原有的文本测量层。
  if (Math.abs(rowHeight - lineHeight) > 1.5) return null;
  return {
    lines,
    measureHeight,
    getCaretBottom(offset) {
      return (caretRowAt(rowStarts, offset) + 1) * rowHeight;
    },
    getLineBounds(index) {
      return { top: offsets[index] * rowHeight, bottom: offsets[index + 1] * rowHeight };
    }
  };
}
