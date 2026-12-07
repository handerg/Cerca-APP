const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const os = require('node:os');

const PORT = Number(process.env.PORT || 3000);
const ADMIN_KEY = process.env.ADMIN_KEY || '';
const ADMIN_KEY_REQUIRED = process.env.ADMIN_KEY_REQUIRED === 'true';
const DATA_DIR = path.join(__dirname, 'data');
const DB_PATH = path.join(DATA_DIR, 'db.json');
const PUBLIC_HTML = path.join(__dirname, 'public', 'index.html');

if (ADMIN_KEY_REQUIRED && ADMIN_KEY.length < 32) {
  throw new Error('ADMIN_KEY must be configured with at least 32 characters.');
}

// SPKI DER prefix for raw 32-byte Ed25519 public key
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');

function roundMoney(value) {
  return Math.round(Number(value) * 100) / 100;
}

function normalizeCedula(raw) {
  return String(raw || '')
    .trim()
    .toUpperCase()
    .replace(/\s+/g, '');
}

function hashPin(pin, salt) {
  const s = salt || crypto.randomBytes(16).toString('hex');
  const derived = crypto.scryptSync(String(pin), s, 32).toString('hex');
  return `${s}:${derived}`;
}

function verifyPin(pin, stored) {
  if (!stored || !stored.includes(':')) return false;
  const [salt, expectedHex] = stored.split(':');
  const derived = crypto.scryptSync(String(pin), salt, 32);
  const expected = Buffer.from(expectedHex, 'hex');
  if (derived.length !== expected.length) return false;
  return crypto.timingSafeEqual(derived, expected);
}

function verifyEd25519(payload, signatureBase64, publicKeyBase64) {
  try {
    const rawPub = Buffer.from(publicKeyBase64, 'base64');
    const rawSig = Buffer.from(signatureBase64, 'base64');
    if (rawPub.length !== 32 || rawSig.length !== 64) return false;
    const keyObj = crypto.createPublicKey({
      key: Buffer.concat([ED25519_SPKI_PREFIX, rawPub]),
      format: 'der',
      type: 'spki',
    });
    return crypto.verify(null, Buffer.from(payload, 'utf8'), keyObj, rawSig);
  } catch {
    return false;
  }
}

function createDefaultDb() {
  const now = new Date().toISOString();
  return {
    users: {
      'V-30.851.791': {
        cedula: 'V-30.851.791',
        name: 'Hander Gonzalez',
        pinHash: hashPin('1234'),
        publicKeyBase64: null,
        balance: 50.0,
        createdAt: now,
        lastSyncAt: now,
      },
      'V-25.123.456': {
        cedula: 'V-25.123.456',
        name: 'Comercio Demo',
        pinHash: hashPin('1234'),
        publicKeyBase64: null,
        balance: 100.0,
        createdAt: now,
        lastSyncAt: now,
      },
    },
    sessions: {},
    transactions: [
      {
        txId: 'TX-INIT-001',
        fromUser: 'SISTEMA',
        fromName: 'Recarga Inicial',
        toUser: 'V-30.851.791',
        toName: 'Hander Gonzalez',
        amount: 50.0,
        concept: 'Saldo inicial de cuenta',
        timestamp: Date.now() - 3600000,
        signatureBase64: '',
        publicKeyBase64: '',
        verified: true,
        receiverCredited: true,
        settledAt: now,
        type: 'topup',
      },
    ],
  };
}

function loadDb() {
  fs.mkdirSync(DATA_DIR, { recursive: true });
  if (!fs.existsSync(DB_PATH)) {
    const initial = createDefaultDb();
    saveDb(initial);
    return initial;
  }
  const raw = fs.readFileSync(DB_PATH, 'utf8');
  const parsed = JSON.parse(raw);
  parsed.users = parsed.users || {};
  parsed.sessions = parsed.sessions || {};
  parsed.transactions = parsed.transactions || [];
  return parsed;
}

function saveDb(db) {
  fs.mkdirSync(DATA_DIR, { recursive: true });
  const tmpPath = `${DB_PATH}.tmp`;
  fs.writeFileSync(tmpPath, JSON.stringify(db, null, 2), 'utf8');
  fs.renameSync(tmpPath, DB_PATH);
}

let db = loadDb();

function getLanAddresses() {
  const nets = os.networkInterfaces();
  const ips = [];
  for (const name of Object.keys(nets)) {
    for (const net of nets[name] || []) {
      if (net.family === 'IPv4' && !net.internal && !net.address.startsWith('169.254.')) {
        ips.push({ iface: name, ip: net.address, url: `http://${net.address}:${PORT}` });
      }
    }
  }
  return ips;
}

