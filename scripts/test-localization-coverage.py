#!/usr/bin/env python3
"""Check that every literal localized string has a Norwegian translation.

`String(localized:)` and SwiftUI fall back to the English key without a build
warning when a key is missing from the String Catalog, or when a package forgets
`bundle: .module`. This check reads the Swift sources and compares each literal
key with the catalog of its own module. It reports:

- keys that are missing from the module's catalog
- catalog entries without a complete `nb` translation
- localized calls in packages that would look in the app bundle
- English singular/plural pairs ("message"/"messages") chosen in Swift instead
  of through plural variations in the catalog
- error texts that skip the catalog: a bare literal in `errorDescription` or in
  the message of `MailBackendError.backendSpecific`
- keys that differ only in case or punctuation, which generate the same symbol

Run without arguments for the self-test followed by the repository check.
Standard library only.
"""

import json
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]

# Brand names and sample values that read the same in every language. Keep this
# list short: everything else is translated.
UNTRANSLATED = {
    "Brev", "Anthropic", "Anthropic (Claude)", "ChatGPT", "Google Gemini", "LM Studio", "Mistral", "Mistral AI",
    "OpenAI (Responses API)", "OpenAI (Responses)", "OpenCode", "OpenCode (Go / Zen)", "OpenRouter",
    "email@example.com", "https://example.com", "name@example.org, other@example.org",
    "CFBundleDisplayName", "CFBundleName", "NSHumanReadableCopyright",
}

# English words that Swift may still choose by count: (file name, singular).
PLURAL_PAIR_EXEMPT = {
    ("SyncHealth.swift", "body cache failure"),  # Diagnostics that stay in English.
    ("MailboxActionAgentPlanner.swift", "day"),  # Builds the English command grammar.
    ("MailboxActionAgentPlanner.swift", "message"),  # The delete prompt and unused undo summaries.
}

# Calls whose first unlabeled string literal SwiftUI treats as a key in the app
# bundle. Those that can take a bundle are in BUNDLE_AWARE.
SWIFTUI_CALLS = {
    "Text", "Button", "Label", "Toggle", "Picker", "Section", "TextField", "SecureField", "Menu",
    "Link", "LabeledContent", "ProgressView", "Stepper", "DisclosureGroup", "GroupBox", "Gauge",
    "NavigationLink", "ContentUnavailableView", "DatePicker", "ColorPicker", "ShareLink", "CommandMenu",
    "Window", "WindowGroup", "Tab", "IntentDescription",
    ".navigationTitle", ".navigationSubtitle", ".help", ".accessibilityLabel", ".accessibilityHint",
    ".accessibilityValue", ".accessibilityAction", ".alert", ".confirmationDialog", ".badge",
}
# The demo and test backend. Only developer builds can open it, so its messages stay in English.
BARE_ERROR_EXEMPT = {"MockBackend.swift"}

BUNDLE_AWARE = {"Text", "LocalizedStringResource"}
# Labeled parameters that take a localized literal: (call, label).
SWIFTUI_LABELS = {
    (".searchable", "prompt"), ("Parameter", "title"), ("TextField", "prompt"), ("AppShortcut", "shortTitle"),
    ("IntentDescription", "categoryName"),
}
KEY_TYPES = r"(?:LocalizedStringKey|LocalizedStringResource|String\.LocalizationValue)"

SPECIFIER = re.compile(r"%(?:\d+\$)?[-+0#]*\d*(?:\.\d+)?(lld|llu|llx|ld|lu|lf|[@dDuUxXfFgGeEiosScCpaA])")


class Gap(str):
    """The Swift expression of one interpolation."""


class Literal:
    """One string literal: its span, line and parts (text and `Gap`s)."""

    def __init__(self, start, end, line, parts):
        self.start, self.end, self.line, self.parts = start, end, line, parts
        self.interpolated = any(isinstance(part, Gap) for part in parts)

    @property
    def text(self):
        """The text to report, with `{}` for each interpolation."""
        return "".join("{}" if isinstance(part, Gap) else part for part in self.parts)

    def matches(self, keys):
        """Whether the runtime key of this literal is one of `keys`.

        The type of an interpolation is unknown here, so any specifier matches
        unless the expression is plainly an `Int`.
        """
        if not self.interpolated:
            return self.text in keys
        pattern = "".join(
            (r"%(?:\d+\$)?lld" if re.search(r"\.count$|^Int\(", part) else SPECIFIER.pattern)
            if isinstance(part, Gap) else re.escape(part.replace("%", "%%"))
            for part in self.parts
        )
        return any(map(re.compile(pattern).fullmatch, keys))


ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "'": "'", "\\": "\\", "0": "\0"}


