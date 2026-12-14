import assert from "node:assert/strict";
import test from "node:test";
import { caretRowAt, chapterRowOffsets, focusMobileChapter, revealMobileCaret } from "../runtime-overlay/public/mobile-chapter-layout.js";

test("visual wraps do not change logical chapter numbering", () => {
  const lines = ["", "　　星港的清晨。", "A𠮷B", "", "灯塔\u00a0", ""];
  const wrapped = ["", "　　星港", "的清", "晨。", "A𠮷", "B", "", "灯塔\u00a0", ""];
  for (const separator of ["\n", "\r\n"]) {
    assert.deepEqual(chapterRowOffsets(lines, wrapped.join(separator)), [0, 1, 4, 6, 7, 8, 9]);
  }
  assert.deepEqual(chapterRowOffsets([""], ""), [0, 1]);
});

test("invalid wrap data falls back instead of shifting later chapter numbers", () => {
  for (const wrapped of ["甲", "甲乙", "甲\n乙\n"]) {
    assert.equal(chapterRowOffsets(["甲", "乙"], wrapped), null);
  }
});

test("caret rows account for soft wraps, UTF-16 offsets, blank lines and the final newline", () => {
  const starts = [];
  const lines = ["甲𠮷乙丙", "", "丁", ""];
  assert.deepEqual(chapterRowOffsets(lines, "甲𠮷\r\n乙丙\r\n\r\n丁\r\n", starts), [0, 2, 3, 4, 5]);
  assert.deepEqual(starts, [0, 3, 6, 7, 9]);
  assert.deepEqual([0, 1, 3, 5, 6, 7, 9].map(offset => caretRowAt(starts, offset)), [0, 0, 1, 1, 2, 3, 4]);
});

test("entering edit mode keeps the reading position and preserves a visible caret or selection", () => {
  const layout = { lineHeight: 20, getBottom: offset => 20 + Math.floor(offset / 10) * 20 };
  const input = {
    value: "文".repeat(2000), scrollTop: 800, clientHeight: 400,
    selectionStart: 2000, selectionEnd: 2000,
    setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; },
    focus(options) { assert.equal(options.preventScroll, true); this.scrollTop = 3600; }
  };
  focusMobileChapter(input, layout);
  assert.equal(input.scrollTop, 800);
  assert.equal(input.selectionEnd, 410);
  for (const [start, end] of [[537, 537], [403, 628]]) {
    input.setSelectionRange(start, end);
    focusMobileChapter(input, layout);
    assert.deepEqual([input.scrollTop, input.selectionStart, input.selectionEnd], [800, start, end]);
  }
});

test("keyboard and paste scroll only enough to reveal the caret, without moving a selection", () => {
  const input = { scrollTop: 800, clientHeight: 240, selectionStart: 10, selectionEnd: 10 };
  const reveal = bottom => revealMobileCaret(input, { getBottom: () => bottom, lineHeight: 20 });
  reveal(980);
  assert.equal(input.scrollTop, 800);
  reveal(1160);
  assert.equal(input.scrollTop, 930);
  reveal(1160);
  assert.equal(input.scrollTop, 930);
  reveal(920);
  assert.equal(input.scrollTop, 890);
  input.selectionStart = 2;
  reveal(2400);
  assert.equal(input.scrollTop, 890);
});
