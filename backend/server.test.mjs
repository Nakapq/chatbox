import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { makeChatboxServer } from './server.mjs';

async function start(path) {
  const server = makeChatboxServer(path);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return {
    async call(path, { method = 'GET', body, token, status = 200 } = {}) {
      const headers = {};
      if (body) headers['Content-Type'] = 'application/json';
      if (token) headers.Authorization = `Bearer ${token}`;
      const response = await fetch(`http://127.0.0.1:${server.address().port}${path}`, {
        method, headers, body: JSON.stringify(body),
      });
      const payload = await response.json();
      assert.equal(response.status, status, `${method} ${path}: ${JSON.stringify(payload)}`);
      return payload;
    },
    async close() {
      const closed = once(server, 'close');
      server.close();
      await closed;
    },
  };
}

const password = 'test-password-123';
const register = (app, username) => app.call('/auth/register', { method: 'POST', body: { username, password }, status: 201 });
const send = (app, conversation, user, body, requestId = randomUUID()) =>
  app.call(`/conversations/${conversation.id}/messages`, { method: 'POST', token: user.token, body: { body, requestId }, status: 201 });

test('chat access follows participant and server membership', async (context) => {
  const app = await start(':memory:');
  context.after(() => app.close());
  const [one, two, three, guest] = await Promise.all(['one', 'two', 'three', 'guest'].map((name) => register(app, name)));
  await app.call('/auth/register', { method: 'POST', body: { username: ' ONE ', password }, status: 409 });
  await app.call('/auth/login', { method: 'POST', body: { username: 'one', password: 'incorrect-password' }, status: 401 });
  assert.deepEqual(await app.call('/people?username=Two', { token: one.token }), [two.user]);

  const newDM = (from, to) => app.call('/conversations', {
    method: 'POST', token: from.token, body: { kind: 'direct', participantIds: [to.user.id] }, status: 201,
  });
  const [direct, reverse] = await Promise.all([newDM(one, two), newDM(two, one)]);
  assert.equal(direct.id, reverse.id);
  const requestId = randomUUID();
  const [dmMessage, retried] = await Promise.all([
    send(app, direct, one, 'Meet by the library', requestId),
    send(app, direct, one, 'Meet by the library', requestId),
  ]);
  assert.deepEqual(retried, dmMessage);
  assert.deepEqual((await app.call(`/conversations/${direct.id}/messages`, { token: two.token })).messages, [dmMessage]);
  await app.call(`/conversations/${direct.id}/messages`, { token: guest.token, status: 404 });

  const group = await app.call('/conversations', {
    method: 'POST', token: one.token,
    body: { kind: 'group', name: 'Study group', participantIds: [two.user.id, three.user.id] }, status: 201,
  });
  const groupMessage = await send(app, group, three, 'Room 104');
  assert.deepEqual((await app.call(`/conversations/${group.id}/messages`, { token: two.token })).messages, [groupMessage]);
  assert.deepEqual(await app.call('/conversations', { token: guest.token }), []);

  const server = await app.call('/servers', { method: 'POST', token: one.token, body: { name: 'Robotics' }, status: 201 });
  const serverChannels = `/servers/${server.id}/channels`;
  const [general] = await app.call(serverChannels, { token: one.token });
  assert.equal(general.name, 'general');
  await app.call(serverChannels, { token: two.token, status: 404 });
  await app.call(`/conversations/${general.id}/messages`, { token: two.token, status: 404 });

  const joined = await app.call('/servers/join', { method: 'POST', token: two.token, body: { code: server.inviteCode.toLowerCase() } });
  assert.deepEqual(joined, { id: server.id, name: 'Robotics', isOwner: false, inviteCode: null });
  await app.call(serverChannels, { method: 'POST', token: two.token, body: { name: 'builds' }, status: 403 });
  const channel = await app.call(serverChannels, { method: 'POST', token: one.token, body: { name: 'builds' }, status: 201 });
  const posted = await send(app, channel, two, 'The next build is ready');
  assert.deepEqual((await app.call(`/conversations/${channel.id}/messages`, { token: one.token })).messages, [posted]);
  await app.call('/auth/session', { method: 'DELETE', token: two.token });
  await app.call('/servers', { token: two.token, status: 401 });
});

test('history survives restart and can be paged in both directions', async (context) => {
  const directory = await mkdtemp(join(tmpdir(), 'chatbox-test-'));
  const path = join(directory, 'chatbox.sqlite');
  let app = await start(path);
  context.after(async () => {
    if (app) await app.close();
    for (const suffix of ['', '-shm', '-wal']) await rm(path + suffix, { force: true });
    await rmdir(directory);
  });

  const owner = await register(app, 'owner');
  const server = await app.call('/servers', { method: 'POST', token: owner.token, body: { name: 'Research' }, status: 201 });
  const [channel] = await app.call(`/servers/${server.id}/channels`, { token: owner.token });
  const url = `/conversations/${channel.id}/messages`;
  const sent = [];
  for (let number = 1; number <= 52; number++) sent.push(await send(app, channel, owner, `Message ${number}`));
  await app.close();
  app = null;
  app = await start(path);

  const latest = await app.call(url, { token: owner.token });
  assert.deepEqual(latest, { messages: sent.slice(2), hasMore: true });
  const earlier = await app.call(`${url}?before=${latest.messages[0].id}`, { token: owner.token });
  assert.deepEqual(earlier, { messages: sent.slice(0, 2), hasMore: false });
  const forward = await app.call(`${url}?after=${sent[0].id}`, { token: owner.token });
  assert.deepEqual(forward, { messages: sent.slice(1, 51), hasMore: true });
  assert.deepEqual(await app.call(`${url}?after=${sent[50].id}`, { token: owner.token }), {
    messages: sent.slice(51), hasMore: false,
  });
});
