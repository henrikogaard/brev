# Brev domain language

## Mail notification delivery

- **Local notification**: an alert Brev creates on the device after a local
  mailbox refresh observes new mail.
- **Live sync**: IMAP IDLE or provider history polling while Brev is running.
- **Background refresh**: a best-effort mailbox refresh during an operating
  system-granted background execution window.
- **Remote push**: an APNS alert that a mail provider or relay starts while Brev
  is not running. Brev does not provide it. There is no Brev-operated server,
  and the optional self-hosted relay was removed in #428.
