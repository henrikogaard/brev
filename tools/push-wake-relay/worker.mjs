/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

/**
 * Brev Reference Zero-Content Wake Relay (Cloudflare Worker / ESM).
 *
 * Security invariants:
 * - Holds ZERO mail credentials, ZERO OAuth tokens, and ZERO message content.
 * - Registration accepts ONLY opaque account tokens (`acct-<uuid>`), never raw emails.
 * - Sends ONLY silent APNs background wakes (`content-available: 1`) carrying the
 *   opaque account token and optional state cursor so Brev wakes on-device and fetches
 *   mail directly from the user's mail server.
 */

const APNS_PRODUCTION_HOST = "https://api.push.apple.com";
const APNS_SANDBOX_HOST = "https://api.sandbox.push.apple.com";
const OPAQUE_TOKEN_PATTERN = /^acct-[a-zA-Z0-9._-]{8,128}$/;

let cachedJWT = { token: "", issuedAtSeconds: 0, keyId: "", teamId: "" };

/**
 * Computes SHA-256 hex digest using standard Web Crypto.
 * @param {string} input
 * @returns {Promise<string>}
 */
export async function sha256Hex(input) {
  const bytes = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * Constant-time string comparison via SHA-256 digest equality.
 * @param {string} a
 * @param {string} b
 * @returns {Promise<boolean>}
 */
export async function timingSafeEqualString(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length === 0 || b.length === 0) {
    return false;
  }
  const [ha, hb] = await Promise.all([sha256Hex(a), sha256Hex(b)]);
  let diff = 0;
  for (let i = 0; i < ha.length; i += 1) {
    diff |= ha.charCodeAt(i) ^ hb.charCodeAt(i);
  }
  return diff === 0;
}

function base64UrlEncode(bytes) {
  let binary = "";
  const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  for (let i = 0; i < arr.length; i += 1) {
    binary += String.fromCharCode(arr[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64DecodeUTF8(base64) {
  const normalized = base64.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(normalized);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return new TextDecoder().decode(bytes);
}

function pemToPKCS8Bytes(pem) {
  const stripped = pem
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");
  const binary = atob(stripped);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

/**
 * Signs an ES256 APNs provider authentication JWT (valid up to 60 minutes; cached 45 minutes).
 * @param {{ APNS_PRIVATE_KEY_PEM: string, APNS_KEY_ID: string, APNS_TEAM_ID: string }} env
 * @param {number} [nowSeconds]
 * @returns {Promise<string>}
 */
export async function getAPNsAuthToken(env, nowSeconds = Math.floor(Date.now() / 1000)) {
  if (
    cachedJWT.token &&
    cachedJWT.keyId === env.APNS_KEY_ID &&
    cachedJWT.teamId === env.APNS_TEAM_ID &&
    nowSeconds - cachedJWT.issuedAtSeconds < 45 * 60
  ) {
    return cachedJWT.token;
  }

  const header = base64UrlEncode(new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID })));
  const claims = base64UrlEncode(new TextEncoder().encode(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: nowSeconds })));
  const signingInput = `${header}.${claims}`;

  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToPKCS8Bytes(env.APNS_PRIVATE_KEY_PEM),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"]
  );
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    cryptoKey,
    new TextEncoder().encode(signingInput)
  );
  const jwt = `${signingInput}.${base64UrlEncode(new Uint8Array(signature))}`;
  cachedJWT = { token: jwt, issuedAtSeconds: nowSeconds, keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID };
  return jwt;
}

/**
 * Resets cached APNs JWT (used by unit tests).
 */
