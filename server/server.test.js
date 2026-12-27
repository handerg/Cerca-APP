const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { Readable } = require('node:stream');
const { test } = require('node:test');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, 'server.js'), 'utf8');
const payer = 'TEST-PAYER';
const receiver = 'TEST-RECEIVER';

function createApp() {
  const files = new Map();
  const adminKey = crypto.randomBytes(32).toString('hex');
  let handler;
  let failWrite = false;
  const storage = {
    existsSync: (file) => files.has(file),
    mkdirSync() {},
    readFileSync: (file) => files.get(file),
    writeFileSync(file, content) {
      if (failWrite) {
        failWrite = false;
        throw new Error('Simulated write failure');
      }
      files.set(file, content);
    },
    renameSync(from, to) {
      files.set(to, files.get(from));
      files.delete(from);
    },
  };

  function restart() {
    vm.runInNewContext(source, {
      Buffer, URL, structuredClone, __dirname,
      process: { env: { ADMIN_KEY: adminKey, ADMIN_KEY_REQUIRED: 'true' } },
      console: { error() {} },
      require(name) {
        if (name === 'node:fs') return storage;
        if (name === 'node:http') {
          return {
            createServer(routeHandler) {
              handler = routeHandler;
              return { listen() {} };
            },
          };
        }
        return require(name);
      },
    }, { filename: 'server.js' });
  }

  async function post(url, body, token) {
    const req = Readable.from([JSON.stringify(body)]);
    req.url = url;
    req.method = 'POST';
    req.headers = token ? { authorization: `Bearer ${token}` } : {};
    let status;
    let result;
    await handler(req, {
      writeHead(code) { status = code; },
      end(json) { result = JSON.parse(json); },
    });
    return { status, ...result };
  }

  restart();
  return {
    post,
    restart,
    failNextWrite() { failWrite = true; },
    topup(amount) {
      return post('/api/admin/topup', { cedula: payer, amount }, adminKey);
    },
  };
}

async function fixture(balance) {
  const app = createApp();
  const { privateKey, publicKey } = crypto.generateKeyPairSync('ed25519');
  const pub = publicKey.export({ format: 'der', type: 'spki' })
    .subarray(-32).toString('base64');
  const payerAccount = await app.post('/api/auth/register', {
    cedula: payer, name: 'Test payer', pin: '8142', publicKeyBase64: pub,
  });
  const receiverAccount = await app.post('/api/auth/register', {
    cedula: receiver, name: 'Test receiver', pin: '6284',
  });
  assert.equal(payerAccount.status, 201);
  assert.equal(receiverAccount.status, 201);
  assert.equal((await app.topup(balance)).status, 200);

  function payment(amountMinor) {
    const txId = `TX-${crypto.randomBytes(16).toString('hex')}`;
    const timestamp = Date.now();
    const payload = `2|${txId}|${payer}|${receiver}|USD|${amountMinor}|${timestamp}`;
    const sig = crypto.sign(null, Buffer.from(payload), privateKey).toString('base64');
    return {
      txId, version: 2, currency: 'USD', fromUser: payer, toUser: receiver,
      amountMinor, timestamp, sig, pub,
    };
  }

  function sync(token, ...pendingTransactions) {
    return app.post('/api/sync', { pendingTransactions }, token);
  }
  return {
    ...app, payment,
    syncPayer: (...payments) => sync(payerAccount.token, ...payments),
    syncReceiver: (...payments) => sync(receiverAccount.token, ...payments),
  };
}

test('either participant can report the signed payment and both see one settlement after restart', async () => {
  for (const receiverFirst of [false, true]) {
    const app = await fixture(10);
    const payment = app.payment(150);
    const firstSync = receiverFirst ? app.syncReceiver : app.syncPayer;
    const first = await firstSync(payment);
    assert.equal(first.status, 200);
    assert.deepEqual(first.syncedTxIds, [payment.txId]);
    app.restart();

    const debit = await app.syncPayer(payment);
    const credit = await app.syncReceiver(payment);
    assert.equal(debit.user.balance, 8.5);
    assert.equal(credit.user.balance, 1.5);
    assert.deepEqual(debit.syncedTxIds, [payment.txId]);
    assert.deepEqual(credit.syncedTxIds, [payment.txId]);
    assert.equal(debit.transactions.filter((tx) => tx.txId === payment.txId).length, 1);
    assert.equal(credit.transactions.filter((tx) => tx.txId === payment.txId).length, 1);
  }
});

test('a payment declined for insufficient funds stays declined after a later top-up', async () => {
  const app = await fixture(1);
  const payment = app.payment(150);
  const rejection = [{ txId: payment.txId, reason: 'insufficient_funds' }];
  assert.deepEqual((await app.syncReceiver(payment)).rejectedTxs, rejection);
  assert.equal((await app.topup(5)).status, 200);
  const payerView = await app.syncPayer(payment);
  assert.deepEqual(payerView.rejectedTxs, rejection);
  assert.equal(payerView.user.balance, 6);
  assert.equal((await app.syncReceiver()).user.balance, 0);
});

test('a failed save leaves both balances unchanged and the payment can be retried', async () => {
  const app = await fixture(10);
  const payment = app.payment(150);
  app.failNextWrite();
  assert.equal((await app.syncPayer(payment)).status, 500);
  assert.equal((await app.syncPayer()).user.balance, 10);
  assert.equal((await app.syncReceiver()).user.balance, 0);
  assert.equal((await app.syncReceiver(payment)).user.balance, 1.5);
  assert.equal((await app.syncPayer(payment)).user.balance, 8.5);
});
