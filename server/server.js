const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const os = require('node:os');
const { spawn } = require('node:child_process');

const PORT = Number(process.env.PORT || 3000);
const ADMIN_KEY = process.env.ADMIN_KEY || '';
const ADMIN_KEY_REQUIRED = process.env.ADMIN_KEY_REQUIRED === 'true';
const GITHUB_WEBHOOK_SECRET = process.env.GITHUB_WEBHOOK_SECRET || '';
const DATA_DIR = path.join(__dirname, 'data');
const DB_PATH = path.join(DATA_DIR, 'db.json');
const PUBLIC_HTML = path.join(__dirname, 'public', 'index.html');
const LANDING_HTML = path.join(__dirname, 'public', 'landing.html');
const PUBLIC_ICON = path.join(__dirname, 'public', 'cerca-icon.png');
const RELEASES_DIR = path.join(__dirname, 'public', 'releases');
const VERSION_JSON_PATH = path.join(RELEASES_DIR, 'version.json');
const LATEST_APK_PATH = path.join(RELEASES_DIR, 'cerca-latest.apk');

if (ADMIN_KEY_REQUIRED && ADMIN_KEY.length < 32) {
  throw new Error('ADMIN_KEY must be configured with at least 32 characters.');
}

// SPKI DER prefix for raw 32-byte Ed25519 public key
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const ACCOUNT_ID = /^[A-Z0-9][A-Z0-9.-]{3,39}$/;
const MAX_AMOUNT_MINOR = 9_000_000_000_000;

function roundMoney(value) {
  return Math.round(Number(value) * 100) / 100;
}

function normalizeCedula(raw) {
  const cleaned = String(raw || '')
    .trim()
    .toUpperCase()
    .replace(/\s+/g, '');
  if (/^\d{5,10}$/.test(cleaned)) {
    return `V-${cleaned}`;
  }
  const veMatch = cleaned.match(/^([VEJG])-?([\d.]{5,14})$/);
  if (veMatch) {
    return `${veMatch[1]}-${veMatch[2].replace(/\./g, '')}`;
  }
  return cleaned;
}

function cedulaDigitsKey(raw) {
  return String(raw || '')
    .trim()
    .toUpperCase()
    .replace(/[\s.\-]/g, '');
}