def parse(source):
    """Return `source` with comments and literal text blanked, and its literals."""
    masked = list(source)
    literals = []

    def blank(start, end):
        for index in range(start, end):
            if masked[index] != "\n":
                masked[index] = " "

    def string(index):
        hashes = 0
        while source[index + hashes] == "#":
            hashes += 1
        quote = index + hashes
        multiline = source.startswith('"""', quote)
        close = ('"""' if multiline else '"') + "#" * hashes
        escape = "\\" + "#" * hashes
        parts, text = [], []
        slot = len(literals)
        literals.append(None)
        cursor = quote + (3 if multiline else 1)
        while cursor < len(source) and not source.startswith(close, cursor):
            if source.startswith(escape, cursor):
                after = cursor + len(escape)
                if source[after] == "(":
                    parts.append("".join(text))
                    text = []
                    blank(cursor, after)
                    cursor = code(after + 1, ")")
                    parts.append(Gap(source[after + 1:cursor - 1].strip()))
                    continue
                if source[after] == "u":
                    end = source.index("}", after)
                    text.append(chr(int(source[after + 2:end], 16)))
                    blank(cursor, end + 1)
                    cursor = end + 1
                    continue
                if multiline and source[after] in " \t\n":  # Escaped line break.
                    end = source.index("\n", after) + 1
                    blank(cursor, end)
                    cursor = end
                    text.append("\0")  # Marks that the next line continues here.
                    continue
                text.append(ESCAPES.get(source[after], source[after]))
                blank(cursor, after + 1)
                cursor = after + 1
                continue
            text.append(source[cursor])
            blank(cursor, cursor + 1)
            cursor += 1
        parts.append("".join(text))
        if multiline:
            indent = len(source[:cursor]) - len(source[:cursor].rstrip(" \t"))
            gaps = iter([part for part in parts if isinstance(part, Gap)])
            joined = "\1".join("\2" if isinstance(part, Gap) else part for part in parts)
            joined = joined[joined.index("\n") + 1:].rsplit("\n", 1)[0]
            lines = [line[indent:] for line in re.split(r"(?<=\0)|\n", joined)]
            joined = "\n".join(lines).replace("\0\n", "")
            parts = [next(gaps) if part == "\2" else part for part in joined.split("\1")]
        end = cursor + len(close)
        literals[slot] = Literal(index, end, source.count("\n", 0, index) + 1, parts)
        return end

    def code(index, stop=None):
        depth = 0
        while index < len(source):
            char = source[index]
            if source.startswith("//", index):
                end = source.find("\n", index)
                end = len(source) if end < 0 else end
                blank(index, end)
                index = end
            elif source.startswith("/*", index):
                nested, end = 1, index + 2
                while nested and end < len(source):
                    if source.startswith("/*", end):
                        nested, end = nested + 1, end + 2
                    elif source.startswith("*/", end):
                        nested, end = nested - 1, end + 2
                    else:
                        end += 1
                blank(index, end)
                index = end
            elif char == '"' or (char == "#" and re.match(r'#+"', source[index:index + 8])):
                index = string(index)
            else:
                if stop:
                    if char == "(":
                        depth += 1
                    elif char == ")":
                        if depth == 0:
                            return index + 1
                        depth -= 1
                index += 1
        return index

    code(0)
    return "".join(masked), literals


def closing(masked, opening):
    """Index of the bracket that closes the one at `opening`."""
    depth = 0
    for index in range(opening, len(masked)):
        if masked[index] in "([{":
            depth += 1
        elif masked[index] in ")]}":
            depth -= 1
            if depth == 0:
                return index
    return len(masked) - 1


def split(masked, opening):
    """Split the call at `opening` into (label, start, end) triples.

    `start` is the start of the whole argument, label included.
    """
    end = closing(masked, opening)
    result, depth, start = [], 0, opening + 1
    for index in range(opening + 1, end + 1):
        if index == end or (masked[index] == "," and depth == 0):
            label = re.match(r"\s*(\w+)\s*:", masked[start:index])
            result.append((label.group(1) if label else None, start, index))
            start = index + 1
        elif masked[index] in "([{":
            depth += 1
        elif masked[index] in ")]}":
            depth -= 1
    return result