export function resetCachedJWTForTests() {
  cachedJWT = { token: "", issuedAtSeconds: 0, keyId: "", teamId: "" };
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

async function authorizeBearer(request, env) {
  const expected = env.RELAY_BEARER_TOKEN;
  if (!expected) {
    return false;
  }
  const auth = request.headers.get("authorization") || "";
  if (!auth.startsWith("Bearer ")) {
    return false;
  }
  return timingSafeEqualString(auth.slice(7).trim(), expected);
}

function validateRegistrationBody(payload) {
  if (!payload || typeof payload !== "object") {
    return { error: "Invalid JSON body." };
  }
  const deviceClientID = typeof payload.deviceClientID === "string" ? payload.deviceClientID.trim() : "";
  const devicePushToken = typeof payload.devicePushToken === "string" ? payload.devicePushToken.trim() : "";
  const platform = typeof payload.platform === "string" ? payload.platform.trim() : "ios";
  const accountIDs = Array.isArray(payload.accountIDs)
    ? [...new Set(payload.accountIDs.map((v) => (typeof v === "string" ? v.trim() : "")).filter(Boolean))]
    : [];

  if (!deviceClientID || !devicePushToken) {
    return { error: "deviceClientID and devicePushToken are required." };
  }
  if (!/^[a-fA-F0-9]{32,256}$/.test(devicePushToken)) {
    return { error: "devicePushToken must be a valid hex APNs token." };
  }
  if (accountIDs.length === 0) {
    return { error: "At least one opaque accountID is required." };
  }
  for (const id of accountIDs) {
    if (id.includes("@") || !OPAQUE_TOKEN_PATTERN.test(id)) {
      return { error: "accountIDs must be opaque acct-* tokens, never email addresses." };
    }
  }
  return {
    record: {
      deviceClientID,
      devicePushToken: devicePushToken.toLowerCase(),
      accountIDs,
      platform,
    },
  };
}

async function readJSONKey(kv, key) {
  const raw = await kv.get(key);
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

async function indexSubscription(kv, subscriptionID, record, previousAccountIDs = []) {
  const removed = previousAccountIDs.filter((id) => !record.accountIDs.includes(id));
  for (const oldAccountID of removed) {
    const existing = (await readJSONKey(kv, `acct:${oldAccountID}`)) || [];
    const filtered = existing.filter((id) => id !== subscriptionID);
    if (filtered.length > 0) {
      await kv.put(`acct:${oldAccountID}`, JSON.stringify(filtered));
    } else {
      await kv.delete(`acct:${oldAccountID}`);
    }
  }
  for (const accountID of record.accountIDs) {
    const existing = (await readJSONKey(kv, `acct:${accountID}`)) || [];
    if (!existing.includes(subscriptionID)) {
      existing.push(subscriptionID);
      await kv.put(`acct:${accountID}`, JSON.stringify(existing));
    }
  }
  await kv.put(`sub:${subscriptionID}`, JSON.stringify({ subscriptionID, ...record }));
}

async function removeSubscription(kv, subscriptionID) {
  const existing = await readJSONKey(kv, `sub:${subscriptionID}`);
  if (existing && Array.isArray(existing.accountIDs)) {
    for (const accountID of existing.accountIDs) {
      const list = (await readJSONKey(kv, `acct:${accountID}`)) || [];
      const filtered = list.filter((id) => id !== subscriptionID);
      if (filtered.length > 0) {
        await kv.put(`acct:${accountID}`, JSON.stringify(filtered));
      } else {
        await kv.delete(`acct:${accountID}`);
      }
    }
  }
  await kv.delete(`sub:${subscriptionID}`);
}

/**
 * Builds Brev's strict zero-content APNs background wake payload.
 * @param {string} opaqueAccountID
 * @param {string | undefined} stateToken
 * @param {string} [eventKind]
 */
export function buildSilentWakeAPNsPayload(opaqueAccountID, stateToken, eventKind = "new_mail") {
  const brev = { accountID: opaqueAccountID, eventKind };
  if (stateToken) {
    brev.stateToken = String(stateToken);
  }
  return {
    aps: { "content-available": 1 },
    brev,
  };
}

async function dispatchWakeForOpaqueAccount(env, opaqueAccountID, stateToken, eventKind, fetchImpl) {
  const subscriptionIDs = (await readJSONKey(env.WAKE_KV, `acct:${opaqueAccountID}`)) || [];
  if (subscriptionIDs.length === 0) {
    return { delivered: 0, pruned: 0 };
  }

  const host = env.APNS_ENVIRONMENT === "sandbox" ? APNS_SANDBOX_HOST : APNS_PRODUCTION_HOST;
  const bundleTopic = env.APNS_BUNDLE_ID || "eu.brevmail.brev.ios";
  const jwt = await getAPNsAuthToken(env);
  const payloadJSON = JSON.stringify(buildSilentWakeAPNsPayload(opaqueAccountID, stateToken, eventKind));

  let delivered = 0;
  let pruned = 0;

  for (const subID of subscriptionIDs) {
    const sub = await readJSONKey(env.WAKE_KV, `sub:${subID}`);
    if (!sub || !sub.devicePushToken) {
      continue;
    }
    const response = await fetchImpl(`${host}/3/device/${sub.devicePushToken}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${jwt}`,
        "apns-topic": bundleTopic,
        "apns-push-type": "background",
        "apns-priority": "5",
        "content-type": "application/json",
      },
      body: payloadJSON,
    });
    if (response.status >= 200 && response.status < 300) {
      delivered += 1;
    } else if (response.status === 410 || response.status === 400) {
      // APNs unregistered / invalid token — prune immediately.
      await removeSubscription(env.WAKE_KV, subID);
      pruned += 1;
    }
  }

  return { delivered, pruned };
}

const SUBSCRIPTION_ID_PATTERN = /^[a-zA-Z0-9._-]{1,128}$/;

async function resolveSubscriptionID(request, pathSubscriptionID, body) {
  const candidates = [
    pathSubscriptionID,
    request.headers.get("x-brev-subscription-id"),
    body && typeof body.subscriptionID === "string" ? body.subscriptionID : null,
  ];
  for (const candidate of candidates) {
    if (typeof candidate === "string") {
      const trimmed = candidate.trim();
      if (trimmed && SUBSCRIPTION_ID_PATTERN.test(trimmed)) {
        return trimmed;
      }
    }
  }
  return null;
}

/**
 * Main HTTP request handler (exported for both Cloudflare Workers and unit tests).
 * @param {Request} request
 * @param {Record<string, any>} env
 * @param {{ fetchImpl?: typeof fetch }} [options]
 */
