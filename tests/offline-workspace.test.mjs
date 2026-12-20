import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { IDBFactory, IDBKeyRange } from "fake-indexeddb";
import { DesktopSyncStore } from "../runtime-overlay/public/desktop-sync-store.js";
import { DesktopOfflineApi } from "../runtime-overlay/public/desktop-offline-api.js";
import { syncMutationSnapshot } from "../runtime-overlay/public/desktop-sync-client.js";

globalThis.IDBKeyRange = IDBKeyRange;
const types = ["chapter", "setting", "draft", "character", "race", "organization", "timeline-track", "timeline-event", "relationship", "chapter-outline", "foreshadow"];
async function fixture() {
  const store = new DesktopSyncStore({ profileId: crypto.randomUUID(), userId: crypto.randomUUID(), indexedDBImpl: new IDBFactory() });
  await store.replaceSnapshot({ workId: "work-1", cutoffCursor: 7, items: [
    { entityType: "work", entityId: "work-1", data: { id: "work-1", title: "星海" } },
    ...types.map((entityType) => ({ entityType, entityId: entityType + "-1", versionNo: 3, data: { id: entityType + "-1", title: "初稿", name: "初稿", content: "旧内容", versionNo: 3, workId: "work-1", chapterType: "番外" } }))
  ] });
  return store;
}

for (const type of types) test(`offline ${type} edits persist with their original Server version`, async () => {
  const store = await fixture();
  const api = new DesktopOfflineApi({ store, client: { emitStatus: async () => undefined } });
  await api.saveEntity(type, type + "-1", { title: "手机修改", name: "手机修改", content: "手机修改", expectedVersionNo: 3 });
  store.close();
  const restored = await store.getEntity("work-1", type, type + "-1");
  assert.equal(restored.snapshot.content, "手机修改");
  assert.equal(restored.serverVersionNo, 3);
  const batch = await store.preparePushBatch("work-1");
  assert.equal(batch.mutations.length, 1);
  assert.equal(batch.mutations[0].baseVersionNo, 3);
  assert.equal(batch.mutations[0].entityType, type);
  assert.doesNotThrow(() => syncMutationSnapshot(type, batch.mutations[0].localSnapshot));
  store.close();
});

test("retry keeps a mutation identity and an acknowledged save preserves later edits", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "版本一", content: "版本一" });
  const first = await store.preparePushBatch("work-1");
  await store.returnSyncingToPending(first.mutationIds, null);
  const retry = await store.preparePushBatch("work-1");
  assert.equal(retry.mutations[0].mutationId, first.mutations[0].mutationId);
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "版本二", content: "版本二" });
  await store.applyPushResults("work-1", [{ mutationId: first.mutationIds[0], status: "applied", appliedVersionNo: 4, serverSnapshot: { id: "chapter-1", title: "版本一", content: "版本一", versionNo: 4 } }]);
  assert.equal((await store.getEntity("work-1", "chapter", "chapter-1")).snapshot.content, "版本二");
  const next = await store.preparePushBatch("work-1");
  assert.equal(next.mutations[0].baseVersionNo, 4);
  store.close();
});

test("conflict resolution creates a new mutation based on the current Server version", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "character", "character-1", { id: "character-1", name: "本机" });
  const batch = await store.preparePushBatch("work-1");
  await store.applyPushResults("work-1", [{ mutationId: batch.mutationIds[0], status: "conflict", baseVersionNo: 3, conflictVersionNo: 5, baseSnapshot: { name: "初稿" }, localSnapshot: { name: "本机" }, serverSnapshot: { id: "character-1", name: "线上", versionNo: 5 } }]);
  assert.equal((await store.statusSummary("work-1")).conflicts, 1);
  await store.resolveConflict(batch.mutationIds[0], { id: "character-1", name: "合并" });
  const merged = await store.preparePushBatch("work-1");
  assert.notEqual(merged.mutations[0].mutationId, batch.mutationIds[0]);
  assert.equal(merged.mutations[0].baseVersionNo, 5);
  assert.equal(merged.mutations[0].localSnapshot.name, "合并");
  store.close();
});

test("refresh cannot overwrite unsynchronized local changes", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "保留", content: "不能覆盖" });
  await assert.rejects(store.replaceSnapshot({ workId: "work-1", items: [] }), { code: "SYNC_SNAPSHOT_DIRTY" });
  assert.equal(syncMutationSnapshot("chapter", { chapterType: "番外" }).chapterType, "番外");
  store.close();
});

