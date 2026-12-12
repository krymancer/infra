import test from 'node:test';
import assert from 'node:assert/strict';
import { withSyncRetry } from './sync-retry.mjs';

const base = 'https://actual.test/';
const sync = base + 'sync/sync';
const socket = new TypeError('fetch failed', { cause: { code: 'UND_ERR_SOCKET' } });

test('retries a binary sync once with the original arguments', async () => {
  const calls = [];
  const fetch = withSyncRetry(async (...args) => {
    calls.push(args);
    if (calls.length === 1) throw socket;
    return 'ok';
  }, base);
  const options = { method: 'POST', body: new Uint8Array([1, 2]) };
  assert.equal(await fetch(sync, options), 'ok');
  assert.deepEqual(calls, [[sync, options], [sync, options]]);
});

for (const [name, input, options, error, count] of [
  ['second socket failure', sync, {}, socket, 2],
  ['unrelated error', sync, {}, new Error('timeout'), 1],
  ['other origin', 'https://api.pluggy.ai/sync/sync', {}, socket, 1],
  ['other route', base + 'auth', {}, socket, 1],
  ['stream', sync, { body: new ReadableStream() }, socket, 1],
  ['request', new Request(sync), {}, socket, 1],
  ['aborted', sync, { signal: AbortSignal.abort() }, socket, 1],
]) {
  test(name, async () => {
    let calls = 0;
    const fetch = withSyncRetry(async () => { calls++; throw error; }, base);
    await assert.rejects(fetch(input, options), err => err === error);
    assert.equal(calls, count);
  });
}
