import assert from "node:assert/strict";
import test from "node:test";
import { chapterRowOffsets } from "../runtime-overlay/public/mobile-chapter-layout.js";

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