test("bundled workspace includes every startup control and editor assets", async () => {
  const html = await readFile(new URL("../dist/public/workspace.html", import.meta.url), "utf8");
  for (const id of ["desktop-sync-menu-button", "desktop-sync-button", "desktop-switch-button", "desktop-sync-status-button", "desktop-sync-dialog", "desktop-conflict-dialog", "desktop-network-guidance-toast"]) assert.ok(html.includes(`id="${id}"`), id);
  assert.ok((await readFile(new URL("../dist/public/vendor/vditor/dist/index.min.js", import.meta.url), "utf8")).length > 1000);
});

test("forced offline workspaces never poll or upload when the device is online", async () => {
  const { createDesktopSyncClient } = await import("../runtime-overlay/public/desktop-sync-client.js");
  const previous = globalThis.indexedDB;
  globalThis.indexedDB = new IDBFactory();
  let requests = 0;
  const client = await createDesktopSyncClient({ user: { userId: crypto.randomUUID() }, bridge: { shell: { getCapabilities: async () => ({ ok: true, data: { profileId: crypto.randomUUID(), connectionMode: "offline", capabilities: { syncProtocol: { min: 1, max: 1 } } } }) } }, fetchImpl: async () => { requests += 1; throw new Error("Unexpected online request"); } });
  assert.deepEqual(await client.syncAll(), []);
  assert.equal(requests, 0);
  client.dispose();
  globalThis.indexedDB = previous;
});

test("an outline without a Server version cannot block valid pending edits", async () => {
  const store = await fixture();
  await store.replaceSnapshot({ workId: "empty-outline-work", items: [
    { entityType: "work", entityId: "empty-outline-work", data: { id: "empty-outline-work", title: "未建大纲" } },
    { entityType: "chapter-outline", entityId: "chapter-without-outline", versionNo: 0, data: { id: "chapter-without-outline", chapterId: "chapter-without-outline", versionNo: 0, goal: "", createdAt: null } }
  ] });
  await assert.rejects(store.saveLocalEntity("empty-outline-work", "chapter-outline", "chapter-without-outline", { goal: "尚未在线创建" }), { code: "SYNC_ENTITY_NOT_CREATED" });
  assert.equal((await store.statusSummary("empty-outline-work")).pending, 0);
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "正常版本", content: "可以同步" });
  assert.equal((await store.preparePushBatch("work-1")).mutations.length, 1);
  store.close();
});

test("downloads use a matching authoritative outline body and version when the package omits its version", async () => {
  const { DesktopSyncClient } = await import("../runtime-overlay/public/desktop-sync-client.js");
  let stored = null;
  const client = new DesktopSyncClient({ store: { replaceSnapshot: async (value) => { stored = value; return value; }, close() {} }, user: {}, bridge: {}, pollIntervalMs: 0 });
  client.request = async (path, options) => {
    if (options?.method === "DELETE") return null;
    if (path.endsWith("/snapshots")) return { snapshotId: "snapshot-1", cutoffCursor: 4 };
    if (path.includes("/items?")) return { items: [{ entityType: "chapter-outline", entityId: "chapter-1", versionNo: 0, data: { goal: "下载开始时的内容" } }], hasMore: false };
    if (path.endsWith("/outline")) return { chapterId: "chapter-1", goal: "完整权威内容", versionNo: 6 };
    throw new Error("Unexpected test request");
  };
  client.emitStatus = async () => undefined;
  client.refreshOfflineAgentCorpus = async () => undefined;
  await client.downloadWork({ id: "work-1", offlineAccessEnabled: true });
  assert.equal(stored.items[0].versionNo, 6);
  assert.equal(stored.items[0].data.versionNo, 6);
  assert.equal(stored.items[0].data.goal, "完整权威内容");
  client.dispose();
});

