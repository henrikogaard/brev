import test from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
import {
  buildSilentWakeAPNsPayload,
  handleRequest,
  resetCachedJWTForTests,
  sha256Hex,
} from "./worker.mjs";

function makeInMemoryKV() {
  const map = new Map();
  return {
    async get(key) {
      return map.has(key) ? map.get(key) : null;
    },
    async put(key, value) {
      map.set(key, String(value));
    },
    async delete(key) {
      map.delete(key);
    },
    _dump() {
      return Object.fromEntries(map.entries());
    },
  };
}

async function makeTestECPrivateKeyPEM() {
  const pair = await webcrypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"]
  );
  const pkcs8 = await webcrypto.subtle.exportKey("pkcs8", pair.privateKey);
  const b64 = Buffer.from(pkcs8).toString("base64");
  return `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----`;
}

test("register, refresh, Gmail Pub/Sub silent wake, and unregister hold zero email content", async () => {
  resetCachedJWTForTests();
  const kv = makeInMemoryKV();
  const pem = await makeTestECPrivateKeyPEM();
  const env = {
    WAKE_KV: kv,
    RELAY_BEARER_TOKEN: "relay-secret-123",
    PUBSUB_WEBHOOK_SECRET: "pubsub-secret-456",
    EMAIL_HASH_SALT: "salt-789",
    APNS_ENVIRONMENT: "production",
    APNS_BUNDLE_ID: "eu.brevmail.brev.ios",
    APNS_KEY_ID: "ABC123DEF4",
    APNS_TEAM_ID: "TEAM123456",
    APNS_PRIVATE_KEY_PEM: pem,
  };

  // 1. Health endpoint
  const healthRes = await handleRequest(new Request("https://wake.example.com/health"), env);
  assert.equal(healthRes.status, 200);
  assert.deepEqual(await healthRes.json(), { status: "ok", zeroContent: true });

  // 2. Unauthorized registration rejected
  const unauthRes = await handleRequest(
    new Request("https://wake.example.com/register", { method: "POST", body: "{}" }),
    env
  );
  assert.equal(unauthRes.status, 401);

  // 3. Raw email address in accountIDs rejected
  const rawEmailRes = await handleRequest(
    new Request("https://wake.example.com/register", {
      method: "POST",
      headers: {
        authorization: "Bearer relay-secret-123",
        "content-type": "application/json",
      },
      body: JSON.stringify({
        deviceClientID: "brev-dev-1",
        devicePushToken: "deadbeef0123456789abcdef0123456789abcdef",
        accountIDs: ["user@gmail.com"],
        platform: "ios",
      }),
    }),
    env
  );
  assert.equal(rawEmailRes.status, 400);

  // 4. Valid registration succeeds with opaque token
  const opaqueToken = "acct-11111111-2222-3333-4444-555555555555";
  const droppedToken = "acct-99999999-8888-7777-6666-555555555555";
  const regRes = await handleRequest(
    new Request("https://wake.example.com/register", {
      method: "POST",
      headers: {
        authorization: "Bearer relay-secret-123",
        "content-type": "application/json",
      },
      body: JSON.stringify({
        deviceClientID: "brev-dev-1",
        devicePushToken: "DEADBEEF0123456789ABCDEF0123456789ABCDEF",
        accountIDs: [opaqueToken, droppedToken],
        platform: "ios",
      }),
    }),
    env
  );
  assert.equal(regRes.status, 200);
  const { subscriptionID } = await regRes.json();
  assert.ok(subscriptionID.startsWith("sub-"));

  // 4b. Refresh using Brev PushRelayClient's exact header-based protocol (PUT /register + X-Brev-Subscription-ID)
  const rotatedToken = "abcdef0123456789abcdef0123456789abcdef01";
  const refreshRes = await handleRequest(
    new Request("https://wake.example.com/register", {
      method: "PUT",
      headers: {
        authorization: "Bearer relay-secret-123",
        "content-type": "application/json",
        "x-brev-subscription-id": subscriptionID,
      },
      body: JSON.stringify({
        deviceClientID: "brev-dev-1",
        devicePushToken: rotatedToken.toUpperCase(),
        accountIDs: [opaqueToken],
        platform: "ios",
      }),
    }),
    env
  );
  assert.equal(refreshRes.status, 200);
  assert.deepEqual(await refreshRes.json(), { subscriptionID, state: "active" });
  // Removed account is de-indexed immediately on refresh.
  assert.equal(await kv.get(`acct:${droppedToken}`), null);

  // Map hashed Gmail address -> opaque account token (zero raw email stored in KV)
  const emailHash = await sha256Hex("henrik@ogard.no:salt-789");
  await kv.put(`email:${emailHash}`, opaqueToken);

  // 5. Gmail Pub/Sub push triggers zero-content silent APNs wake targeting the ROTATED device token
  const apnsCalls = [];
  const fakeFetch = async (url, init) => {
    apnsCalls.push({ url, init });
    return new Response("", { status: 200 });
  };

  const pubsubData = Buffer.from(
    JSON.stringify({ emailAddress: "henrik@ogard.no", historyId: 987654 })
  ).toString("base64");

  const wakeRes = await handleRequest(
    new Request("https://wake.example.com/wake/gmail-pubsub?secret=pubsub-secret-456", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ message: { data: pubsubData } }),
    }),
    env,
    { fetchImpl: fakeFetch }
  );
  assert.equal(wakeRes.status, 200);
  assert.deepEqual(await wakeRes.json(), { mapped: true, delivered: 1, pruned: 0 });
  assert.equal(apnsCalls.length, 1);
  assert.equal(apnsCalls[0].url, `https://api.push.apple.com/3/device/${rotatedToken}`);
  assert.equal(apnsCalls[0].init.headers["apns-push-type"], "background");
  assert.equal(apnsCalls[0].init.headers["apns-priority"], "5");
  assert.equal(apnsCalls[0].init.headers["apns-topic"], "eu.brevmail.brev.ios");
  assert.deepEqual(
    JSON.parse(apnsCalls[0].init.body),
    buildSilentWakeAPNsPayload(opaqueToken, "987654", "new_mail")
  );
  // Confirm zero email address leaked into APNs payload
  assert.ok(!apnsCalls[0].init.body.includes("ogard.no"));

  // 6. Unregister using Brev PushRelayClient's exact DELETE /register + X-Brev-Subscription-ID + JSON body
  const delRes = await handleRequest(
    new Request("https://wake.example.com/register", {
      method: "DELETE",
      headers: {
        authorization: "Bearer relay-secret-123",
        "content-type": "application/json",
        "x-brev-subscription-id": subscriptionID,
      },
      body: JSON.stringify({
        deviceClientID: "brev-dev-1",
        subscriptionID,
        accountIDs: [opaqueToken],
      }),
    }),
    env
  );
  assert.equal(delRes.status, 200);
  assert.equal(await kv.get(`sub:${subscriptionID}`), null);
  assert.equal(await kv.get(`acct:${opaqueToken}`), null);
});
