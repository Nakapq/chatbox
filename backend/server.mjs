import { createHash, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto';
import { createReadStream, createWriteStream, mkdirSync } from 'node:fs';
import { mkdir, rename, rm, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { dirname, join } from 'node:path';
import { Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';
import { openStore } from './store.mjs';

const deriveKey = promisify(scrypt);
const pageSize = 50;
const sessionLifetime = 7 * 24 * 60 * 60 * 1000;
const fallbackSalt = randomBytes(16).toString('hex');
const fallbackHash = randomBytes(64);
const maximumAttachmentBytes = 10 * 1024 * 1024;
const maximumAttachmentsPerMessage = 3;
const incompleteAttachmentLifetime = 60 * 60 * 1000;
const unattachedAttachmentLifetime = 24 * 60 * 60 * 1000;
const allowedMediaTypes = new Set([
  'image/jpeg', 'image/png', 'image/heic', 'image/heif', 'application/pdf',
]);

class RequestError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function respond(res, status, payload) {
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(JSON.stringify(payload));
}

async function jsonBody(req) {
  if (req.headers['content-type']?.split(';')[0] !== 'application/json') {
    throw new RequestError(415, 'Send the request as JSON.');
  }
  let size = 0;
  const chunks = [];
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length;
    if (size > 32768) {
      req.resume();
      throw new RequestError(413, 'This request is too large.');
    }
    chunks.push(chunk);
  }
  try {
    const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) return parsed;
  } catch {
    // All invalid request shapes share the same response.
  }
  throw new RequestError(400, 'Send a valid JSON object.');
}

function textField(value, label, min, max) {
  const text = typeof value === 'string' ? value.trim() : '';
  if (text.length < min || text.length > max) {
    throw new RequestError(400, `${label} must be ${min}–${max} characters.`);
  }
  return text;
}

function normalizeUsername(value) {
  const username = typeof value === 'string' ? value.trim().toLowerCase() : '';
  if (!/^[a-z0-9_]{3,24}$/.test(username)) {
    throw new RequestError(400, 'Use 3–24 letters, numbers, or underscores for your username.');
  }
  return username;
}

function hashToken(token) {
  return createHash('sha256').update(token).digest('hex');
}

function attachmentName(value) {
  const name = typeof value === 'string' ? value.normalize('NFKC').trim() : '';
  if (!name || name.length > 120 || /[\x00-\x1f\x7f/\\]/.test(name)) {
    throw new RequestError(400, 'Use a valid attachment name up to 120 characters.');
  }
  return name;
}

function validAttachmentSignature(mediaType, prefix) {
  if (mediaType === 'image/jpeg') return prefix.length >= 3 && prefix[0] === 0xff && prefix[1] === 0xd8 && prefix[2] === 0xff;
  if (mediaType === 'image/png') return prefix.length >= 8 && prefix.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]));
  if (mediaType === 'application/pdf') return prefix.length >= 5 && prefix.subarray(0, 5).toString() === '%PDF-';
  if (mediaType === 'image/heic' || mediaType === 'image/heif') {
    if (prefix.length < 12 || prefix.subarray(4, 8).toString() !== 'ftyp') return false;
    return ['heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1'].includes(prefix.subarray(8, 12).toString());
  }
  return false;
}

const userView = ({ id, username }) => ({ id, username });
const serverView = (server, user) => ({
  id: server.id,
  name: server.name,
  isOwner: server.owner_id === user.id,
  inviteCode: server.owner_id === user.id ? server.invite_code : null,
});