test("a save after a lost acknowledgement never changes the retried mutation payload", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "第一次", content: "已发出的内容" });
  const sent = await store.preparePushBatch("work-1");
  await store.returnSyncingToPending(sent.mutationIds, null);
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { title: "第二次", content: "发送后继续写的内容" });
  const retry = await store.preparePushBatch("work-1");
  assert.deepEqual(retry.mutations, sent.mutations);
  await store.applyPushResults("work-1", [{ mutationId: sent.mutationIds[0], status: "applied", appliedVersionNo: 4, serverSnapshot: { title: "第一次", content: "已发出的内容", versionNo: 4 } }]);
  const successor = await store.preparePushBatch("work-1");
  assert.equal(successor.mutations.length, 1);
  assert.notEqual(successor.mutationIds[0], sent.mutationIds[0]);
  assert.equal(successor.mutations[0].baseVersionNo, 4);
  assert.equal(successor.mutations[0].localSnapshot.content, "发送后继续写的内容");
  store.close();
});

test("a delayed retry blocks a later revision of the same entity", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { content: "先发出的内容" });
  const first = await store.preparePushBatch("work-1");
  await store.returnSyncingToPending(first.mutationIds, new Date(Date.now() + 60000).toISOString());
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { content: "等待重试期间修改" });
  assert.equal((await store.preparePushBatch("work-1")).mutations.length, 0);
  store.close();
});

test("a conflict keeps the latest local revision and replaces all related queued revisions", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "character", "character-1", { name: "首次发送" });
  const sent = await store.preparePushBatch("work-1");
  await store.returnSyncingToPending(sent.mutationIds, null);
  await store.saveLocalEntity("work-1", "character", "character-1", { name: "最终本机修改" });
  await store.preparePushBatch("work-1");
  await store.applyPushResults("work-1", [{ mutationId: sent.mutationIds[0], status: "conflict", baseVersionNo: 3, conflictVersionNo: 5, baseSnapshot: { name: "共同基础" }, localSnapshot: { name: "首次发送" }, serverSnapshot: { name: "线上修改", versionNo: 5 } }]);
  const [conflict] = await store.listConflicts("work-1");
  assert.equal(conflict.localSnapshot.name, "最终本机修改");
  assert.equal((await store.preparePushBatch("work-1")).mutations.length, 0);
  await store.resolveConflict(conflict.mutationId, { name: "确认后的合并" });
  const resolved = await store.preparePushBatch("work-1");
  assert.equal(resolved.mutations.length, 1);
  assert.equal(resolved.mutations[0].baseVersionNo, 5);
  assert.equal(resolved.mutations[0].localSnapshot.name, "确认后的合并");
  store.close();
});

test("offline word counts use the Server rule for mixed Chinese, Latin words and punctuation", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { id: "chapter-1", workId: "work-1", title: "混合正文", content: "你好，Scriverse 123！" });
  const api = new DesktopOfflineApi({ store, client: { emitStatus: async () => undefined } });
  assert.equal((await api.request("/api/chapters/chapter-1")).wordCount, 4);
  assert.equal((await api.work("work-1")).wordCount, 4);
  store.close();
});

test("an offline chapter resolves from the iOS WebView document URL", async (context) => {
  const store = await fixture();
  const previous = Object.getOwnPropertyDescriptor(globalThis, "location");
  Object.defineProperty(globalThis, "location", { configurable: true, value: new URL("capacitor://localhost/workspace.html") });
  context.after(() => {
    if (previous) Object.defineProperty(globalThis, "location", previous);
    else Reflect.deleteProperty(globalThis, "location");
    store.close();
  });
  const api = new DesktopOfflineApi({ store, client: {} });
  const chapter = await api.request("/api/chapters/chapter-1");
  assert.equal(chapter.content, "旧内容");
});