function sanitizeUser(user) {
  return {
    cedula: user.cedula,
    name: user.name,
    balance: roundMoney(user.balance),
    hasPublicKey: Boolean(user.publicKeyBase64),
    publicKeyFingerprint: user.publicKeyBase64
      ? user.publicKeyBase64.slice(0, 12) + '...'
      : null,
    createdAt: user.createdAt,
    lastSyncAt: user.lastSyncAt,
  };
}

function getUserTransactions(cedula) {
  return db.transactions
    .filter((tx) => tx.fromUser === cedula || tx.toUser === cedula)
    .sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0))
    .slice(0, 100)
    .map((tx) => {
      const isIncoming = tx.toUser === cedula && tx.fromUser !== cedula;
      return {
        txId: tx.txId,
        fromUser: tx.fromUser,
        fromName: tx.fromName || tx.fromUser,
        toUser: tx.toUser || '',
        toName: tx.toName || tx.concept || 'Punto Cercano',
        amount: isIncoming ? roundMoney(tx.amount) : -roundMoney(tx.amount),
        concept: tx.concept || (isIncoming ? `Cobro de ${tx.fromName || tx.fromUser}` : 'Pago Cerca'),
        timestamp: tx.timestamp,
        synced: true,
        verified: Boolean(tx.verified),
        type: tx.type || 'payment',
      };
    });
}

function issueToken(cedula) {
  const token = crypto.randomBytes(24).toString('hex');
  db.sessions[token] = { cedula, createdAt: new Date().toISOString() };
  saveDb(db);
  return token;
}

function getAuthUser(req) {
  const auth = req.headers.authorization || '';
  if (!auth.startsWith('Bearer ')) return null;
  const token = auth.slice(7).trim();
  const session = db.sessions[token];
  if (!session) return null;
  return db.users[session.cedula] || null;
}

function isAdminAuthorized(req) {
  if (!ADMIN_KEY) return !ADMIN_KEY_REQUIRED;
  const authorization = req.headers.authorization || '';
  if (!authorization.startsWith('Bearer ')) return false;
  const provided = Buffer.from(authorization.slice(7).trim());
  const expected = Buffer.from(ADMIN_KEY);
  return provided.length === expected.length && crypto.timingSafeEqual(provided, expected);
}

function sendJson(res, statusCode, data) {
  const body = JSON.stringify(data);
  res.writeHead(statusCode, {
    'Content-Type': 'application/json; charset=utf-8',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, Authorization',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  });
  res.end(body);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let raw = '';
    req.on('data', (chunk) => {
      raw += chunk;
      if (raw.length > 1e6) {
        reject(new Error('Body too large'));
        req.destroy();
      }
    });
    req.on('end', () => {
      if (!raw.trim()) return resolve({});
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(new Error('Invalid JSON'));
      }
    });
    req.on('error', reject);
  });
}