def keys_in(masked, literals, start, end, nested=False):
    """Literals in a key position: not in a nested call, comparison or pattern."""
    found = []
    for literal in literals:
        if not start <= literal.start < end:
            continue
        before = masked[start:literal.start]
        depth = sum(before.count(char) for char in "([") - sum(before.count(char) for char in ")]")
        if nested:  # A computed property: braces nest, calls do not count.
            if depth or re.search(r"(?:==|!=|~=|case|,)\s*$", before):
                continue
        elif depth + before.count("{") - before.count("}") or re.search(r"(?:==|!=)\s*$", before):
            continue
        if re.search(r"\+\s*$", before) or re.match(r"\s*(?:\+|==|!=)", masked[literal.end:end]):
            continue  # A concatenated String, which SwiftUI shows verbatim.
        found.append(literal)
    return found


def helper_parameters(sources):
    """Find functions and views that take a LocalizedStringKey.

    Returns {name: {(label or None, takes a bundle)}} so literal arguments to
    shared components are checked like direct SwiftUI calls.
    """
    helpers = {}
    for masked in sources:
        for match in re.finditer(r"\b(?:func\s+(\w+)|init)\s*(?:<[^>]*>)?\s*\(", masked):
            opening = match.end() - 1
            parameters = masked[opening:closing(masked, opening) + 1]
            if not re.search(KEY_TYPES, parameters):
                continue
            owners = re.findall(r"\b(?:struct|class|enum|actor|extension)\s+(\w+)", masked[:opening])
            name = match.group(1) or (owners[-1] if owners else None)
            has_bundle = re.search(r"\bbundle\s*:", parameters) is not None
            for _, start, end in split(parameters, 0):
                declaration = parameters[start:end]
                parameter = re.match(r"\s*(\w+)(?:\s+\w+)?\s*:", declaration)
                if name and parameter and re.search(KEY_TYPES, declaration):
                    label = parameter.group(1)
                    helpers.setdefault(name, set()).add((None if label == "_" else label, has_bundle))
    return helpers


def localized_literals(masked, literals, helpers):
    """List (literal, needs_bundle) for every literal localized string."""
    found = {}

    def add(start, end, needs_bundle, nested=False):
        for literal in keys_in(masked, literals, start, end, nested):
            found.setdefault(literal.start, (literal, needs_bundle))

    for match in re.finditer(r"(\.?\b[A-Za-z_]\w*)\s*\(", masked):
        name = match.group(1)
        bare = name.lstrip(".")
        if re.search(r"\bfunc\s+$", masked[max(0, match.start() - 12):match.start()]):
            continue
        arguments = split(masked, match.end() - 1)
        first, start, end = arguments[0]
        has_bundle = any(label == "bundle" for label, _, _ in arguments)
        if bare in ("String", "AttributedString"):
            if first == "localized":
                add(start, end, not has_bundle)
        elif first is None:
            if bare in BUNDLE_AWARE:
                add(start, end, not has_bundle)
            elif bare in ("LocalizedStringKey", "LocalizationValue"):
                add(start, end, False)
            elif name in SWIFTUI_CALLS:
                add(start, end, True)
        for label, start, end in arguments:
            if (name, label) in SWIFTUI_LABELS:
                add(start, end, True)
            for key_label, takes_bundle in helpers.get(bare, ()):
                if label == key_label:
                    add(start, end, takes_bundle and not has_bundle)

    for match in re.finditer(r":\s*" + KEY_TYPES + r"\??\s*([={])", masked):
        if match.group(1) == "{":
            add(match.end(), closing(masked, match.end() - 1), False, nested=True)
        else:
            add(match.end(), (masked + "\n").find("\n", match.end()), False)
    return list(found.values())


def has_words(text):
    """Whether a key has letters to translate once its arguments are gone."""
    return re.search(r"[^\W\d_]", SPECIFIER.sub("", text.replace("{}", ""))) is not None


def is_plural_pair(first, second):
    """Whether two literals are the singular and plural of an English word."""
    short, long = sorted((first.strip().lower(), second.strip().lower()), key=len)
    if not re.fullmatch(r"[a-z][a-z ]+", short) or not re.fullmatch(r"[a-z][a-z ]+", long):
        return False
    return long in (short + "s", short + "es") or (short.endswith("y") and long == short[:-1] + "ies")


