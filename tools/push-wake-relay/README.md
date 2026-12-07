# Brev Reference Zero-Content Wake Relay

A minimal, zero-dependency Cloudflare Worker you deploy on **your own** Cloudflare account (or self-hosted runtime) to wake Brev on iOS when new mail arrives — without any Brev-operated mail proxy, OAuth token storage, or mail content handling.

See [docs/design/push-wake-relay.md](../../docs/design/push-wake-relay.md) for the full threat model and protocol specification.

## What this relay sees (and never sees)

| Data | Held by relay? |
| --- | --- |
| Mail passwords / OAuth refresh or access tokens | **Never** |
| Message bodies, subjects, senders, attachments | **Never** |
| Raw email addresses in Brev registration calls | **Never** (rejected with HTTP 400; only opaque `acct-<uuid>` tokens accepted) |
| Salted SHA-256 email hash → opaque `acct-<uuid>` lookup (Gmail Pub/Sub only) | Optional KV entry you configure yourself |
| APNs device push token + opaque `acct-<uuid>` | Stored in your own KV namespace; deleted immediately on unregister or APNs `410` |

## 5-minute setup (Gmail + iOS)

1. **Create an Apple APNs Auth Key (`.p8`):**
   - In Apple Developer → *Certificates, Identifiers & Profiles → Keys*, create a key with **Apple Push Notifications service (APNs)** enabled.
   - Note the 10-character **Key ID**, your **Team ID**, and download `AuthKey_<KEYID>.p8`.

2. **Create a Google Cloud Pub/Sub topic for Gmail `users.watch`:**
   - In the same Google Cloud project as your Gmail OAuth client, create a Pub/Sub topic (e.g. `projects/<project-id>/topics/brev-gmail-wake`).
   - Grant `gmail-api-push@system.gserviceaccount.com` the **Pub/Sub Publisher** role on that topic.

3. **Deploy this Cloudflare Worker:**
   ```bash
   cd tools/push-wake-relay
   cp wrangler.toml.example wrangler.toml
   npx wrangler kv namespace create WAKE_KV
   # Paste the returned KV id into wrangler.toml
   npx wrangler secret put RELAY_BEARER_TOKEN
   npx wrangler secret put PUBSUB_WEBHOOK_SECRET
   npx wrangler secret put EMAIL_HASH_SALT
   npx wrangler secret put APNS_KEY_ID
   npx wrangler secret put APNS_TEAM_ID
   npx wrangler secret put APNS_PRIVATE_KEY_PEM < /path/to/AuthKey_XXXXXXXXXX.p8
   npx wrangler deploy
   ```

4. **Point your GCP Pub/Sub Push Subscription at the Worker:**
   - Create a Push Subscription on your topic pointing to:
     `https://<your-worker>.workers.dev/wake/gmail-pubsub?secret=<PUBSUB_WEBHOOK_SECRET>`

5. **Connect Brev on iOS:**
   - Open **Settings → Notifications → Closed-App Push (Self-Hosted)** on your iPhone/iPad.
   - Toggle **Enable self-hosted closed-app push** on (iOS requests your APNs device token only after opt-in).
   - Enter your Worker's registration URL (`https://<your-worker>.workers.dev/register`), your `RELAY_BEARER_TOKEN`, and your Gmail Pub/Sub topic (`projects/<project-id>/topics/brev-gmail-wake`).
   - Select your Gmail account(s) and tap **Test & Register**. Brev registers your opaque `acct-<uuid>` token with your Worker and activates Gmail `users.watch` (automatically renewed before Gmail's 7-day expiry).
   - Map your salted email hash to that opaque token in KV:
     ```bash
     HASH=$(printf '%s' "you@gmail.com:<EMAIL_HASH_SALT>" | shasum -a 256 | awk '{print $1}')
     npx wrangler kv key put --binding=WAKE_KV "email:${HASH}" "acct-<your-opaque-token>"
     ```

## Local verification

```bash
node --test tools/push-wake-relay/worker.test.mjs
```
