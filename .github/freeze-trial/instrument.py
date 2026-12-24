"""Temporary: logs which values make SwiftUI redraw. Only used by the Freeze trial workflow."""
import pathlib
import re
import shutil

here = pathlib.Path(__file__).parent
mail = pathlib.Path("packages/BrevMail/Sources/BrevMail")
settings = pathlib.Path("packages/BrevSettings/Sources/BrevSettings")


def edit(path, anchor, old, new):
    """Replace the first `old` after `anchor`."""
    text = path.read_text()
    start = text.index(anchor)
    at = text.index(old, start)
    path.write_text(text[:at] + new + text[at + len(old):])


body = "var body: some View {\n"
for name, view in [
    ("BrevMailRootView.swift", "public struct BrevMailRootView: View {"),
    ("MessageListView.swift", "public struct MessageListView: View {"),
    ("MessageListView.swift", "struct MailboxFilterMenu: View {"),
    ("MessageListView.swift", "struct MessageListRow: View {"),
    ("MessageListView.swift", "struct MessageListDateSectionHeader: View {"),
    ("ThreadConversationView.swift", "public struct ThreadConversationView: View {"),
    ("ThreadMessageCard.swift", "struct ThreadMessageCard: View {"),
    ("ReaderQuickReplyBar.swift", "struct ReaderQuickReplyBar: View {"),
    ("FolderSidebar.swift", "public struct FolderSidebar: View {"),
    ("ObservationScope.swift", "struct ObservationScope<Content: View>: View {"),
]:
    extra = ""
    if "BrevMailRootView:" in view:
        extra = ('        #if os(iOS)\n        let _ = FreezeTrial.note("ROOT theme=\\(theme.id) text=\\(dynamicTypeSize) '
                 'width=\\(String(describing: horizontalSizeClass)) phase=\\(scenePhase)")\n        #endif\n')
    if "MessageListView:" in view:
        extra = ('        #if os(iOS)\n        let _ = FreezeTrial.note("LIST theme=\\(theme.id) '
                 'width=\\(String(describing: horizontalSizeClass)) phase=\\(scenePhase) locale=\\(locale.identifier)")\n        #endif\n')
    if "MailboxFilterMenu" in view:
        extra = '        let _ = FreezeTrial.note("FILTER theme=\\(theme.id)")\n'
    if "ThreadConversationView" in view:
        extra = '        let _ = FreezeTrial.note("READER theme=\\(theme.id) text=\\(dynamicTypeSize)")\n'
    edit(mail / name, view, body, body + "        let _ = Self._printChanges()\n" + extra)

modifier = "func body(content: Content) -> some View {\n"
edit(mail / "RootAppearance.swift", "struct BrevRootAppearanceModifier: ViewModifier {", modifier, modifier
     + "        let _ = FreezeTrial.started\n"
     + '        let _ = FreezeTrial.note("APPEARANCE scheme=\\(colorScheme) contrast=\\(colorSchemeContrast) theme=\\(displayedTheme.id)")\n')
edit(mail / "BrevWorkspace.swift", "struct BrevWorkspaceHost: ViewModifier {", modifier, modifier
     + '        let _ = FreezeTrial.note("WORKSPACE")\n')
edit(mail / "BrevWorkspace.swift", "struct WorkspaceDock: ViewModifier {", modifier, modifier
     + '        let _ = FreezeTrial.note("DOCK shown=\\(selection != nil) searching=\\(searching)")\n')
edit(mail / "MailPaneSurface.swift", "struct MailPaneSurfaceModifier: ViewModifier {", modifier, modifier
     + '        let _ = FreezeTrial.note("SURFACE \\(policy.role) theme=\\(theme.id)")\n')
edit(mail / "BrevMailRootView.swift", ".onChange(of: preferredCompactColumn) { _, column in\n", "\n",
     '\n                FreezeTrial.note("COLUMN \\(column) reader=\\(compactReaderHeader != nil)")\n')
shutil.copy(here / "FreezeTrial.swift", mail / "FreezeTrial.swift")
test = pathlib.Path("apps/iOSUITests/MailWalkthroughUITests.swift")
# A frozen app fails steps. The trial goes on with the next launch.
walk = test.read_text().replace("continueAfterFailure = false", "continueAfterFailure = true")
test.write_text(walk + (here / "trial-test.swift").read_text())