def plural_pairs(name, masked, literals, localized):
    """Yield English words that Swift chooses by count instead of the catalog.

    Finds `count == 1 ? "message" : "messages"` anywhere, and the suffix form
    `count == 1 ? "" : "s"` inside a localized literal.
    """
    spans = [(literal.start, literal.end) for literal in localized]
    for first, second in zip(literals, literals[1:]):
        if not re.fullmatch(r"\s*:\s*", masked[first.end:second.start]):
            continue
        suffix = {first.text, second.text} == {"", "s"} and any(a < first.start < b for a, b in spans)
        singular = min(first.text, second.text, key=len).strip().lower()
        if suffix or (is_plural_pair(first.text, second.text)
                      and (name.rsplit("/", 1)[-1], singular) not in PLURAL_PAIR_EXEMPT):
            yield first


def bare_error_texts(name, masked, literals):
    """Yield error texts that skip the catalog, so everyone reads them in English.

    Looks at `errorDescription` bodies and at the arguments of `backendSpecific`.
    Text inside a `String(localized:)` call is a key or its default value, and a
    literal that is compared or matched by a `case` is never shown.
    """
    if name.rsplit("/", 1)[-1] in BARE_ERROR_EXEMPT:
        return

    def spans(pattern):
        return [(match.end(), closing(masked, match.end() - 1)) for match in re.finditer(pattern, masked)]

    shown = spans(r"\bvar\s+errorDescription\s*:\s*String\??\s*\{|\bbackendSpecific\s*\(")
    localized = spans(r"\bString\s*\((?=\s*localized\s*:)")
    for literal in literals:
        start = max((start for start, end in shown if start <= literal.start < end), default=None)
        if start is None or not has_words(literal.text) or literal.text in UNTRANSLATED:
            continue
        if any(first <= literal.start < last for first, last in localized):
            continue
        if re.search(r"(?:[=!~]=\s*|\bcase\b[^:]*)$", masked[start:literal.start]) \
                or re.match(r"\s*[=!]=", masked[literal.end:]):
            continue
        yield literal


def translated(localization):
    """Whether a catalog localization has text for every form it needs."""
    unit = localization.get("stringUnit", {})
    if unit:
        if unit.get("state") != "translated" or not unit.get("value"):
            return False
        return all(translated(value) for value in localization.get("substitutions", {}).values())
    variations = localization.get("variations", {})
    if "plural" in variations and not {"one", "other"} <= set(variations["plural"]):
        return False
    return bool(variations) and all(translated(form) for kind in variations.values() for form in kind.values())


def symbol(key):
    """Approximate xcstringstool's symbol for a key, which must be unique."""
    signature = ",".join(match.group(1) for match in SPECIFIER.finditer(key))
    return re.sub(r"[\W_]+", " ", SPECIFIER.sub("", key)).strip().lower(), signature


def check_catalog(name, strings, unique_symbols=True):
    """Problems within one catalog."""
    problems, symbols = [], {}
    for key, entry in sorted(strings.items()):
        if not has_words(key) or key in UNTRANSLATED or entry.get("shouldTranslate") is False:
            continue
        if not translated(entry.get("localizations", {}).get("nb", {})):
            problems.append(f"{name}: no complete nb translation for {key!r}")
        other = symbols.setdefault(symbol(key), key)
        if other != key and unique_symbols:
            problems.append(f"{name}: {key!r} and {other!r} generate the same symbol")
    return problems


def check_source(name, parsed, strings, in_package, helpers):
    """Problems in one parsed Swift file, checked against its module's catalog."""
    masked, literals = parsed
    problems = []
    localized = localized_literals(masked, literals, helpers)
    for literal, needs_bundle in localized:
        if not has_words(literal.text) or literal.text in UNTRANSLATED:
            continue
        if needs_bundle and in_package:
            problems.append(f"{name}:{literal.line}: {literal.text!r} needs bundle: .module")
        if not literal.matches(strings):
            problems.append(f"{name}:{literal.line}: {literal.text!r} is not in the module's String Catalog")
    for literal in plural_pairs(name, masked, literals, [literal for literal, _ in localized]):
        problems.append(f"{name}:{literal.line}: {literal.text!r} is chosen by count; use a plural variation")
    for literal in bare_error_texts(name, masked, literals):
        problems.append(f"{name}:{literal.line}: {literal.text!r} is an error text without String(localized:)")
    return problems


