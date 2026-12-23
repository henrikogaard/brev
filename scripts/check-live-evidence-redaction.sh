#!/usr/bin/env bash
# Scan live QA evidence for credentials, addresses and sign-in codes before it
# is saved, committed or shared. Findings name the file, line and kind only, so
# the output of this check never repeats the secret it found.

set -euo pipefail

usage() {
  cat <<'USAGE'
usage: scripts/check-live-evidence-redaction.sh [--env-file <path>]... <file-or-dir> [more paths...]

Fails (exit 1) when evidence contains OAuth or API tokens, SMTP/IMAP AUTH
payloads, app passwords, sign-in codes or links, email addresses outside the
reserved example domains, or the value of a credential variable that is set in
this shell (BREV_LIVE_*, BREV_GOOGLE_OAUTH_CLIENT_SECRET) or listed in
--env-file. The env file is read as text and never executed.

Write <redacted>, <hidden> or <email> in place of removed values. Binary files
are counted but not scanned: look at every screenshot yourself.
USAGE
}

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 2
fi
if [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage
  exit 0
fi

exec python3 -I - "$@" <<'PY'
import base64
import binascii
import os
import re
import sys

NAME = "check-live-evidence-redaction.sh"
SECRET_NAME = re.compile(r"(PASSWORD|TOKEN|SECRET|EMAIL|USERNAME|CLIENT_ID|ADDRESS|SEND_TO)")

paths, env_files = [], []
arguments = sys.argv[1:]
while arguments:
    argument = arguments.pop(0)
    if argument == "--env-file":
        if not arguments:
            sys.exit("%s: --env-file needs a path" % NAME)
        env_files.append(arguments.pop(0))
    elif argument.startswith("-"):
        print("%s: unknown argument: %s" % (NAME, argument), file=sys.stderr)
        sys.exit(2)
    else:
        paths.append(argument)
if not paths:
    print("%s: no evidence paths given" % NAME, file=sys.stderr)
    sys.exit(2)

credentials = [
    (key, value) for key, value in os.environ.items()
    if (key.startswith("BREV_LIVE_") and SECRET_NAME.search(key)) or key == "BREV_GOOGLE_OAUTH_CLIENT_SECRET"
]
# As the shell reads it: a comment after the value is not part of it, but a `#` inside a word is.
ASSIGNMENT = re.compile(r"""\s*(?:export\s+)?(\w+)=(?:"([^"]*)"|'([^']*)'|(\S*))""")
for env_file in env_files:
    try:
        with open(env_file, encoding="utf-8") as handle:
            for line in handle:
                match = ASSIGNMENT.match(line)
                if match and SECRET_NAME.search(match.group(1)):
                    credentials.append((match.group(1), match.group(2) or match.group(3) or match.group(4) or ""))
    except OSError as error:
        print("%s: cannot read env file: %s" % (NAME, error.strerror), file=sys.stderr)
        sys.exit(2)
literals = {}
for key, value in credentials:
    if len(value) >= 6:
        literals[value] = key
        literals[base64.b64encode(value.encode()).decode().rstrip("=")] = key

PLACEHOLDER = re.compile(r"redacted|hidden|placeholder|example|^<|^\$|^\*+$|^x+$", re.I)
# Reserved for documentation and tests (RFC 2606, RFC 6761), plus Brev's own fixture domain.
# No real top-level domain starts with "example", so text glued to a demo address stays a demo address.
RESERVED = re.compile(r"(^|\.)(example\.(com|org|net)|example[a-z]*|invalid|test|localhost|brev\.local)$", re.I)
# The service address in Brev's demo mailbox, which accessibility dumps repeat. The whole address must match.
DEMO_SENDERS = {"notifications@github.com"}
IMAGE_SUFFIX = re.compile(r"^\d+x\.(png|jpe?g|heic|webp|pdf)$", re.I)

EMAIL = re.compile(r"[A-Za-z0-9._%+\-]+@([A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,})")
BASE64 = re.compile(r"[A-Za-z0-9+/]{12,}={0,2}")
SIGN_IN = re.compile(
    r"\b(verification|sign[ -]?in|log[ -]?in|one[ -]time|security|2fa|two[ -]factor|otp|passcode)\b"
    r"|engangskode|bekreftelseskode|verifiseringskode|innlogging(?:skode)?|\bkode\b|\bcode\b", re.I)
# 4 to 8 characters with a digit, or two short groups. Dates, versions, SHAs and years are not codes,
# and neither is the end of a range such as 0→1205.
CODE = re.compile(r"(?<![\w./:#+\-])(?<!\d→)(?:\d{4,8}|(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8}|\d{3}[ \-]\d{3}|[A-Z0-9]{4}-[A-Z0-9]{4})(?![\w/:%\-]|\.\w)")
# The label right before a code, also as a JSON key. CODE leaves these out, because `:1234` is often a line or a port.
LABELLED_CODE = re.compile(r"(?:code|kode|otp|passcode)[\"']?\s*[:=]\s*[\"']?#?(\d{4,8})\b", re.I)
YEAR = re.compile(r"^(19|20)\d\d$")
DATE = re.compile(r"^(19|20)\d\d(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])$")

VALUE_RULES = [
    ("OAuth token", re.compile(r"(?:access_token|refresh_token|id_token|authorization_code)[\"']?\s*[:=]\s*[\"']?([A-Za-z0-9._~+/\-=]{8,})")),
    ("credential variable", re.compile(r"\b(?:BREV_\w*(?:PASSWORD|TOKEN|SECRET|EMAIL|USERNAME|CLIENT_ID|ADDRESS|SEND_TO)\w*)[\"']?\s*[:=]\s*[\"']?([^\s\"'`,;)]{4,})")),
    ("Bearer token", re.compile(r"\bBearer\s+([A-Za-z0-9._~+/\-=]{12,})")),
    ("Basic credentials", re.compile(r"\bAuthorization[\"']?\s*:\s*[\"']?Basic\s+([A-Za-z0-9+/=]{8,})", re.I)),
    ("OAuth callback", re.compile(r"(?:app\.brev://oauth/callback|http://127\.0\.0\.1:\d+)\S*[?&]code=([^\s&]+)")),
    ("JWT", re.compile(r"(eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})")),
    ("provider token", re.compile(r"(\bya29\.[\w.\-]{10,}|\b1//0[\w\-]{16,}|\bGOCSPX-[\w\-]{10,}|\bfmu1-[\w\-]{10,})")),
    ("AUTH payload", re.compile(r"\bAUTH(?:ENTICATE)?\s+(?:PLAIN|LOGIN|XOAUTH2|OAUTHBEARER)\s+((?=\S*[A-Z0-9=])[A-Za-z0-9+/]{8,}={0,2})(?![\w])")),
    ("LOGIN command", re.compile(r"\bLOGIN\s+(\"[^\"]+\"|\S+@\S+)\s+\S+")),
    ("password", re.compile(r"\b(?:password|passord|passwd|passphrase)[\"']?\s*[:=]\s*[\"']?((?=\S*\d)[^\s\"'`,;)]{6,})", re.I)),
    ("app password", re.compile(r"(?<![\w\-])([a-z]{4}-[a-z]{4}-[a-z]{4}-[a-z]{4})(?![\w\-])")),
    ("app password", re.compile(r"\b(?:app|application)[ -](?:specific[ -])?password\b.{0,24}?\b((?:[a-z]{4} ){3}[a-z]{4})\b", re.I)),
    ("sign-in link", re.compile(r"https?://\S+[?&](?:code|token|otp|ticket|key|sig|signature|oobCode)=([^\s&]{6,})", re.I)),
]


def is_auth_payload(token):
    """SASL PLAIN and XOAUTH2 payloads, also when a trace prints them on a line of their own."""
    try:
        decoded = base64.b64decode(token + "=" * (-len(token) % 4), validate=True)
    except (binascii.Error, ValueError):
        return False
    if decoded.startswith(b"user=") or b"auth=Bearer" in decoded:
        return True
    parts = decoded.split(b"\0")
    return len(parts) == 3 and all(len(part) >= 3 and part.isascii() and part.decode().isprintable() for part in parts[1:])


def is_code(text):
    return not YEAR.match(text) and not DATE.match(text)


def kinds(line, previous):
    """The kinds of leak in `line`. `previous` is the last line before it with text."""
    found = set()
    for value, key in literals.items():
        if value in line:
            found.add("value of " + key)
    for kind, rule in VALUE_RULES:
        if any(not PLACEHOLDER.search(match.group(1)) for match in rule.finditer(line)):
            found.add(kind)
    for match in EMAIL.finditer(line):
        if (not RESERVED.search(match.group(1)) and not IMAGE_SUFFIX.match(match.group(1))
                and match.group(0).lower() not in DEMO_SENDERS):
            found.add("email address")
    if any(is_auth_payload(match.group(0).rstrip("=")) for match in BASE64.finditer(line)):
        found.add("AUTH payload")
    codes = LABELLED_CODE.findall(line)
    for word in SIGN_IN.finditer(line):
        codes += CODE.findall(line[max(0, word.start() - 48):word.end() + 48])
    # Mail often puts the code on a line of its own, below the label.
    alone = line.strip(" \t>*`\"'")
    if CODE.fullmatch(alone) and SIGN_IN.search(previous):
        codes.append(alone)
    if any(is_code(code) for code in codes):
        found.add("possible sign-in code")
    return sorted(found)


files = []
for path in paths:
    if os.path.isdir(path):
        for root, directories, names in os.walk(path):
            directories.sort()
            files += [os.path.join(root, name) for name in sorted(names)]
    elif os.path.isfile(path):
        files.append(path)
    else:
        print("%s: not found: %s" % (NAME, path), file=sys.stderr)
        sys.exit(2)

failures = scanned = binary = 0
for path in files:
    with open(path, "rb") as handle:
        data = handle.read()
    if b"\0" in data:
        binary += 1
        continue
    scanned += 1
    previous = ""
    for number, line in enumerate(data.decode("utf-8", "replace").splitlines(), 1):
        for kind in kinds(line, previous):
            print("%s:%d: %s" % (path, number, kind))
            failures += 1
        if line.strip():
            previous = line

if binary:
    print("%s: %d binary file(s) not scanned; check them by eye" % (NAME, binary))
if failures:
    print("%s: %d potential leak(s) found; redact before saving or sharing" % (NAME, failures), file=sys.stderr)
    sys.exit(1)
if not scanned:
    print("%s: no text evidence was scanned" % NAME, file=sys.stderr)
    sys.exit(2)
print("%s: OK (%d text file(s), no obvious leaks)" % (NAME, scanned))
PY