test("automatic refresh follows the initial choice and never changes Server permissions", async () => {
  const { DesktopSyncClient } = await import("../runtime-overlay/public/desktop-sync-client.js");
  const store = await fixture();
  const client = new DesktopSyncClient({ store, user: { userId: store.userId }, pollIntervalMs: 0 });
  const calls = [];
  client.request = async (path) => {
    if (path === "/api/auth/session") return { authenticated: true, user: client.user };
    if (path === "/api/health") return { syncProtocol: { min: 1, max: 1 } };
    assert.equal(path, "/api/works");
    return [
      { id: "work-1", offlineAccessEnabled: true },
      { id: "new", offlineAccessEnabled: true },
      { id: "disabled", offlineAccessEnabled: false, accessRole: "owner" }
    ];
  };
  client.syncWork = async (id) => { calls.push(id); return { summary: {} }; };
  client.downloadWork = async (work) => { calls.push(work.id); };
  await store.setInitialOfflineDownloadState({ decision: "declined", completed: true });
  await client.syncAll();
  assert.deepEqual(calls, ["work-1"]);
  await store.setInitialOfflineDownloadState({ decision: "accepted", completed: true });
  const result = await client.syncAll();
  assert.deepEqual(calls, ["work-1", "work-1", "new"]);
  assert.equal(result.downloaded, 1);
  assert.equal(result.failed.length, 0);
  await store.setInitialOfflineDownloadState({ decision: "declined", completed: true });
  const manual = await client.syncAll({ redownload: true });
  assert.equal(manual.updated, 1);
  assert.equal(manual.downloaded, 1);
  assert.equal(manual.failed.length, 0);
  assert.equal((await store.getInitialOfflineDownloadState()).decision, "declined");
  assert.deepEqual(calls.slice(3).sort(), ["new", "work-1"]);
  client.request = async () => ({ authenticated: true, user: { userId: crypto.randomUUID() } });
  await assert.rejects(client.syncAll(), { code: "REMOTE_LOGIN_REQUIRED" });
  client.dispose();
});

test("snapshot refresh fills missing data while retaining pending edits and unresolved conflicts", async () => {
  const store = await fixture();
  await store.saveLocalEntity("work-1", "chapter", "chapter-1", { content: "本机正文" });
  await store.saveLocalEntity("work-1", "setting", "setting-1", { content: "本机设定" });
  await store.applyRemoteChange("work-1", { entityType: "setting", entityId: "setting-1", operation: "upsert", versionNo: 4, data: { content: "远端设定" } });
  const before = await store.statusSummary("work-1");
  await store.replaceSnapshot({ workId: "work-1", cutoffCursor: 8, preserveLocal: true, items: [
    { entityType: "work", entityId: "work-1", data: { title: "新书名" } },
    { entityType: "chapter", entityId: "chapter-1", versionNo: 4, data: { content: "远端正文" } },
    { entityType: "character", entityId: "character-1", versionNo: 4, data: { name: "新名字" } },
    { entityType: "chapter", entityId: "chapter-2", versionNo: 1, data: { content: "新增章节" } }
  ] });
  assert.equal((await store.getEntity("work-1", "chapter", "chapter-1")).snapshot.content, "本机正文");
  assert.equal((await store.getEntity("work-1", "setting", "setting-1")).snapshot.content, "本机设定");
  assert.equal((await store.getEntity("work-1", "character", "character-1")).snapshot.name, "新名字");
  assert.equal((await store.getEntity("work-1", "chapter", "chapter-2")).snapshot.content, "新增章节");
  assert.deepEqual(await store.statusSummary("work-1"), before);
  store.close();
});

test("a save during a workspace refresh requests one additional check", async () => {
  const { DesktopSyncClient } = await import("../runtime-overlay/public/desktop-sync-client.js");
  const client = new DesktopSyncClient({ store: { close() {} }, pollIntervalMs: 0 });
  let checks = 0;
  client.refreshWorkspace = async () => { checks += 1; };
  const first = client.syncAll();
  client.scheduleSync();
  client.scheduleSync();
  await first;
  assert.equal(checks, 2);
  client.dispose();
});

test("offline downloads only cache a cover served by the downloaded work", async () => {
  const { DesktopSyncClient } = await import("../runtime-overlay/public/desktop-sync-client.js");
  const store = await fixture();
  const cached = [];
  const bridge = { shell: {
    async cacheWorkCover({ workId }) { cached.push(workId); return { ok: true }; },
    async reportLeaveState() {}
  } };
  const client = new DesktopSyncClient({ store, bridge, pollIntervalMs: 0 });
  const work = { id: "work-1", offlineAccessEnabled: true };
  client.refreshOfflineAgentCorpus = async () => undefined;
  for (const coverUrl of [null, "/api/works/other/cover", "https://example.com/cover", "/api/works/work-1/cover?v=2"]) {
    client.request = async (path, options) => {
      if (options?.method === "DELETE") return null;
      if (path.endsWith("/snapshots")) return { snapshotId: "snapshot-1", cutoffCursor: 8 };
      assert.match(path, /items\?/u);
      return { items: [{ entityType: "work", entityId: work.id, data: { ...work, coverUrl } }], hasMore: false };
    };
    await client.downloadWork(work);
  }
  assert.deepEqual(cached, [work.id]);
  client.dispose();
});