export async function handleRequest(request, env, options = {}) {
  const fetchImpl = options.fetchImpl || fetch;
  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/g, "") || "/";

  if (request.method === "GET" && path === "/health") {
    return jsonResponse({ status: "ok", zeroContent: true });
  }

  const subMatch = path.match(/^\/register\/([a-zA-Z0-9._-]+)$/);
  const isRegisterEndpoint = path === "/register" || Boolean(subMatch);
  const pathSubscriptionID = subMatch ? subMatch[1] : null;

  if (isRegisterEndpoint) {
    if (!(await authorizeBearer(request, env))) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    if (request.method === "POST" && path === "/register") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Malformed JSON." }, 400);
      }
      const validated = validateRegistrationBody(body);
      if (validated.error) {
        return jsonResponse({ error: validated.error }, 400);
      }
      const subscriptionID = `sub-${crypto.randomUUID()}`;
      await indexSubscription(env.WAKE_KV, subscriptionID, validated.record);
      return jsonResponse({ subscriptionID, state: "active" }, 200);
    }

    if (request.method === "PUT") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Malformed JSON." }, 400);
      }
      const validated = validateRegistrationBody(body);
      if (validated.error) {
        return jsonResponse({ error: validated.error }, 400);
      }
      const subscriptionID =
        (await resolveSubscriptionID(request, pathSubscriptionID, body)) || `sub-${crypto.randomUUID()}`;
      const existing = await readJSONKey(env.WAKE_KV, `sub:${subscriptionID}`);
      await indexSubscription(env.WAKE_KV, subscriptionID, validated.record, existing?.accountIDs || []);
      return jsonResponse({ subscriptionID, state: "active" }, 200);
    }

    if (request.method === "DELETE") {
      let body = null;
      const contentType = request.headers.get("content-type") || "";
      if (contentType.includes("application/json")) {
        try {
          body = await request.json();
        } catch {
          body = null;
        }
      }
      const subscriptionID = await resolveSubscriptionID(request, pathSubscriptionID, body);
      if (!subscriptionID) {
        return jsonResponse({ error: "Missing X-Brev-Subscription-ID header or subscriptionID." }, 400);
      }
      await removeSubscription(env.WAKE_KV, subscriptionID);
      return jsonResponse({ deleted: true }, 200);
    }
  }

  if (request.method === "POST" && path === "/wake/generic") {
    if (!(await authorizeBearer(request, env))) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await request.json();
    } catch {
      return jsonResponse({ error: "Malformed JSON." }, 400);
    }
    const accountID = typeof body?.accountID === "string" ? body.accountID.trim() : "";
    if (!OPAQUE_TOKEN_PATTERN.test(accountID)) {
      return jsonResponse({ error: "accountID must be an opaque acct-* token." }, 400);
    }
    const stateToken = typeof body?.stateToken === "string" ? body.stateToken.trim() : undefined;
    const eventKind = typeof body?.eventKind === "string" ? body.eventKind.trim() : "new_mail";
    const result = await dispatchWakeForOpaqueAccount(env, accountID, stateToken, eventKind, fetchImpl);
    return jsonResponse(result, 200);
  }

  if (request.method === "POST" && path === "/wake/gmail-pubsub") {
    const providedSecret =
      request.headers.get("x-brev-pubsub-secret") || url.searchParams.get("secret") || "";
    if (!(await timingSafeEqualString(providedSecret, env.PUBSUB_WEBHOOK_SECRET || ""))) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }
    let envelope;
    try {
      envelope = await request.json();
    } catch {
      return jsonResponse({ error: "Malformed Pub/Sub envelope." }, 400);
    }
    const dataB64 = envelope?.message?.data;
    if (typeof dataB64 !== "string" || !dataB64) {
      return jsonResponse({ error: "Missing Pub/Sub message.data." }, 400);
    }
    let notice;
    try {
      notice = JSON.parse(base64DecodeUTF8(dataB64));
    } catch {
      return jsonResponse({ error: "Invalid Gmail Pub/Sub payload." }, 400);
    }
    const email = typeof notice?.emailAddress === "string" ? notice.emailAddress.trim().toLowerCase() : "";
    const historyID = notice?.historyId != null ? String(notice.historyId) : undefined;
    if (!email) {
      return jsonResponse({ delivered: 0, ignored: true }, 200);
    }
    const salt = env.EMAIL_HASH_SALT || "";
    const emailHash = await sha256Hex(`${email}:${salt}`);
    const opaqueAccountID = await env.WAKE_KV.get(`email:${emailHash}`);
    if (!opaqueAccountID) {
      // Return 200 so Pub/Sub does not endlessly retry unmapped addresses.
      return jsonResponse({ delivered: 0, mapped: false }, 200);
    }
    const result = await dispatchWakeForOpaqueAccount(
      env,
      opaqueAccountID.trim(),
      historyID,
      "new_mail",
      fetchImpl
    );
    return jsonResponse({ mapped: true, ...result }, 200);
  }

  return jsonResponse({ error: "Not found" }, 404);
}

export default {
  fetch(request, env) {
    return handleRequest(request, env);
  },
};
