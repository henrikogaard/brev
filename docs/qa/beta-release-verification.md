# Release verification checklist

What must be checked by a person before a macOS release or an iOS beta goes
out. Automated tests cover the code paths. These steps need signed builds, a
clean Mac, live accounts or a physical iPhone.

## Gates

| Gate | How | Issue |
| --- | --- | --- |
| Live mail: Gmail and a generic IMAP/SMTP server | [live-mail-acceptance.md](live-mail-acceptance.md) | [#284](https://github.com/henrikogaard/brev/issues/284) |
| Calendar, Contacts, Tasks and Drive | [pim-parity-matrix.md](pim-parity-matrix.md) | [#3](https://github.com/henrikogaard/brev/issues/3) |
| Sign-in codes and links | Current builds on a Mac and an iPhone | [#239](https://github.com/henrikogaard/brev/issues/239) |
| Rendered drafts, printing and dark mode | [results](results/) | [#278](https://github.com/henrikogaard/brev/issues/278) |
| VoiceOver, keyboard and Dynamic Type | [desktop-smoke.md](desktop-smoke.md), [ios-ipados-surface-matrix.md](ios-ipados-surface-matrix.md) | [#281](https://github.com/henrikogaard/brev/issues/281) |
| Upgrade from the last stable version | Install the last stable DMG with test accounts, then update | [Release runbook](../release.md) |
| Clean install | New macOS user account, [desktop-smoke.md](desktop-smoke.md) | [Release runbook](../release.md) |

Microsoft Graph and JMAP have not been tested against a live server. Say so in
the release notes until they have.

## Order

1. Freeze the version. Test the build that will ship, not a later one.
2. Run the automated checks below.
3. Run the live accounts, then the Mac session, then the iPhone session.
4. Test the upgrade from the last stable version and a clean install.
5. Record results under `docs/qa/results/` with the commit and build number.

## Automated checks first

```sh
scripts/beta-readiness.sh --full
scripts/performance-budget-gate.sh --self-test
```

A pull request cannot close these gates by itself. Link the recorded result and
wait for maintainer acceptance.