def modules():
    """(source folder, catalog, is a package) for every shipping module."""
    for folder in sorted(ROOT.glob("packages/*/Sources/*")):
        if folder.is_dir():
            yield folder, folder / "Resources/Localizable.xcstrings", True
    for app in ("macOS", "iOS"):
        base = ROOT / "apps" / app
        yield base / "Sources", base / "Resources/Localizable.xcstrings", False
        for folder in sorted(base.glob("Brev*")):
            if any(folder.glob("*.swift")):
                yield folder, folder / "Resources/Localizable.xcstrings", False


def load(catalog):
    return json.loads(catalog.read_text(encoding="utf-8"))["strings"] if catalog.is_file() else {}


def check_repository():
    problems, parsed = [], []
    for folder, catalog, in_package in modules():
        files = [(path, parse(path.read_text(encoding="utf-8"))) for path in sorted(folder.rglob("*.swift"))]
        parsed.append((load(catalog), in_package, files))
    helpers = helper_parameters([masked for _, _, files in parsed for _, (masked, _) in files])
    for strings, in_package, files in parsed:
        for path, source in files:
            problems += check_source(str(path.relative_to(ROOT)), source, strings, in_package, helpers)
    for catalog in sorted([*ROOT.glob("packages/*/Sources/*/Resources/*.xcstrings"), *ROOT.glob("apps/**/*.xcstrings")]):
        # The app targets do not generate symbols from their catalogs.
        in_package = "packages" in catalog.relative_to(ROOT).parts
        problems += check_catalog(str(catalog.relative_to(ROOT)), load(catalog), unique_symbols=in_package)
    return problems


def entry(value):
    """A catalog entry whose Norwegian text is `value`, or a (one, other) pair."""
    def unit(text):
        return {"stringUnit": {"state": "translated", "value": text}}

    if isinstance(value, tuple):
        forms = {name: unit(text) for name, text in zip(("one", "other"), value)}
        return {"extractionState": "manual", "localizations": {"nb": {"variations": {"plural": forms}}}}
    return {"extractionState": "manual", "localizations": {"nb": unit(value)}}