function findUserByCedula(raw) {
  const norm = normalizeCedula(raw);
  if (db.users[norm]) return db.users[norm];
  const targetKey = cedulaDigitsKey(norm);
  const plainDigits = targetKey.replace(/^[VEJG]/, '');
  for (const u of Object.values(db.users)) {
    const k = cedulaDigitsKey(u.cedula);
    if (k === targetKey || (plainDigits.length >= 5 && k.replace(/^[VEJG]/, '') === plainDigits)) {
      return u;
    }
  }
  return null;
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
    rejectedPayments: {},
    requests: [],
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
  parsed.rejectedPayments = parsed.rejectedPayments || {};
  parsed.requests = parsed.requests || [];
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
    avatarBase64: user.avatarBase64 || null,
    bankData: user.bankData || { bank: '', phone: '', accountNumber: '' },
    kycVerified: Boolean(user.kycVerified),
    kycDocumentName: user.kycDocumentName || null,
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

function settleOfflineTransaction(state, actor, tx) {
  const txId = typeof tx?.txId === 'string' ? tx.txId : '';
  const reject = (reason) => ({ status: 'rejected', txId, reason });
  if (!tx || typeof tx !== 'object' || Array.isArray(tx)) return reject('invalid_fields');
  if (tx.version !== 2 || tx.currency !== 'USD') return reject('unsupported_payment_version');

  const { fromUser, toUser, amountMinor, timestamp, sig: signatureBase64, pub: publicKeyBase64 } = tx;
  if (
    !/^TX-[a-f0-9]{32}$/.test(txId) ||
    typeof fromUser !== 'string' || !ACCOUNT_ID.test(fromUser) ||
    typeof toUser !== 'string' || !ACCOUNT_ID.test(toUser) ||
    fromUser === toUser ||
    !Number.isSafeInteger(amountMinor) || amountMinor <= 0 || amountMinor > MAX_AMOUNT_MINOR ||
    !Number.isSafeInteger(timestamp) || timestamp <= 0 ||
    !isPublicKey(publicKeyBase64) || typeof signatureBase64 !== 'string' ||
    !/^[A-Za-z0-9+/]{86}==$/.test(signatureBase64)
  ) return reject('invalid_fields');
  if (actor !== fromUser && actor !== toUser) return reject('not_payment_participant');

  const payload = `2|${txId}|${fromUser}|${toUser}|USD|${amountMinor}|${timestamp}`;
  if (!verifyEd25519(payload, signatureBase64, publicKeyBase64)) return reject('invalid_signature');
  const paymentHash = crypto.createHash('sha256').update(payload).update(publicKeyBase64).digest('hex');

  const existing = state.transactions.find((record) => record.txId === txId);
  if (existing) {
    return existing.paymentHash === paymentHash
      ? { status: 'already_settled', txId }
      : reject('payment_conflict');
  }
  const rejected = state.rejectedPayments[txId];
  if (rejected) {
    return reject(rejected.paymentHash === paymentHash ? rejected.reason : 'payment_conflict');
  }

  const payer = state.users[fromUser];
  const receiver = state.users[toUser];
  if (!payer) return reject('account_not_found');
  if (payer.publicKeyBase64 !== publicKeyBase64) return reject('public_key_mismatch');
  if (!receiver) {
    state.rejectedPayments[txId] = { paymentHash, reason: 'account_not_found' };
    return reject('account_not_found');
  }

  const payerMinor = Math.round(payer.balance * 100);
  const receiverMinor = Math.round(receiver.balance * 100);
  if (!Number.isSafeInteger(payerMinor) || !Number.isSafeInteger(receiverMinor)) {
    return reject('invalid_account_balance');
  }
  const reason = payerMinor < amountMinor
    ? 'insufficient_funds'
    : receiverMinor + amountMinor > MAX_AMOUNT_MINOR ? 'balance_limit' : null;
  if (reason) {
    state.rejectedPayments[txId] = { paymentHash, reason };
    return reject(reason);
  }

  payer.balance = (payerMinor - amountMinor) / 100;
  receiver.balance = (receiverMinor + amountMinor) / 100;
  const concept = typeof tx.concept === 'string' ? tx.concept.trim().slice(0, 80) : '';
  state.transactions.push({
    version: 2,
    txId,
    fromUser,
    fromName: payer.name,
    toUser,
    toName: receiver.name,
    amount: amountMinor / 100,
    amountMinor,
    currency: 'USD',
    concept: concept || 'Pago Cerca',
    timestamp,
    signatureBase64,
    publicKeyBase64,
    verified: true,
    receiverCredited: true,
    paymentHash,
    settledAt: new Date().toISOString(),
    type: 'payment',
  });

  return { status: 'settled', txId };
}

function isPublicKey(value) {
  return typeof value === 'string' &&
    /^[A-Za-z0-9+/]{43}=$/.test(value) &&
    Buffer.from(value, 'base64').toString('base64') === value;
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const pathname = url.pathname;

  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
    });
    return res.end();
  }

  if (pathname.startsWith('/api/admin/') && !isAdminAuthorized(req)) {
    return sendJson(res, 401, { error: 'Se requiere la clave de administrador.' });
  }

  try {
    // Public landing page
    if (req.method === 'GET' && (pathname === '/' || pathname === '/index.html')) {
      const target = fs.existsSync(LANDING_HTML) ? LANDING_HTML : PUBLIC_HTML;
      const html = fs.readFileSync(target, 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end(html);
    }

    // Admin web dashboard
    if (req.method === 'GET' && (pathname === '/admin' || pathname === '/admin/')) {
      const html = fs.readFileSync(PUBLIC_HTML, 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end(html);
    }

    // Static image assets for landing page
    if (req.method === 'GET' && pathname.startsWith('/assets/')) {
      const safeName = path.basename(pathname);
      const assetPath = safeName === 'cerca-icon.png'
        ? PUBLIC_ICON
        : path.join(__dirname, 'public', 'assets', safeName);
      if (!fs.existsSync(assetPath)) {
        return sendJson(res, 404, { error: 'Archivo no encontrado' });
      }
      const ext = path.extname(safeName).toLowerCase();
      const mime = ext === '.jpg' || ext === '.jpeg'
        ? 'image/jpeg'
        : ext === '.webp'
          ? 'image/webp'
          : 'image/png';
      const stat = fs.statSync(assetPath);
      res.writeHead(200, {
        'Content-Type': mime,
        'Content-Length': stat.size,
        'Cache-Control': 'public, max-age=86400',
      });
      return fs.createReadStream(assetPath).pipe(res);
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

    // GitHub Webhook auto-deploy (HMAC-SHA256 verified)
    if (req.method === 'POST' && pathname === '/api/deploy/webhook') {
      if (!GITHUB_WEBHOOK_SECRET) {
        return sendJson(res, 503, { error: 'Webhook no configurado.' });
      }
      const rawBuf = await new Promise((resolve, reject) => {
        const chunks = [];
        let size = 0;
        req.on('data', (c) => {
          size += c.length;
          if (size > 2e6) {
            reject(new Error('Payload too large'));
            req.destroy();
            return;
          }
          chunks.push(c);
        });
        req.on('end', () => resolve(Buffer.concat(chunks)));
        req.on('error', reject);
      });

      const sigHeader = String(req.headers['x-hub-signature-256'] || '');
      const expected = 'sha256=' + crypto
        .createHmac('sha256', GITHUB_WEBHOOK_SECRET)
        .update(rawBuf)
        .digest('hex');
      const sigBuf = Buffer.from(sigHeader);
      const expBuf = Buffer.from(expected);
      if (sigBuf.length !== expBuf.length || !crypto.timingSafeEqual(sigBuf, expBuf)) {
        return sendJson(res, 401, { error: 'Firma de webhook inválida.' });
      }

      const event = String(req.headers['x-github-event'] || '');
      if (event === 'ping') {
        return sendJson(res, 200, { ok: true, pong: true });
      }
      if (event !== 'push') {
        return sendJson(res, 200, { ok: true, ignored: event });
      }

      let payload = {};
      try {
        payload = JSON.parse(rawBuf.toString('utf8'));
      } catch {}
      if (payload.ref && payload.ref !== 'refs/heads/main') {
        return sendJson(res, 200, { ok: true, ignoredRef: payload.ref });
      }

      const repoName = String(payload.repository?.full_name || '').toLowerCase();
      const deployScript = repoName === 'handerg/qubit'
        ? '/usr/local/bin/qubit-autodeploy.sh'
        : '/opt/cerca-server/auto-deploy.sh';

      const child = spawn('sudo', ['-n', deployScript], {
        detached: true,
        stdio: 'ignore',
      });
      child.unref();
      return sendJson(res, 202, { ok: true, deploying: true, repo: repoName || 'handerg/cerca-app' });
    }

    // App version metadata for auto-updates
    if (req.method === 'GET' && pathname === '/api/app/version') {
      if (!fs.existsSync(VERSION_JSON_PATH)) {
        return sendJson(res, 404, { error: 'No hay versión publicada todavía' });
      }
      const meta = JSON.parse(fs.readFileSync(VERSION_JSON_PATH, 'utf8'));
      const hasExternalUrl = Boolean(meta.downloadUrl && /^https?:\/\//i.test(meta.downloadUrl));
      const apkExists = hasExternalUrl || fs.existsSync(LATEST_APK_PATH);
      const apkSize = meta.apkSize || (fs.existsSync(LATEST_APK_PATH) ? fs.statSync(LATEST_APK_PATH).size : 0);
      return sendJson(res, 200, {
        ...meta,
        apkAvailable: apkExists,
        apkSize,
        apkUrl: hasExternalUrl ? meta.downloadUrl : '/downloads/cerca-latest.apk',
      });
    }

    // Latest APK download (redirects to CDN/GitHub Release if configured)
    if (req.method === 'GET' && pathname === '/downloads/cerca-latest.apk') {
      if (fs.existsSync(VERSION_JSON_PATH)) {
        try {
          const meta = JSON.parse(fs.readFileSync(VERSION_JSON_PATH, 'utf8'));
          if (meta.downloadUrl && /^https?:\/\//i.test(meta.downloadUrl)) {
            res.writeHead(302, {
              Location: meta.downloadUrl,
              'Cache-Control': 'no-cache',
            });
            return res.end();
          }
        } catch {}
      }
      if (!fs.existsSync(LATEST_APK_PATH)) {
        return sendJson(res, 404, { error: 'APK no disponible en el servidor' });
      }
      const stat = fs.statSync(LATEST_APK_PATH);
      res.writeHead(200, {
        'Content-Type': 'application/vnd.android.package-archive',
        'Content-Length': stat.size,
        'Content-Disposition': 'attachment; filename="cerca-latest.apk"',
        'Cache-Control': 'no-cache',
      });
      return fs.createReadStream(LATEST_APK_PATH).pipe(res);
    }

    // Register user
    if (req.method === 'POST' && pathname === '/api/auth/register') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const name = String(body.name || '').trim();
      const pin = String(body.pin || '').trim();
      const publicKeyBase64 = body.publicKeyBase64 ? String(body.publicKeyBase64).trim() : null;

      if (!ACCOUNT_ID.test(cedula)) {
        return sendJson(res, 400, { error: 'Ingresa una cédula válida (ej. V-30.851.791)' });
      }
      if (!name || name.length < 2) {
        return sendJson(res, 400, { error: 'Ingresa tu nombre completo' });
      }
      if (!pin || pin.length < 4) {
        return sendJson(res, 400, { error: 'El PIN debe tener al menos 4 dígitos' });
      }
      if (publicKeyBase64 && !isPublicKey(publicKeyBase64)) {
        return sendJson(res, 400, { error: 'Clave pública inválida.' });
      }
      if (findUserByCedula(cedula)) {
        return sendJson(res, 409, { error: 'Esta cédula ya está registrada. Inicia sesión.' });
      }

      const now = new Date().toISOString();
      const user = {
        cedula,
        name,
        pinHash: hashPin(pin),
        publicKeyBase64,
        balance: 0.0,
        avatarBase64: null,
        bankData: { bank: '', phone: '', accountNumber: '' },
        kycVerified: Boolean(body.kycVerified),
        kycDocumentName: body.kycDocumentName ? String(body.kycDocumentName).trim().slice(0, 80) : null,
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

      const user = findUserByCedula(cedula);
      if (!user || !verifyPin(pin, user.pinHash)) {
        return sendJson(res, 401, { error: 'Cédula o PIN incorrectos' });
      }

      if (publicKeyBase64 && !isPublicKey(publicKeyBase64)) {
        return sendJson(res, 400, { error: 'Clave pública inválida.' });
      }
      if (publicKeyBase64 && user.publicKeyBase64 && publicKeyBase64 !== user.publicKeyBase64) {
        return sendJson(res, 409, { error: 'La cuenta ya tiene otro dispositivo vinculado.' });
      }
      if (publicKeyBase64 && !user.publicKeyBase64) {
        user.publicKeyBase64 = publicKeyBase64;
      }
      user.lastSyncAt = new Date().toISOString();
      const token = issueToken(user.cedula);
      saveDb(db);

      return sendJson(res, 200, {
        token,
        user: sanitizeUser(user),
        transactions: getUserTransactions(user.cedula),
      });
    }

    // Update user profile (photo, bank data, KYC)
    if (req.method === 'POST' && pathname === '/api/profile') {
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }
      const body = await readBody(req);
      if (typeof body.name === 'string' && body.name.trim().length >= 2) {
        user.name = body.name.trim().slice(0, 60);
      }
      if (typeof body.avatarBase64 === 'string') {
        if (body.avatarBase64.length > 350000) {
          return sendJson(res, 400, { error: 'La foto de perfil es demasiado pesada.' });
        }
        user.avatarBase64 = body.avatarBase64.trim() || null;
      }
      if (body.bankData && typeof body.bankData === 'object') {
        user.bankData = {
          bank: String(body.bankData.bank || '').trim().slice(0, 50),
          phone: String(body.bankData.phone || '').trim().slice(0, 24),
          accountNumber: String(body.bankData.accountNumber || '').replace(/[^\d]/g, '').slice(0, 24),
        };
      }
      if (body.kycVerified === true) {
        user.kycVerified = true;
        if (body.kycDocumentName) {
          user.kycDocumentName = String(body.kycDocumentName).trim().slice(0, 80);
        }
      }
      saveDb(db);
      return sendJson(res, 200, { user: sanitizeUser(user) });
    }

    // Change user PIN
    if (req.method === 'POST' && pathname === '/api/auth/change-pin') {
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }
      const body = await readBody(req);
      const currentPin = String(body.currentPin || '').trim();
      const newPin = String(body.newPin || '').trim();
      if (!verifyPin(currentPin, user.pinHash)) {
        return sendJson(res, 401, { error: 'El PIN actual no es correcto.' });
      }
      if (newPin.length < 4) {
        return sendJson(res, 400, { error: 'El nuevo PIN debe tener al menos 4 dígitos.' });
      }
      user.pinHash = hashPin(newPin);
      saveDb(db);
      return sendJson(res, 200, { ok: true });
    }

    // User API: list own top-up / withdraw requests
    if (req.method === 'GET' && pathname === '/api/requests') {
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }
      const list = (db.requests || [])
        .filter((r) => r.cedula === user.cedula)
        .sort((a, b) => (b.createdAtMs || 0) - (a.createdAtMs || 0))
        .slice(0, 50);
      return sendJson(res, 200, { requests: list });
    }

    // User API: create top-up or withdraw request
    if (req.method === 'POST' && pathname === '/api/requests') {
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }
      const body = await readBody(req);
      const type = body.type === 'withdraw' ? 'withdraw' : 'topup';
      const amount = roundMoney(body.amount);
      const reference = String(body.reference || '').trim().slice(0, 60);
      const bank = String(body.bank || user.bankData?.bank || '').trim().slice(0, 50);
      const phone = String(body.phone || user.bankData?.phone || '').trim().slice(0, 24);
      const accountNumber = String(body.accountNumber || user.bankData?.accountNumber || '')
        .replace(/[^\d]/g, '')
        .slice(0, 24);
      const note = String(body.note || '').trim().slice(0, 120);

      if (!Number.isFinite(amount) || amount <= 0 || amount * 100 > MAX_AMOUNT_MINOR) {
        return sendJson(res, 400, { error: 'Ingresa un monto válido mayor a $0.' });
      }
      if (type === 'topup' && reference.length < 3) {
        return sendJson(res, 400, { error: 'Ingresa el número de referencia de tu Pago Móvil o transferencia.' });
      }
      if (type === 'withdraw') {
        if (user.balance < amount) {
          return sendJson(res, 400, { error: 'Saldo insuficiente para solicitar ese retiro.' });
        }
        if (!bank || (!phone && !accountNumber)) {
          return sendJson(res, 400, { error: 'Configura tu banco y teléfono o cuenta en tu Perfil antes de retirar.' });
        }
      }

      const now = Date.now();
      const reqObj = {
        id: `REQ-${type === 'topup' ? 'REC' : 'RET'}-${now}`,
        type,
        cedula: user.cedula,
        userName: user.name,
        amount,
        reference,
        bank,
        phone,
        accountNumber,
        note,
        status: 'pending',
        adminNote: '',
        createdAtMs: now,
        createdAt: new Date(now).toISOString(),
        resolvedAt: null,
      };
      db.requests = db.requests || [];
      db.requests.push(reqObj);
      saveDb(db);
      return sendJson(res, 201, { request: reqObj });
    }

    // Sync offline transactions & refresh balance
    if (req.method === 'POST' && pathname === '/api/sync') {
      const body = await readBody(req);
      const user = getAuthUser(req);
      if (!user) {
        return sendJson(res, 401, { error: 'Sesión expirada. Inicia sesión nuevamente.' });
      }

      const pending = Array.isArray(body?.pendingTransactions) ? body.pendingTransactions : [];
      const next = structuredClone(db);
      const nextUser = next.users[user.cedula];
      const syncedTxIds = [];
      const rejectedTxs = [];

      for (const tx of pending) {
        const result = settleOfflineTransaction(next, user.cedula, tx);
        if (result.status === 'settled' || result.status === 'already_settled') {
          syncedTxIds.push(result.txId);
        } else {
          rejectedTxs.push({ txId: result.txId, reason: result.reason });
        }
      }

      nextUser.lastSyncAt = new Date().toISOString();
      saveDb(next);
      db = next;

      return sendJson(res, 200, {
        user: sanitizeUser(nextUser),
        syncedTxIds,
        rejectedTxs,
        transactions: getUserTransactions(user.cedula),
        serverTime: nextUser.lastSyncAt,
      });
    }

    // Admin API: full dashboard state
    if (req.method === 'GET' && pathname === '/api/admin/state') {
      const users = Object.values(db.users)
        .map(sanitizeUser)
        .sort((a, b) => a.name.localeCompare(b.name));
      const transactions = [...db.transactions]
        .sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0))
        .slice(0, 200);
      const totalBalance = roundMoney(
        users.reduce((acc, u) => acc + Number(u.balance || 0), 0)
      );
      const paymentsVolume = roundMoney(
        db.transactions
          .filter((t) => t.type === 'payment')
          .reduce((acc, t) => acc + Number(t.amount || 0), 0)
      );
      const topupsVolume = roundMoney(
        db.transactions
          .filter((t) => t.type === 'topup')
          .reduce((acc, t) => acc + Number(t.amount || 0), 0)
      );
      let appVersion = null;
      if (fs.existsSync(VERSION_JSON_PATH)) {
        try {
          appVersion = JSON.parse(fs.readFileSync(VERSION_JSON_PATH, 'utf8'));
        } catch {}
      }
      const requests = [...(db.requests || [])]
        .sort((a, b) => (b.createdAtMs || 0) - (a.createdAtMs || 0))
        .slice(0, 150);
      const pendingRequestsCount = requests.filter((r) => r.status === 'pending').length;
      return sendJson(res, 200, {
        lanAddresses: getLanAddresses(),
        port: PORT,
        users,
        transactions,
        requests,
        appVersion,
        stats: {
          usersCount: users.length,
          linkedDevicesCount: users.filter((u) => u.hasPublicKey).length,
          totalBalance,
          txCount: db.transactions.length,
          paymentsVolume,
          topupsVolume,
          pendingRequestsCount,
          uptimeSeconds: Math.floor(process.uptime()),
        },
      });
    }

    // Admin API: create user from dashboard
    if (req.method === 'POST' && pathname === '/api/admin/users') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const name = String(body.name || '').trim();
      const pin = String(body.pin || '1234').trim();
      const initialBalance = roundMoney(body.balance || 0);

      if (!ACCOUNT_ID.test(cedula) || !name || pin.length < 4) {
        return sendJson(res, 400, { error: 'Datos incompletos (cédula, nombre y PIN de 4+ dígitos)' });
      }
      if (!Number.isFinite(initialBalance) || initialBalance < 0 || initialBalance * 100 > MAX_AMOUNT_MINOR) {
        return sendJson(res, 400, { error: 'Saldo inicial inválido.' });
      }
      if (findUserByCedula(cedula)) {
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

      const user = findUserByCedula(cedula);
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      if (!Number.isFinite(amount) || amount <= 0 ||
          Math.round(user.balance * 100) + Math.round(amount * 100) > MAX_AMOUNT_MINOR) {
        return sendJson(res, 400, { error: 'Monto inválido' });
      }

      const now = new Date().toISOString();
      user.balance = roundMoney(user.balance + amount);
      db.transactions.push({
        txId: `TX-TOPUP-${Date.now()}`,
        fromUser: 'SISTEMA',
        fromName: 'Recarga Central',
        toUser: user.cedula,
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

    // Admin API: debit / withdraw from a user's balance
    if (req.method === 'POST' && pathname === '/api/admin/debit') {
      const body = await readBody(req);
      const cedula = normalizeCedula(body.cedula);
      const amount = roundMoney(body.amount);
      const concept = String(body.concept || 'Retiro / Ajuste de saldo').trim().slice(0, 80);

      const user = findUserByCedula(cedula);
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      if (!Number.isFinite(amount) || amount <= 0) {
        return sendJson(res, 400, { error: 'Monto inválido' });
      }
      if (user.balance < amount) {
        return sendJson(res, 400, { error: 'Saldo insuficiente para descontar ese monto' });
      }

      const now = new Date().toISOString();
      user.balance = roundMoney(user.balance - amount);
      db.transactions.push({
        txId: `TX-DEBIT-${Date.now()}`,
        fromUser: user.cedula,
        fromName: user.name,
        toUser: 'SISTEMA',
        toName: 'Retiro / Ajuste',
        amount,
        concept,
        timestamp: Date.now(),
        signatureBase64: '',
        publicKeyBase64: '',
        verified: true,
        receiverCredited: true,
        settledAt: now,
        type: 'debit',
      });
      saveDb(db);
      return sendJson(res, 200, { user: sanitizeUser(user) });
    }

    // Admin API: unlink Ed25519 device key (when user changes phone)
    if (req.method === 'POST' && pathname === '/api/admin/users/reset-device') {
      const body = await readBody(req);
      const user = findUserByCedula(body.cedula);
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      user.publicKeyBase64 = null;
      saveDb(db);
      return sendJson(res, 200, { user: sanitizeUser(user) });
    }

    // Admin API: reset user PIN
    if (req.method === 'POST' && pathname === '/api/admin/users/reset-pin') {
      const body = await readBody(req);
      const newPin = String(body.pin || '').trim();
      const user = findUserByCedula(body.cedula);
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      if (newPin.length < 4) {
        return sendJson(res, 400, { error: 'El PIN debe tener al menos 4 dígitos' });
      }
      user.pinHash = hashPin(newPin);
      saveDb(db);
      return sendJson(res, 200, { user: sanitizeUser(user) });
    }

    // Admin API: delete user account
    if (req.method === 'DELETE' && pathname === '/api/admin/users') {
      const user = findUserByCedula(url.searchParams.get('cedula'));
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario no encontrado' });
      }
      const targetKey = user.cedula;
      delete db.users[targetKey];
      for (const [token, session] of Object.entries(db.sessions)) {
        if (session === targetKey || session?.cedula === targetKey) {
          delete db.sessions[token];
        }
      }
      saveDb(db);
      return sendJson(res, 200, { ok: true, cedula: targetKey });
    }

    // Admin API: approve or reject a top-up / withdraw request
    if (req.method === 'POST' && pathname === '/api/admin/requests/resolve') {
      const body = await readBody(req);
      const requestId = String(body.requestId || '').trim();
      const action = body.action === 'approve' ? 'approve' : 'reject';
      const adminNote = String(body.adminNote || '').trim().slice(0, 100);

      const reqItem = (db.requests || []).find((r) => r.id === requestId);
      if (!reqItem) {
        return sendJson(res, 404, { error: 'Solicitud no encontrada' });
      }
      if (reqItem.status !== 'pending') {
        return sendJson(res, 409, { error: 'Esta solicitud ya fue procesada' });
      }

      const nowIso = new Date().toISOString();
      if (action === 'reject') {
        reqItem.status = 'rejected';
        reqItem.adminNote = adminNote || 'Rechazada por administración';
        reqItem.resolvedAt = nowIso;
        saveDb(db);
        return sendJson(res, 200, { request: reqItem });
      }

      const user = findUserByCedula(reqItem.cedula);
      if (!user) {
        return sendJson(res, 404, { error: 'Usuario de la solicitud no encontrado' });
      }

      if (reqItem.type === 'topup') {
        user.balance = roundMoney(user.balance + reqItem.amount);
        db.transactions.push({
          txId: `TX-TOPUP-${Date.now()}`,
          fromUser: 'SISTEMA',
          fromName: 'Recarga Aprobada',
          toUser: user.cedula,
          toName: user.name,
          amount: reqItem.amount,
          concept: reqItem.reference
            ? `Recarga Ref. ${reqItem.reference}`
            : 'Recarga aprobada',
          timestamp: Date.now(),
          signatureBase64: '',
          publicKeyBase64: '',
          verified: true,
          receiverCredited: true,
          settledAt: nowIso,
          type: 'topup',
        });
      } else {
        if (user.balance < reqItem.amount) {
          return sendJson(res, 400, { error: 'El usuario ya no tiene saldo suficiente para aprobar este retiro.' });
        }
        user.balance = roundMoney(user.balance - reqItem.amount);
        db.transactions.push({
          txId: `TX-DEBIT-${Date.now()}`,
          fromUser: user.cedula,
          fromName: user.name,
          toUser: 'SISTEMA',
          toName: reqItem.bank || 'Retiro Bancario',
          amount: reqItem.amount,
          concept: `Retiro a ${reqItem.bank || 'banco'} ${reqItem.phone || ''}`.trim(),
          timestamp: Date.now(),
          signatureBase64: '',
          publicKeyBase64: '',
          verified: true,
          receiverCredited: true,
          settledAt: nowIso,
          type: 'debit',
        });
      }

      reqItem.status = 'approved';
      reqItem.adminNote = adminNote || 'Aprobada';
      reqItem.resolvedAt = nowIso;
      saveDb(db);
      return sendJson(res, 200, { request: reqItem, user: sanitizeUser(user) });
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
