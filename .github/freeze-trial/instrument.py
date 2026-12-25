"""Temporary: logs which values make SwiftUI redraw. Only used by the Reader stall check workflow."""
import pathlib
import re
import shutil

here = pathlib.Path(__file__).parent
mail = pathlib.Path("packages/BrevMail/Sources/BrevMail")


def edit(path, anchor, old, new):
    """Replace the first `old` after `anchor`."""
    text = path.read_text()
    start = text.index(anchor)
    at = text.index(old, start)
    path.write_text(text[:at] + new + text[at + len(old):])


body = "var body: some View {\n"
struct = re.compile(r"^(?:[a-z@]+(?:\([^)]*\))? )*(struct|extension|enum|class|actor|protocol) (\w+)([^{]*)\{", re.M)
notes = {
    "BrevMailRootView": '#if os(iOS)\n        let _ = FreezeTrial.note("ROOT text=\\(dynamicTypeSize)")\n        #endif\n',
    "MessageListView": '#if os(iOS)\n        let _ = FreezeTrial.note("LIST")\n        #endif\n',
    "ThreadConversationView": 'let _ = FreezeTrial.note("READER")\n',
}
views = 0
for path in sorted(mail.rglob("*.swift")):
    text = path.read_text()
    out, last = [], 0
    for match in re.finditer(r"^( *)(?:public )?var body: some View \{\n", text, re.M):
        owners = [m for m in struct.finditer(text, 0, match.start())]
        owner = owners[-1] if owners else None
        # Only a view declared right above can report. Skip bodies in extensions and other types.
        if not owner or owner[1] != "struct" or not re.search(r":[^{]*\bView\b", owner[3]):
            continue
        extra = "        " + notes[owner[2]] if owner[2] in notes else ""
        out += [text[last:match.end()], "        let _ = Self._printChanges()\n", extra]
        last = match.end()
        views += 1
    if last:
        path.write_text("".join(out) + text[last:])
print(f"{views} views report why they redraw")

web = mail / "HTMLBodyWebView.swift"
edit(web, "func load(", "cancelLoad()\n", "FreezeTrial.textRequested()\n            cancelLoad()\n")
load = "navigation = webView.loadHTMLString(document, baseURL: nil)\n"
edit(web, "func load(", load, load + '                FreezeTrial.note("TEXT LOADING")\n')
edit(web, "private func present(_ webView: WKWebView) {", "painted = true\n", 'painted = true\n            FreezeTrial.note("TEXT PAINTED")\n')
edit(web, "onDidFinishRendering: {\n                presented = document", "presented = document\n", "presented = document\n                FreezeTrial.textShown()\n")
edit(pathlib.Path("apps/iOS/Sources/BrevApp.swift"), "struct BrevApp: App {", "    init() {\n", "    init() {\n        FreezeTrial.begin()\n")
shutil.copy(here / "FreezeTrial.swift", mail / "FreezeTrial.swift")
test = pathlib.Path("apps/iOSUITests/MailWalkthroughUITests.swift")
# A frozen app fails steps. The trial goes on with the next launch.
walk = test.read_text().replace("continueAfterFailure = false", "continueAfterFailure = true")
test.write_text(walk + (here / "trial-test.swift").read_text())