class CoverageTests(unittest.TestCase):
    CATALOG = {
        "Reply": entry("Svar"),
        "%lld messages from %@": entry(("%1$lld melding fra %2$@", "%1$lld meldinger fra %2$@")),
        "%lld%% done": entry("%lld %% ferdig"),
        "Delete everything?": entry("Slette alt?"),
        "review.from": entry("Fra %@"),
    }

    def check(self, source, name="Sources/Sample.swift", in_package=True):
        parsed = parse(source)
        problems = check_source(name, parsed, self.CATALOG, in_package, helper_parameters([parsed[0]]))
        return [problem.split(": ", 1)[1] for problem in problems]

    def test_translated_strings_pass(self):
        self.assertEqual(self.check('''
            Text("Reply", bundle: .module)
            Text(verbatim: "Unlisted")
            let a = String(localized: "\\(ids.count) messages from \\(name(for: "x"))", bundle: .module)
            let b = String(localized: "\\(Int(progress * 100))% done", bundle: .module)
            let c = String(localized: "review.from", defaultValue: "From \\(sender)", bundle: .module)
            let d = String(localized: """
            Delete \\
            everything?
            """, bundle: .module)
            // Text("Unlisted")
            /* Text("Unlisted") /* nested */ */
            let e = "Unlisted"
            Text(title == "Unlisted" ? a : b)
            Text("Brev", bundle: .module)
            Text("12:30")
        '''), [])

    def test_missing_keys_fail(self):
        missing = ["'Unlisted' is not in the module's String Catalog"]
        for source in (
            'Text("Unlisted", bundle: .module)',
            'String(localized: "Unlisted", bundle: .module)',
            'String(localized: isOn ? "Reply" : "Unlisted", bundle: .module)',
            'let title: LocalizedStringKey = "Unlisted"',
            'var title: LocalizedStringKey { switch self { case .a: "Reply"; case .b: "Unlisted" } }',
            'func row(_ title: LocalizedStringKey) {}\nrow("Unlisted")',
            'struct Row { init(title: LocalizedStringKey, icon: String) {} }\nRow(title: "Unlisted", icon: "tray")',
        ):
            with self.subTest(source):
                self.assertEqual(self.check(source), missing)
        self.assertEqual(self.check('Button("Unlisted") {}', in_package=False), missing)

    def test_integer_keys_need_an_integer_specifier(self):
        source = 'String(localized: "Reply \\(ids.count)", bundle: .module)'
        parsed = parse(source)
        self.assertEqual(len(check_source("a", parsed, {"Reply %@": entry("Svar %@")}, True, {})), 1)
        self.assertEqual(check_source("a", parsed, {"Reply %lld": entry("Svar %lld")}, True, {}), [])

    def test_packages_need_their_own_bundle(self):
        for source in ('Text("Reply")', 'String(localized: "Reply")', 'Button("Reply") {}', 'x.help("Reply")'):
            with self.subTest(source):
                self.assertEqual(self.check(source), ["'Reply' needs bundle: .module"])
                self.assertEqual(self.check(source, in_package=False), [])

    def test_plural_words_belong_in_the_catalog(self):
        for source, word in (
            ('let noun = count == 1 ? "message" : "messages"', "message"),
            ('let noun = count != 1 ? "replies" : "reply"', "replies"),
            ('Text("Reply\\(count == 1 ? "" : "s")", bundle: .module)', ""),
        ):
            with self.subTest(source):
                self.assertIn(f"{word!r} is chosen by count; use a plural variation", self.check(source))
        for source in ('isOn ? "tray" : "archive"', 'log("item\\(count == 1 ? "" : "s")")'):
            with self.subTest(source):
                self.assertEqual(self.check(source), [])
        self.assertEqual(self.check('days == 1 ? "day" : "days"', name="a/MailboxActionAgentPlanner.swift"), [])

    def test_error_texts_need_the_catalog(self):
        for source, text in (
            ('var errorDescription: String? { "Unlisted" }', "Unlisted"),
            ('var errorDescription: String? { switch self { case .a: "Unlisted \\(id)"; case .b: nil } }', "Unlisted {}"),
            ('var errorDescription: String? { String(format: "Unlisted %@", name) }', "Unlisted %@"),
            ('throw MailBackendError.backendSpecific(message: "Unlisted")', "Unlisted"),
            ('throw MailBackendError.backendSpecific(\n    message: detail ?? "Unlisted"\n)', "Unlisted"),
        ):
            with self.subTest(source):
                self.assertEqual(self.check(source), [f"{text!r} is an error text without String(localized:)"])
        for source in (
            'var errorDescription: String? { String(localized: "Reply", bundle: .module) }',
            'var errorDescription: String? { String(localized: "review.from", defaultValue: "From \\(a)", bundle: .module) }',
            'var errorDescription: String? { code == "denied" ? message : nil }',
            'var errorDescription: String? { switch code { case "denied", "gone": message; default: "\\(code): \\(detail)" } }',
            'var errorDescription: String? { message }\nvar title: String { "Unlisted" }',
            'throw MailBackendError.backendSpecific(message: String(localized: "Reply", bundle: .module))',
            'case .backendSpecific(let message): message.isEmpty ? "Unlisted" : message',
        ):
            with self.subTest(source):
                self.assertEqual(self.check(source), [])
        self.assertEqual(self.check('backendSpecific(message: "Unlisted")', name="a/MockBackend.swift"), [])

    def test_catalog_entries_need_norwegian(self):
        incomplete = entry(("%lld fil", "%lld filer"))
        del incomplete["localizations"]["nb"]["variations"]["plural"]["one"]
        untranslated = entry("Svar")
        untranslated["localizations"]["nb"]["stringUnit"]["state"] = "new"
        for broken in ({"localizations": {"en": {}}}, untranslated, incomplete):
            with self.subTest(broken):
                self.assertEqual(check_catalog("c", {"Reply": broken}), ["c: no complete nb translation for 'Reply'"])
        self.assertEqual(check_catalog("c", {**self.CATALOG, "Brev": {}, "%@ (%lld)": {}}), [])

    def test_colliding_symbols_fail(self):
        strings = {"Sign in": entry("Logg inn"), "Sign In…": entry("Logg inn …"), "Sign in %@": entry("Logg inn på %@")}
        self.assertEqual(len(check_catalog("c", strings)), 1)
        self.assertEqual(check_catalog("c", strings, unique_symbols=False), [])


def main():
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(CoverageTests)
    if not unittest.TextTestRunner(verbosity=0).run(suite).wasSuccessful():
        return 1
    problems = check_repository()
    if problems:
        print("\n".join(problems), file=sys.stderr)
        print(f"localization coverage: {len(problems)} problems", file=sys.stderr)
        return 1
    print("localization coverage: every literal key has Norwegian text")
    return 0


if __name__ == "__main__":
    sys.exit(main())