function settleOfflineTransaction(tx) {
  const txId = String(tx.txId || '').trim();
  const fromUser = normalizeCedula(tx.fromUser);
  const toUser = tx.toUser ? normalizeCedula(tx.toUser) : '';
  const amount = roundMoney(tx.amount);
  const timestamp = Number(tx.timestamp);
  const signatureBase64 = String(tx.sig || tx.signatureBase64 || '').trim();
  const publicKeyBase64 = String(tx.pub || tx.publicKeyBase64 || '').trim();
  const concept = String(tx.concept || tx.title || 'Pago Cerca').trim().slice(0, 80);

  if (!txId || !fromUser || !Number.isFinite(amount) || amount <= 0 || !Number.isFinite(timestamp)) {
    return { status: 'rejected', txId, reason: 'invalid_fields' };
  }

  // Verify Ed25519 signature over canonical payload
  const payload = `${txId}|${fromUser}|${amount.toFixed(2)}|${timestamp}`;
  const sigValid = verifyEd25519(payload, signatureBase64, publicKeyBase64);
  if (!sigValid) {
    return { status: 'rejected', txId, reason: 'invalid_signature' };
  }

  const payer = db.users[fromUser];
  if (payer && payer.publicKeyBase64 && payer.publicKeyBase64 !== publicKeyBase64) {
    return { status: 'rejected', txId, reason: 'public_key_mismatch' };
  }

  // Check if transaction was already recorded (idempotent settlement)
  const existing = db.transactions.find((t) => t.txId === txId);
  if (existing) {
    // If payer synced before receiver, credit receiver now once receiver reports it
    if (!existing.receiverCredited && toUser && toUser !== fromUser && db.users[toUser]) {
      const receiver = db.users[toUser];
      receiver.balance = roundMoney(receiver.balance + existing.amount);
      existing.toUser = toUser;
      existing.toName = receiver.name;
      existing.receiverCredited = true;
      return { status: 'settled', txId };
    }
    return { status: 'already_settled', txId };
  }

  // New transaction: settle payer debit and (if known) receiver credit
  if (payer) {
    if (!payer.publicKeyBase64) {
      payer.publicKeyBase64 = publicKeyBase64;
    }
    payer.balance = roundMoney(payer.balance - amount);
  }

  let receiverCredited = false;
  let toName = concept || 'Punto Cercano';
  if (toUser && toUser !== fromUser && db.users[toUser]) {
    const receiver = db.users[toUser];
    receiver.balance = roundMoney(receiver.balance + amount);
    toName = receiver.name;
    receiverCredited = true;
  }

  db.transactions.push({
    txId,
    fromUser,
    fromName: payer ? payer.name : fromUser,
    toUser: toUser || '',
    toName,
    amount,
    concept,
    timestamp,
    signatureBase64,
    publicKeyBase64,
    verified: true,
    receiverCredited,
    settledAt: new Date().toISOString(),
    type: 'payment',
  });

  return { status: 'settled', txId };
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const pathname = url.pathname;

  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    });
    return res.end();
  }

  if (pathname.startsWith('/api/admin/') && !isAdminAuthorized(req)) {
    return sendJson(res, 401, { error: 'Se requiere la clave de administrador.' });
  }

  try {
    // Admin web dashboard
    if (req.method === 'GET' && (pathname === '/' || pathname === '/index.html')) {
      const html = fs.readFileSync(PUBLIC_HTML, 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end(html);
    }

    // Health check
    if (req.method === 'GET' && pathname === '/api/health') {
      return sendJson(res, 200, {
        ok: true,
        service: 'Cerca Server',
        time: new Date().toISOString(),
        usersCount: Object.keys(db.users).length,
      });
    }

    // Register user
    if (req.method === 'POST' && pathname === '/api/auth/register') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const name = String(body.name || '').trim();
      const pin = String(body.pin || '').trim();
      const publicKeyBase64 = body.publicKeyBase64 ? String(body.publicKeyBase64).trim() : null;

      if (!cedula || cedula.length < 4) {
        return sendJson(res, 400, { error: 'Ingresa una cédula válida (ej. V-30.851.791)' });
      }
      if (!name || name.length < 2) {
        return sendJson(res, 400, { error: 'Ingresa tu nombre completo' });
      }
      if (!pin || pin.length < 4) {
        return sendJson(res, 400, { error: 'El PIN debe tener al menos 4 dígitos' });
      }
      if (db.users[cedula]) {
        return sendJson(res, 409, { error: 'Esta cédula ya está registrada. Inicia sesión.' });
      }

      const now = new Date().toISOString();
      const user = {
        cedula,
        name,
        pinHash: hashPin(pin),
        publicKeyBase64,
        balance: 0.0,
        createdAt: now,
        lastSyncAt: now,
      };
      db.users[cedula] = user;
      const token = issueToken(cedula);
      saveDb(db);

      return sendJson(res, 201, {
        token,
        user: sanitizeUser(user),
        transactions: getUserTransactions(cedula),
      });
    }

    // Login user
    if (req.method === 'POST' && pathname === '/api/auth/login') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const pin = String(body.pin || '').trim();
      const publicKeyBase64 = body.publicKeyBase64 ? String(body.publicKeyBase64).trim() : null;

      const user = db.users[cedula];
      if (!user || !verifyPin(pin, user.pinHash)) {
        return sendJson(res, 401, { error: 'Cédula o PIN incorrectos' });
      }

      if (publicKeyBase64) {
        user.publicKeyBase64 = publicKeyBase64;
      }
      user.lastSyncAt = new Date().toISOString();
      const token = issueToken(cedula);
      saveDb(db);

      return sendJson(res, 200, {
        token,
        user: sanitizeUser(user),
        transactions: getUserTransactions(cedula),
      });
    }

    // Sync offline transactions & refresh balance
    if (req.method === 'POST' && pathname === '/api/sync') {
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }

      const body = await readBody(req);
      if (body.publicKeyBase64 && !user.publicKeyBase64) {
        user.publicKeyBase64 = String(body.publicKeyBase64).trim();
      }

      const pending = Array.isArray(body.pendingTransactions) ? body.pendingTransactions : [];
      const syncedTxIds = [];
      const rejectedTxs = [];

      for (const tx of pending) {
        const result = settleOfflineTransaction(tx);
        if (result.status === 'settled' || result.status === 'already_settled') {
          syncedTxIds.push(result.txId);
        } else {
          rejectedTxs.push({ txId: result.txId, reason: result.reason });
        }
      }

      user.lastSyncAt = new Date().toISOString();
      saveDb(db);

      return sendJson(res, 200, {
        user: sanitizeUser(user),
        syncedTxIds,
        rejectedTxs,
        transactions: getUserTransactions(user.cedula),
        serverTime: user.lastSyncAt,
      });
    }

    // Admin API: full dashboard state
    if (req.method === 'GET' && pathname === '/api/admin/state') {
      const users = Object.values(db.users)
        .map(sanitizeUser)
        .sort((a, b) => a.name.localeCompare(b.name));
      const transactions = [...db.transactions]
        .sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0))
        .slice(0, 100);
      return sendJson(res, 200, {
        lanAddresses: getLanAddresses(),
        port: PORT,
        users,
        transactions,
      });
    }

    // Admin API: create user from dashboard
    if (req.method === 'POST' && pathname === '/api/admin/users') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const name = String(body.name || '').trim();
      const pin = String(body.pin || '1234').trim();
      const initialBalance = roundMoney(body.balance || 0);

      if (!cedula || !name || pin.length < 4) {
        return sendJson(res, 400, { error: 'Datos incompletos (cédula, nombre y PIN de 4+ dígitos)' });
      }
      if (db.users[cedula]) {
        return sendJson(res, 409, { error: 'Ya existe un usuario con esa cédula' });
      }

      const now = new Date().toISOString();
      db.users[cedula] = {
        cedula,
        name,
        pinHash: hashPin(pin),
        publicKeyBase64: null,
        balance: initialBalance,
        createdAt: now,
        lastSyncAt: now,
      };

      if (initialBalance > 0) {
        db.transactions.push({
          txId: `TX-TOPUP-${Date.now()}`,
          fromUser: 'SISTEMA',
          fromName: 'Recarga Central',
          toUser: cedula,
          toName: name,
          amount: initialBalance,
          concept: 'Saldo inicial asignado',
          timestamp: Date.now(),
          signatureBase64: '',
          publicKeyBase64: '',
          verified: true,
          receiverCredited: true,
          settledAt: now,
          type: 'topup',
        });
      }

      saveDb(db);
      return sendJson(res, 201, { user: sanitizeUser(db.users[cedula]) });
    }

    // Admin API: credit/top-up a user's balance
    if (req.method === 'POST' && pathname === '/api/admin/topup') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const amount = roundMoney(body.amount);
      const concept = String(body.concept || 'Recarga de saldo').trim().slice(0, 80);

      const user = db.users[cedula];
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      if (!Number.isFinite(amount) || amount <= 0) {
        return sendJson(res, 400, { error: 'Monto inválido' });
      }

      const now = new Date().toISOString();
      user.balance = roundMoney(user.balance + amount);
      db.transactions.push({
        txId: `TX-TOPUP-${Date.now()}`,
        fromUser: 'SISTEMA',
        fromName: 'Recarga Central',
        toUser: cedula,
        toName: user.name,
        amount,
        concept,
        timestamp: Date.now(),
        signatureBase64: '',
        publicKeyBase64: '',
        verified: true,
        receiverCredited: true,
        settledAt: now,
        type: 'topup',
      });
      saveDb(db);

      return sendJson(res, 200, { user: sanitizeUser(user) });
    }

    return sendJson(res, 404, { error: 'Ruta no encontrada' });
  } catch (err) {
    console.error('[Cerca Server Error]', err);
    return sendJson(res, 500, { error: err.message || 'Error interno del servidor' });
  }
});

server.listen(PORT, '0.0.0.0', () => {
  console.log('\n================================================');
  console.log('  CERCA SERVER ACTIVO');
  console.log('================================================');
  console.log(`  Panel local:  http://localhost:${PORT}`);
  for (const addr of getLanAddresses()) {
    console.log(`  Red Wi-Fi:    ${addr.url}  (${addr.iface})`);
  }
  console.log(`  Base de datos: ${DB_PATH}`);
  console.log('================================================\n');
});
