import { createHash, randomBytes, randomUUID, scrypt, timingSafeEqual } from 'node:crypto';
import { mkdir } from 'node:fs/promises';
import { createServer } from 'node:http';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';
import { openStore } from './store.mjs';

const deriveKey = promisify(scrypt);
const pageSize = 50;
const sessionLifetime = 7 * 24 * 60 * 60 * 1000;
const fallbackSalt = randomBytes(16).toString('hex');
const fallbackHash = randomBytes(64);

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

const userView = ({ id, username }) => ({ id, username });
const serverView = (server, user) => ({
  id: server.id,
  name: server.name,
  isOwner: server.owner_id === user.id,
  inviteCode: server.owner_id === user.id ? server.invite_code : null,
});

export function makeChatboxServer(databasePath) {
  const db = openStore(databasePath);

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
    const messages = rows.slice(0, pageSize);
    if (direction === 'DESC') messages.reverse();
    return { messages, hasMore: rows.length > pageSize };
  }

  function sendMessage(id, user, input) {
    const body = textField(input.body, 'Message', 1, 2000);
    const requestId = input.requestId;
    if (typeof requestId !== 'string' || !/^[a-f0-9-]{36}$/i.test(requestId)) {
      throw new RequestError(400, 'The message is missing a valid send identifier.');
    }
    return db.transaction(() => {
      const saved = db.get('SELECT message_id FROM message_requests WHERE conversation_id = ? AND author_id = ? AND request_id = ?',
        id, user.id, requestId);
      if (saved) {
        const message = db.get(`${messageFields} WHERE messages.id = ?`, saved.message_id);
        if (message.body !== body) throw new RequestError(409, 'This message was already sent with different text.');
        return message;
      }
      const result = db.run('INSERT INTO messages (conversation_id, author_id, body, sent_at) VALUES (?, ?, ?, ?)',
        id, user.id, body, new Date().toISOString());
      db.run('INSERT INTO message_requests VALUES (?, ?, ?, ?)', id, user.id, requestId, result.lastInsertRowid);
      return db.get(`${messageFields} WHERE messages.id = ?`, result.lastInsertRowid);
    });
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
    throw new RequestError(404, 'Request not found.');
  }

  const server = createServer((req, res) => {
    route(req, res).catch((error) => {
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
  const host = process.env.CHATBOX_HOST ?? '127.0.0.1';
  const port = Number(process.env.CHATBOX_PORT ?? 8080);
  if (databasePath !== ':memory:') await mkdir(dirname(databasePath), { recursive: true });
  makeChatboxServer(databasePath).listen(port, host, () => console.log(`Chatbox API listening on ${host}:${port}`));
}