export function makeChatboxServer(databasePath, blobDirectory = databasePath === ':memory:' ? null : join(dirname(databasePath), 'blobs')) {
  const db = openStore(databasePath);
  const stagingDirectory = blobDirectory && join(blobDirectory, 'staging');
  const objectDirectory = blobDirectory && join(blobDirectory, 'objects');
  if (stagingDirectory && objectDirectory) {
    mkdirSync(stagingDirectory, { recursive: true, mode: 0o700 });
    mkdirSync(objectDirectory, { recursive: true, mode: 0o700 });
  }

  async function removeStaleAttachments() {
    if (!stagingDirectory || !objectDirectory) return;
    const now = Date.now();
    const candidates = db.all(`
      SELECT attachments.id, storage_key AS storageKey, state FROM attachments
      LEFT JOIN message_attachments ON message_attachments.attachment_id = attachments.id
      WHERE message_attachments.attachment_id IS NULL AND (
        (state = 'uploading' AND created_at < ?) OR (state = 'ready' AND created_at < ?)
      )`, now - incompleteAttachmentLifetime, now - unattachedAttachmentLifetime);
    const removed = db.transaction(() => candidates.filter((candidate) => {
      const result = db.run(`DELETE FROM attachments WHERE id = ? AND NOT EXISTS (
        SELECT 1 FROM message_attachments WHERE attachment_id = attachments.id
      )`, candidate.id);
      return result.changes > 0;
    }));
    await Promise.all(removed.flatMap((attachment) => [
      rm(join(stagingDirectory, `${attachment.id}.part`), { force: true }),
      rm(join(objectDirectory, attachment.storageKey), { force: true }),
    ]));
  }

  function authenticate(req) {
    const token = /^Bearer ([a-f0-9]{64})$/.exec(req.headers.authorization ?? '')?.[1];
    const tokenHash = token && hashToken(token);
    const user = tokenHash && db.get(`
      SELECT users.id, users.username FROM users JOIN sessions ON sessions.user_id = users.id
      WHERE sessions.token_hash = ? AND sessions.expires_at > ?`, tokenHash, Date.now());
    if (!user) throw new RequestError(401, 'Sign in to continue.');
    return { user, tokenHash };
  }

  async function signIn(body, registering) {
    const username = normalizeUsername(body.username);
    const password = body.password;
    if (typeof password !== 'string' || password.length < 8 || password.length > 128) {
      throw new RequestError(400, 'Use 8–128 characters for your password.');
    }
    let user = db.get('SELECT * FROM users WHERE username = ?', username);
    if (registering) {
      const salt = randomBytes(16).toString('hex');
      const passwordHash = (await deriveKey(password, salt, 64)).toString('hex');
      user = { id: randomUUID(), username };
      const result = db.run(`
        INSERT INTO users (id, username, salt, password_hash) VALUES (?, ?, ?, ?)
        ON CONFLICT (username) DO NOTHING`, user.id, username, salt, passwordHash);
      if (!result.changes) throw new RequestError(409, 'That username is already taken.');
    } else {
      const key = await deriveKey(password, user?.salt ?? fallbackSalt, 64);
      const storedKey = user ? Buffer.from(user.password_hash, 'hex') : fallbackHash;
      if (!timingSafeEqual(key, storedKey) || !user) {
        throw new RequestError(401, 'Username or password is incorrect.');
      }
    }
    const token = randomBytes(32).toString('hex');
    const now = Date.now();
    db.transaction(() => {
      db.run('DELETE FROM sessions WHERE expires_at <= ?', now);
      db.run('INSERT INTO sessions VALUES (?, ?, ?)', hashToken(token), user.id, now + sessionLifetime);
    });
    return { user: userView(user), token };
  }

  function conversationView(row, user) {
    if (row.kind !== 'direct') return { id: row.id, kind: row.kind, name: row.name };
    const peer = db.get(`
      SELECT username FROM users JOIN conversation_members ON conversation_members.user_id = users.id
      WHERE conversation_id = ? AND users.id != ?`, row.id, user.id);
    return { id: row.id, kind: row.kind, name: `@${peer.username}` };
  }

  function createConversation(user, body) {
    const direct = body.kind === 'direct';
    if (!direct && body.kind !== 'group') throw new RequestError(400, 'Choose Direct message or Group chat.');
    if (!Array.isArray(body.participantIds) || body.participantIds.some((id) => typeof id !== 'string')) {
      throw new RequestError(400, 'Select the people to add.');
    }
    const peers = [...new Set(body.participantIds)];
    if (peers.includes(user.id) || (direct ? peers.length !== 1 : peers.length < 2 || peers.length > 20)) {
      throw new RequestError(400, direct ? 'Select one other person.' : 'Select 2–20 other people.');
    }
    const people = [user.id, ...peers];
    const pair = direct ? people.toSorted().join(':') : null;
    const name = direct ? null : textField(body.name, 'Group name', 1, 60);
    return db.transaction(() => {
      if (direct) {
        const existing = db.get('SELECT * FROM conversations WHERE direct_pair = ?', pair);
        if (existing) return conversationView(existing, user);
      }
      if (peers.some((id) => !db.get('SELECT id FROM users WHERE id = ?', id))) {
        throw new RequestError(404, 'A selected user could not be found.');
      }
      const id = randomUUID();
      db.run('INSERT INTO conversations (id, kind, name, direct_pair) VALUES (?, ?, ?, ?)', id, body.kind, name, pair);
      for (const person of people) db.run('INSERT INTO conversation_members VALUES (?, ?)', id, person);
      return conversationView({ id, kind: body.kind, name }, user);
    });
  }

  function serverForMember(id, user) {
    const server = db.get(`
      SELECT servers.* FROM servers JOIN server_members ON server_members.server_id = servers.id
      WHERE servers.id = ? AND server_members.user_id = ?`, id, user.id);
    if (!server) throw new RequestError(404, 'Server unavailable.');
    return server;
  }

  function createChannel(serverId, name) {
    const id = randomUUID();
    const result = db.run(`
      INSERT INTO conversations (id, kind, name, server_id) VALUES (?, 'channel', ?, ?)
      ON CONFLICT (server_id, name) DO NOTHING`, id, name, serverId);
    if (!result.changes) throw new RequestError(409, 'That channel name is already in use.');
    return { id, name, kind: 'channel' };
  }

  function requireConversation(id, user) {
    const accessible = db.get(`
      SELECT id FROM conversations WHERE id = ? AND (
        EXISTS (SELECT 1 FROM conversation_members WHERE conversation_id = conversations.id AND user_id = ?)
        OR EXISTS (SELECT 1 FROM server_members WHERE server_id = conversations.server_id AND user_id = ?)
      )`, id, user.id, user.id);
    if (!accessible) throw new RequestError(404, 'Conversation unavailable.');
  }

  const messageFields = `SELECT messages.id, author_id AS authorId, users.username AS authorUsername,
    body, sent_at AS sentAt FROM messages JOIN users ON users.id = messages.author_id`;

  function attachmentView(row) {
    return { id: row.id, name: row.name, mediaType: row.mediaType, byteCount: Number(row.byteCount) };
  }

  function messageView(row) {
    const attachments = db.all(`
      SELECT attachments.id, original_name AS name, media_type AS mediaType, byte_count AS byteCount
      FROM attachments JOIN message_attachments ON message_attachments.attachment_id = attachments.id
      WHERE message_attachments.message_id = ? ORDER BY attachments.created_at, attachments.id`, row.id);
    return { ...row, attachments: attachments.map(attachmentView) };
  }

  function readMessagePage(conversationId, params) {
    const after = params.get('after');
    const before = params.get('before');
    if ((after !== null && before !== null) || [after, before].some((cursor) =>
      cursor !== null && (!/^\d+$/.test(cursor) || !Number.isSafeInteger(Number(cursor))))) {
      throw new RequestError(400, 'Invalid message cursor.');
    }
    const cursorFilter = after !== null ? 'AND messages.id > ?' : before !== null ? 'AND messages.id < ?' : '';
    const direction = after !== null ? 'ASC' : 'DESC';
    const argumentsForPage = [conversationId];
    if (cursorFilter) argumentsForPage.push(Number(after ?? before));
    argumentsForPage.push(pageSize + 1);
    const rows = db.all(`${messageFields} WHERE conversation_id = ? ${cursorFilter}
      ORDER BY messages.id ${direction} LIMIT ?`, ...argumentsForPage);
    const messages = rows.slice(0, pageSize).map(messageView);
    if (direction === 'DESC') messages.reverse();
    return { messages, hasMore: rows.length > pageSize };
  }

  function sendMessage(id, user, input) {
    const body = typeof input.body === 'string' ? input.body.trim() : '';
    if (body.length > 2000) throw new RequestError(400, 'Message must be 2,000 characters or fewer.');
    const requestedAttachmentIds = input.attachmentIds ?? [];
    if (!Array.isArray(requestedAttachmentIds) || requestedAttachmentIds.some((attachmentId) =>
      typeof attachmentId !== 'string' || !/^[a-f0-9-]{36}$/i.test(attachmentId))) {
      throw new RequestError(400, 'The attachment list is invalid.');
    }
    const attachmentIds = [...new Set(requestedAttachmentIds)];
    if (attachmentIds.length > maximumAttachmentsPerMessage) {
      throw new RequestError(400, `Attach no more than ${maximumAttachmentsPerMessage} files to a message.`);
    }
    if (!body && !attachmentIds.length) throw new RequestError(400, 'Add a message or an attachment.');
    const requestId = input.requestId;
    if (typeof requestId !== 'string' || !/^[a-f0-9-]{36}$/i.test(requestId)) {
      throw new RequestError(400, 'The message is missing a valid send identifier.');
    }
    return db.transaction(() => {
      const saved = db.get('SELECT message_id FROM message_requests WHERE conversation_id = ? AND author_id = ? AND request_id = ?',
        id, user.id, requestId);
      if (saved) {
        const message = messageView(db.get(`${messageFields} WHERE messages.id = ?`, saved.message_id));
        const savedIds = message.attachments.map((attachment) => attachment.id).toSorted();
        if (message.body !== body || savedIds.join(':') !== attachmentIds.toSorted().join(':')) {
          throw new RequestError(409, 'This message was already sent with different content.');
        }
        return message;
      }
      for (const attachmentId of attachmentIds) {
        const attachment = db.get(`
          SELECT attachments.id FROM attachments
          LEFT JOIN message_attachments ON message_attachments.attachment_id = attachments.id
          WHERE attachments.id = ? AND conversation_id = ? AND uploader_id = ?
            AND state = 'ready' AND message_attachments.attachment_id IS NULL`, attachmentId, id, user.id);
        if (!attachment) throw new RequestError(409, 'An attachment is unavailable or already sent.');
      }
      const result = db.run('INSERT INTO messages (conversation_id, author_id, body, sent_at) VALUES (?, ?, ?, ?)',
        id, user.id, body, new Date().toISOString());
      db.run('INSERT INTO message_requests VALUES (?, ?, ?, ?)', id, user.id, requestId, result.lastInsertRowid);
      for (const attachmentId of attachmentIds) {
        db.run('INSERT INTO message_attachments VALUES (?, ?)', result.lastInsertRowid, attachmentId);
      }
      return messageView(db.get(`${messageFields} WHERE messages.id = ?`, result.lastInsertRowid));
    });
  }

  async function uploadAttachment(req, conversationId, user, filename) {
    if (!stagingDirectory || !objectDirectory) throw new RequestError(503, 'Attachment storage is not configured.');
    await removeStaleAttachments();
    const mediaType = req.headers['content-type']?.split(';')[0]?.trim().toLowerCase();
    if (!allowedMediaTypes.has(mediaType)) {
      throw new RequestError(415, 'Attach a JPEG, PNG, HEIC, HEIF, or PDF file.');
    }
    const lengthText = req.headers['content-length'];
    if (!/^\d+$/.test(lengthText ?? '')) throw new RequestError(411, 'Include the attachment size.');
    const declaredLength = Number(lengthText);
    if (!Number.isSafeInteger(declaredLength) || declaredLength < 1 || declaredLength > maximumAttachmentBytes) {
      throw new RequestError(413, 'Attachments can be up to 10 MB.');
    }
    const name = attachmentName(filename);
    const id = randomUUID();
    const storageKey = `${id}.blob`;
    const temporaryPath = join(stagingDirectory, `${id}.part`);
    const finalPath = join(objectDirectory, storageKey);
    db.run(`INSERT INTO attachments
      (id, conversation_id, uploader_id, storage_key, original_name, media_type, byte_count, sha256, state, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, '', 'uploading', ?)`,
    id, conversationId, user.id, storageKey, name, mediaType, declaredLength, Date.now());

    const hash = createHash('sha256');
    let byteCount = 0;
    let prefix = Buffer.alloc(0);
    const meter = new Transform({
      transform(chunk, _encoding, callback) {
        byteCount += chunk.length;
        if (byteCount > maximumAttachmentBytes) return callback(new RequestError(413, 'Attachments can be up to 10 MB.'));
        if (prefix.length < 12) prefix = Buffer.concat([prefix, chunk.subarray(0, 12 - prefix.length)]);
        hash.update(chunk);
        callback(null, chunk);
      },
    });
    try {
      await pipeline(req, meter, createWriteStream(temporaryPath, { flags: 'wx', mode: 0o600 }));
      if (byteCount !== declaredLength) throw new RequestError(400, 'The attachment size did not match the upload.');
      if (!validAttachmentSignature(mediaType, prefix)) {
        throw new RequestError(415, 'The attachment contents do not match its file type.');
      }
      await rename(temporaryPath, finalPath);
      db.run(`UPDATE attachments SET byte_count = ?, sha256 = ?, state = 'ready' WHERE id = ?`,
        byteCount, hash.digest('hex'), id);
      return attachmentView({ id, name, mediaType, byteCount });
    } catch (error) {
      await Promise.all([rm(temporaryPath, { force: true }), rm(finalPath, { force: true })]);
      db.run('DELETE FROM attachments WHERE id = ?', id);
      throw error;
    }
  }

  async function downloadAttachment(res, attachmentId, user) {
    if (!objectDirectory) throw new RequestError(503, 'Attachment storage is not configured.');
    const attachment = db.get(`
      SELECT attachments.*, messages.conversation_id FROM attachments
      JOIN message_attachments ON message_attachments.attachment_id = attachments.id
      JOIN messages ON messages.id = message_attachments.message_id
      WHERE attachments.id = ? AND attachments.state = 'ready'`, attachmentId);
    if (!attachment) throw new RequestError(404, 'Attachment unavailable.');
    requireConversation(attachment.conversation_id, user);
    const path = join(objectDirectory, attachment.storage_key);
    const details = await stat(path).catch(() => null);
    if (!details?.isFile() || details.size !== Number(attachment.byte_count)) {
      throw new RequestError(404, 'Attachment unavailable.');
    }
    const encodedName = encodeURIComponent(attachment.original_name).replace(/[!'()*]/g,
      (character) => `%${character.charCodeAt(0).toString(16).toUpperCase()}`);
    res.writeHead(200, {
      'Content-Type': attachment.media_type,
      'Content-Length': details.size,
      'Content-Disposition': `inline; filename="attachment"; filename*=UTF-8''${encodedName}`,
      'Cache-Control': 'private, max-age=300',
      'X-Content-Type-Options': 'nosniff',
    });
    await pipeline(createReadStream(path), res);
  }

  async function route(req, res) {
    const method = req.method;
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname;
    if (method === 'GET' && path === '/health') return respond(res, 200, { status: 'ok' });
    if (method === 'POST' && (path === '/auth/register' || path === '/auth/login')) {
      const registering = path === '/auth/register';
      return respond(res, registering ? 201 : 200, await signIn(await jsonBody(req), registering));
    }

    const { user, tokenHash } = authenticate(req);
    if (method === 'GET' && path === '/me') return respond(res, 200, user);
    if (method === 'DELETE' && path === '/auth/session') {
      db.run('DELETE FROM sessions WHERE token_hash = ?', tokenHash);
      return respond(res, 200, { status: 'ok' });
    }
    if (method === 'GET' && path === '/people') {
      const username = normalizeUsername(url.searchParams.get('username'));
      const person = db.get('SELECT id, username FROM users WHERE username = ? AND id != ?', username, user.id);
      return respond(res, 200, person ? [person] : []);
    }
    if (path === '/conversations' && method === 'GET') {
      const conversations = db.all(`
        SELECT conversations.* FROM conversations JOIN conversation_members ON conversation_members.conversation_id = conversations.id
        WHERE user_id = ? ORDER BY (SELECT MAX(id) FROM messages WHERE conversation_id = conversations.id) DESC, kind, name, conversations.id`, user.id);
      return respond(res, 200, conversations.map((row) => conversationView(row, user)));
    }
    if (path === '/conversations' && method === 'POST') {
      return respond(res, 201, createConversation(user, await jsonBody(req)));
    }
    if (path === '/servers' && method === 'GET') {
      const servers = db.all(`
        SELECT servers.* FROM servers JOIN server_members ON server_members.server_id = servers.id
        WHERE server_members.user_id = ? ORDER BY name COLLATE NOCASE, id`, user.id);
      return respond(res, 200, servers.map((server) => serverView(server, user)));
    }
    if (path === '/servers' && method === 'POST') {
      const { name } = await jsonBody(req);
      const server = {
        id: randomUUID(), name: textField(name, 'Server name', 1, 60),
        owner_id: user.id, invite_code: randomBytes(8).toString('hex').toUpperCase(),
      };
      db.transaction(() => {
        db.run('INSERT INTO servers VALUES (?, ?, ?, ?)', server.id, server.name, user.id, server.invite_code);
        db.run('INSERT INTO server_members VALUES (?, ?)', server.id, user.id);
        createChannel(server.id, 'general');
      });
      return respond(res, 201, serverView(server, user));
    }
    if (path === '/servers/join' && method === 'POST') {
      const { code } = await jsonBody(req);
      const invite = textField(code, 'Join code', 16, 16).toUpperCase();
      const server = db.get('SELECT * FROM servers WHERE invite_code = ?', invite);
      if (!server) throw new RequestError(404, 'No server matches that code.');
      db.run('INSERT INTO server_members VALUES (?, ?) ON CONFLICT DO NOTHING', server.id, user.id);
      return respond(res, 200, serverView(server, user));
    }
    const channelRoute = /^\/servers\/([\w-]+)\/channels$/.exec(path);
    if (channelRoute && (method === 'GET' || method === 'POST')) {
      const server = serverForMember(channelRoute[1], user);
      if (method === 'GET') {
        const channels = db.all('SELECT id, kind, name FROM conversations WHERE server_id = ? ORDER BY name', server.id);
        return respond(res, 200, channels);
      }
      if (server.owner_id !== user.id) throw new RequestError(403, 'Only the server owner can add channels.');
      const request = await jsonBody(req);
      const name = textField(request.name, 'Channel name', 1, 32).toLowerCase();
      if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(name)) {
        throw new RequestError(400, 'Use lowercase letters or numbers with hyphens between words.');
      }
      return respond(res, 201, createChannel(server.id, name));
    }
    const messageRoute = /^\/conversations\/([\w-]+)\/messages$/.exec(path);
    if (messageRoute && (method === 'GET' || method === 'POST')) {
      const id = messageRoute[1];
      requireConversation(id, user);
      if (method === 'GET') return respond(res, 200, readMessagePage(id, url.searchParams));
      return respond(res, 201, sendMessage(id, user, await jsonBody(req)));
    }
    const attachmentUploadRoute = /^\/conversations\/([\w-]+)\/attachments$/.exec(path);
    if (attachmentUploadRoute && method === 'POST') {
      const id = attachmentUploadRoute[1];
      requireConversation(id, user);
      return respond(res, 201, await uploadAttachment(req, id, user, url.searchParams.get('filename')));
    }
    const attachmentDownloadRoute = /^\/attachments\/([\w-]+)$/.exec(path);
    if (attachmentDownloadRoute && method === 'GET') {
      return downloadAttachment(res, attachmentDownloadRoute[1], user);
    }
    throw new RequestError(404, 'Request not found.');
  }

  const server = createServer((req, res) => {
    route(req, res).catch((error) => {
      if (res.headersSent) return res.destroy(error);
      if (error instanceof RequestError) return respond(res, error.status, { error: error.message });
      console.error(error);
      respond(res, 500, { error: 'Chatbox encountered a server error.' });
    });
  });
  server.once('close', () => db.close());
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const databasePath = process.env.CHATBOX_DB ?? fileURLToPath(new URL('./data/chatbox.sqlite', import.meta.url));
  const blobDirectory = process.env.CHATBOX_BLOB_DIR ?? fileURLToPath(new URL('./data/blobs', import.meta.url));
  const host = process.env.CHATBOX_HOST ?? '127.0.0.1';
  const port = Number(process.env.CHATBOX_PORT ?? 8080);
  if (databasePath !== ':memory:') await mkdir(dirname(databasePath), { recursive: true });
  await mkdir(blobDirectory, { recursive: true });
  makeChatboxServer(databasePath, blobDirectory).listen(port, host,
    () => console.log(`Chatbox API listening on ${host}:${port}`));
}
