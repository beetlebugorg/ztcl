#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Build the ztcl docs site from the Markdown files.

Usage: python3 tools/build-docs.py [output folder]

The landing page is docs/site/index.html. The docs pages come from the
Markdown files, and all pages use docs/site/site.css. The build needs
markdown-it-py (tools/docs-requirements.txt). It stops with an error for a
link to a missing page or a missing anchor, also on the HTML pages.

The pages of a command in the Tcl format of the reference (tools/refdoc.tcl,
docs/dev/reference-format.md) are static HTML: a page for the command at
reference/NAME/ and a page for each subcommand at reference/NAME/SUB/,
with the meta description and JSON-LD of `refdoc.tcl pages`, which runs
on the runner of zig-out/bin. The build resolves each link of those
pages (href="refdoc:TARGET"). Each page has docs/site/reference.css, so a
synopsis, a table of options, and a session of the shell look the same on
a page of the reference and on a page of Markdown. It writes
sitemap.xml with each page, and then checks each page of the output: a
title, a meta description, one h1, a canonical link to its own URL, and a
line in the sitemap. It stops with an error for a page that fails.

Each link to a URL of the site (SITE) must reach a page, an anchor, or a
file of the output. A README.md outside docs/ links to a page of the site
by its URL, and a link there to the Markdown file of a page is an error.
The table of capabilities of SECURITY.md must have each name of
`Capability` in src/caps.zig.

The playground is docs/site/playground/ with the JS modules of web/ and
the four modules of zig-out/lib/. The shell of the landing page and of
docs/site/try/ (docs/site/shell.js) loads ztcl-shell.wasm from there.
Run `zig build wasm wasm-threads wasm-shell wasm-host` before the build.
"""

import html
import json
import os
import posixpath
import re
import shutil
import subprocess
import sys
from pathlib import Path

from markdown_it import MarkdownIt

sys.path.insert(0, str(Path(__file__).resolve().parent))
import reference  # noqa: E402  (tools/reference.py: the table of the command reference)

# The script in the head of each page that applies the saved color theme
# (docs/site/theme.js) before the first paint.
THEME_HEAD = ('<script>try{var t=localStorage.getItem("beetlebug-theme");'
              'if(t=="light"||t=="dark")document.documentElement.dataset.theme=t}catch(e){}</script>')
ROOT = Path(__file__).resolve().parent.parent
REPO = "https://github.com/beetlebugorg/ztcl"
SITE = "https://beetlebug.org/ztcl/"

# The lessons of the Learn course (docs/dev/learn.md): docs/learn/NN-slug.md
# is the page learn/NN-slug/, and the first line of the file is its title.
# A lesson of the advanced track has a number from 90.
LEARN = ROOT / "docs" / "learn"
LESSONS, ADVANCED = [], []
for _path in sorted(LEARN.glob("[0-9][0-9]-*.md")):
    _n = int(_path.name[:2])
    _title = _path.read_text(encoding="utf-8").partition("\n")[0].lstrip("# ").strip()
    if _n >= 90:
        ADVANCED.append((f"docs/learn/{_path.name}", f"learn/{_path.stem}/", "Learn: advanced", _title))
    else:
        LESSONS.append((f"docs/learn/{_path.name}", f"learn/{_path.stem}/", "Learn", f"{_n}. {_title}"))
FIRST_LESSON = LESSONS[0][1]
# The old anchors of the one long page learn/ and their lessons.
LEARN_ANCHORS = {
    "words-and-substitution": "01", "variables-and-numbers": "02", "lists": "03", "dicts": "03",
    "control-flow": "04", "procs": "04", "strings": "05", "errors": "06", "namespaces": "07",
    "files": "08", "events": "09", "coroutines": "09", "objects": "10", "lambdas": "04",
    "mistakes-to-avoid": "04",
}

# Source file, page folder, sidebar group, sidebar title. A group
# "GROUP/PART" is a part of GROUP with a small heading in the sidebar: the
# modules are in parts by topic. Each title of a group has one form: the
# name of the command for a module, and a short phrase for a guide. Plans, task
# lists, and reports are in docs/dev/ and are not part of the site.
PAGES = [
    ("README.md", "overview/", "Start", "Overview"),
    ("docs/install.md", "install/", "Start", "Install"),
    ("docs/quickstart.md", "quickstart/", "Start", "Quick start"),
    ("docs/cli.md", "cli/", "Start", "The ztcl program"),
    ("docs/projects.md", "projects/", "Build a program", "Projects and libraries"),
    ("docs/build.md", "build/", "Build a program", "Build a program"),
    ("docs/targets.md", "targets/", "Build a program", "Targets"),
    ("docs/strip.md", "strip/", "Build a program", "Strip a program"),
    ("docs/android.md", "android/", "Build a program", "Android"),
    *LESSONS,
    ("docs/language.md", "language/", "Learn", "Coming from tclsh"),
    ("docs/compatibility.md", "compatibility/", "Learn", "Compatibility"),
    ("docs/tcl91.md", "tcl91/", "Learn", "Tcl 9.1"),
    ("docs/i18n.md", "i18n/", "Learn", "Translations"),
    *ADVANCED,
    ("SECURITY.md", "security/", "Sandbox", "Security model"),
    ("docs/limits.md", "limits/", "Sandbox", "Limits and capabilities"),
    ("docs/threads.md", "threads/", "Sandbox", "Threads"),
    ("docs/isolation.md", "isolation/", "Sandbox", "Isolated threads"),
    ("docs/metering.md", "metering/", "Sandbox", "Metering"),
    ("docs/agents.md", "agents/", "Sandbox", "Sandboxed agents"),
    ("docs/vm.md", "vm/", "Sandbox", "Linux guests"),
    ("docs/processes.md", "processes/", "Sandbox", "Run programs"),
    ("docs/web/README.md", "web/", "Web APIs", "All Web APIs"),
    ("docs/web/serial.md", "web/serial/", "Web APIs", "Serial ports"),
    ("docs/web/usb.md", "web/usb/", "Web APIs", "USB devices"),
    ("docs/web/bluetooth.md", "web/bluetooth/", "Web APIs", "Bluetooth devices"),
    ("docs/web/hid.md", "web/hid/", "Web APIs", "HID devices"),
    ("docs/web/midi.md", "web/midi/", "Web APIs", "MIDI ports"),
    ("docs/web/gamepad.md", "web/gamepad/", "Web APIs", "Gamepads"),
    ("docs/embedding.md", "embedding/", "Embed", "Embed in Zig"),
    ("docs/libztcl.md", "libztcl/", "Embed", "The C library (libztcl)"),
    ("docs/webassembly.md", "webassembly/", "Embed", "WebAssembly"),
    ("docs/dom.md", "dom/", "Embed", "Tcl in a web page"),
    ("docs/shell.md", "shell/", "Tools", "The shell"),
    ("docs/debugging.md", "debugging/", "Tools", "Debugging"),
    ("docs/debug/probes.md", "debugging/probes/", "Tools", "Probes and ztcl debug"),
    ("docs/debug/replay.md", "debugging/replay/", "Tools", "Record and replay"),
    ("docs/debug/limits.md", "debugging/limits/", "Tools", "Over a limit"),
    ("docs/debug/slow.md", "debugging/slow/", "Tools", "A slow proc"),
    ("docs/debug/mcp.md", "debugging/mcp/", "Tools", "MCP tools"),
    ("docs/debug/editor.md", "debugging/editor/", "Tools", "A debugger in the editor"),
    ("docs/observe.md", "observe/", "Tools", "Observe a running program"),
    ("docs/jit.md", "jit/", "Tools", "The JIT"),
    ("docs/typesetting.md", "typesetting/", "Tools", "Typesetting in Tcl"),
    ("docs/pdf.md", "pdf/", "Tools", "PDF documents"),
    ("docs/reference/README.md", "reference/", "Reference", "Commands"),
    ("docs/modules/README.md", "modules/", "Modules", "All modules"),
    ("docs/modules/json.md", "modules/json/", "Modules/Data", "ztcl::json"),
    ("docs/modules/tensor.md", "modules/tensor/", "Modules/Data", "ztcl::tensor"),
    ("docs/modules/crypto.md", "modules/crypto/", "Modules/Data", "ztcl::crypto"),
    ("docs/modules/text.md", "modules/text/", "Modules/Text and PDF", "ztcl::text"),
    ("docs/modules/markdown.md", "modules/markdown/", "Modules/Text and PDF", "ztcl::markdown"),
    ("docs/modules/typeset.md", "modules/typeset/", "Modules/Text and PDF", "ztcl::typeset"),
    ("docs/modules/pdf.md", "modules/pdf/", "Modules/Text and PDF", "ztcl::pdf"),
    ("docs/modules/open.md", "modules/open/", "Modules/System", "ztcl::open"),
    ("docs/modules/notify.md", "modules/notify/", "Modules/System", "ztcl::notify"),
    ("docs/modules/watch.md", "modules/watch/", "Modules/System", "ztcl::watch"),
    ("docs/modules/appdata.md", "modules/appdata/", "Modules/System", "ztcl::appdata"),
    ("docs/modules/file.md", "modules/file/", "Modules/System", "ztcl::file"),
    ("docs/modules/tui.md", "modules/tui/", "Modules/System", "ztcl::tui"),
    ("docs/modules/pty.md", "modules/pty/", "Modules/System", "ztcl::pty"),
    ("docs/modules/vt.md", "modules/vt/", "Modules/System", "ztcl::vt"),
    ("docs/modules/template.md", "modules/template/", "Modules/Text and PDF", "ztcl::template"),
    ("docs/modules/tls.md", "modules/tls/", "Modules/System", "ztcl::tls"),
    ("docs/modules/vm.md", "modules/vm/", "Modules/System", "ztcl::vm"),
    ("docs/modules/sysinfo.md", "modules/sysinfo/", "Modules/System", "ztcl::sysinfo"),
    ("docs/modules/win.md", "modules/win/", "Modules/System", "ztcl::win"),
    ("docs/modules/mac.md", "modules/mac/", "Modules/System", "ztcl::mac"),
    ("docs/modules/device.md", "modules/device/", "Modules/Devices", "ztcl::device"),
    ("docs/modules/location.md", "modules/location/", "Modules/Devices", "ztcl::location"),
    ("docs/modules/motion.md", "modules/motion/", "Modules/Devices", "ztcl::motion"),
    ("docs/modules/audio.md", "modules/audio/", "Modules/Devices", "ztcl::audio"),
    ("docs/modules/wasm-device.md", "modules/wasm-device/", "Modules/Devices", "ztcl::device (WebAssembly)"),
    ("docs/modules/wasm.md", "modules/wasm/", "Modules/WebAssembly", "ztcl::wasm"),
    ("docs/modules/wasm-host.md", "modules/wasm-host/", "Modules/WebAssembly", "ztcl::wasm::host"),
    ("docs/modules/web.md", "modules/web/", "Modules/Web APIs", "web"),
    ("docs/modules/web-bluetooth.md", "modules/web-bluetooth/", "Modules/Web APIs", "web::bluetooth"),
    ("docs/modules/web-gamepad.md", "modules/web-gamepad/", "Modules/Web APIs", "web::gamepad"),
    ("docs/modules/web-midi.md", "modules/web-midi/", "Modules/Web APIs", "web::midi"),
    ("docs/modules/web-usb.md", "modules/web-usb/", "Modules/Web APIs", "web::usb"),
    ("docs/modules/web-hid.md", "modules/web-hid/", "Modules/Web APIs", "web::hid"),
    ("docs/modules/probe.md", "modules/probe/", "Modules/Debugging", "ztcl::probe"),
    ("docs/modules/disasm.md", "modules/disasm/", "Modules/Debugging", "ztcl::disasm"),
    ("docs/modules/code.md", "modules/code/", "Modules/Debugging", "ztcl::code"),
    ("docs/modules/agent.md", "modules/agent/", "Modules/Agents and metering", "ztcl::agent"),
    ("docs/modules/meter.md", "modules/meter/", "Modules/Agents and metering", "ztcl::meter"),
    ("docs/modules/gc.md", "modules/gc/", "Modules/Agents and metering", "ztcl::gc"),
    ("docs/usecases/README.md", "usecases/", "Use cases", "All use cases"),
    ("docs/usecases/untrusted-code.md", "usecases/untrusted-code/", "Use cases", "Run untrusted code"),
    ("docs/usecases/metering.md", "usecases/metering/", "Use cases", "Meter and bill scripts"),
    ("docs/usecases/personal-tools.md", "usecases/personal-tools/", "Use cases", "Scripts and personal tools"),
    ("docs/usecases/ai.md", "usecases/ai/", "Use cases", "AI and numeric work"),
    ("docs/usecases/embed.md", "usecases/embed/", "Use cases", "Embed in another program"),
    ("docs/usecases/agents.md", "usecases/agents/", "Use cases", "Agents"),
    ("docs/performance.md", "performance/", "Project", "Performance"),
    ("docs/tls.md", "tls/", "Project", "TLS 1.3"),
    ("docs/faq.md", "faq/", "Project", "FAQ"),
    ("CHANGELOG.md", "changelog/", "Project", "Changelog"),
    ("CONTRIBUTING.md", "contributing/", "Project", "Contributing"),
    ("docs/hangar-floor.md", "hangar-floor/", "Project", "How the project is run"),
    ("docs/references/tcl.md", "references/tcl/", "Project", "References"),
]
# Old page folders and their new place.
REDIRECTS = {
    "npm/": "install/#npm",
    "design/": f"{REPO}/blob/main/docs/dev/design.md",
    "testing/": "performance/",
    "tcl9/": "language/#tcl-9",
    "release/": "changelog/",
    "roadmap/": "faq/#where-is-the-roadmap",
}
PAGE_OF = {src: page for src, page, _, _ in PAGES}

SITE_DIR = ROOT / "docs" / "site"
PLAYGROUND = SITE_DIR / "playground"
# The files of the playground from web/ and zig-out/lib/.
WEB_FILES = ["ztcl.mjs", "ztcl-worker.mjs", "ztcl-threads.mjs", "ztcl-thread-worker.mjs", "ztcl-shell.mjs", "ztcl-web.mjs", "webidl-table.mjs"]
WASM_FILES = ["ztcl.wasm", "ztcl-threads.wasm", "ztcl-async.wasm", "ztcl-shell.wasm", "ztcl-host.wasm"]
# The HTML pages of docs/site and the page folder of each.
HTML_PAGES = [(SITE_DIR / "index.html", ""), (PLAYGROUND / "index.html", "playground/"), (SITE_DIR / "try" / "index.html", "try/")]


def slug(text):
    text = re.sub(r"[^\w\- ]", "", text.lower()).strip()
    return re.sub(r" +", "-", text)


def inline_text(token):
    return "".join(c.content for c in (token.children or []) if c.type in ("text", "code_inline"))


def rel(from_page, to_page):
    path = posixpath.relpath(to_page or ".", from_page or ".")
    return "./" if path == "." else path.rstrip("/") + "/"


# The forms of command text (docs/dev/reference.md#commands-in-the-docs).
# A capital word of a synopsis is a placeholder.
CAPS = re.compile(r"\b[A-Z][A-Z0-9_]*(?:-[A-Z0-9_]+)*\b")


def synopsis_html(text):
    out, pos = [], 0
    for m in CAPS.finditer(text):
        out += [html.escape(text[pos:m.start()]), f"<var>{html.escape(m.group(0))}</var>"]
        pos = m.end()
    return "".join(out) + html.escape(text[pos:])


def command_block(tokens, idx):
    """The HTML of a block with a form of its own, or None.

    The `tcl` block after the heading Synopsis is a synopsis, as on a page
    of the reference. A `console` block is a session of the shell: each
    line that starts with `$ ` is a command, and the other lines are its
    output. The prompt is not part of a copy of the text."""
    t = tokens[idx]
    lang = t.info.strip().split(" ")[0]
    if lang == "tcl" and idx >= 2 and tokens[idx - 1].type == "heading_close" and tokens[idx - 2].content == "Synopsis":
        return f'<pre class="ref-syn"><code>{synopsis_html(t.content.rstrip(chr(10)))}</code></pre>\n'
    if lang == "console":
        lines = []
        for line in t.content.rstrip("\n").split("\n"):
            if line.startswith("$ "):
                lines.append(f'<span class="ref-p">$ </span>{html.escape(line[2:])}')
            else:
                lines.append(html.escape(line))
        return f'<pre class="ref-ex session"><code>{chr(10).join(lines)}</code></pre>\n'
    return None


def heading_vars(body):
    """Marks the placeholders of a heading that is one synopsis in code."""
    return re.sub(r"(<h3[^>]*><code>)([^<]*)(</code></h3>)",
                  lambda m: m.group(1) + synopsis_html(html.unescape(m.group(2))) + m.group(3), body)


class Build:
    def __init__(self):
        self.md = MarkdownIt("commonmark", {"html": False}).enable("table").enable("strikethrough")
        plain = self.md.renderer.rules.get("fence")

        def fence(tokens, idx, options, env):
            t = tokens[idx]
            if t.meta.get("shell"):
                return self.shell_html(t.content)
            if t.meta.get("define"):
                code = html.escape(t.content)
                return (f'<figure class="zdefine"><pre><code class="language-tcl">{code}</code></pre>'
                        f'<figcaption><button type="button" class="zrun-box" data-cmd="{html.escape(t.content.rstrip(), quote=True)}">'
                        f'Run in the shell</button></figcaption></figure>\n')
            if t.meta.get("helper"):
                return self.helper_html(t.meta["helper"], t.meta["id"], t.content)
            if t.meta.get("file"):
                name = html.escape(t.meta["file"])
                return f'<figure class="zfile"><figcaption><code>{name}</code></figcaption>{plain(tokens, idx, options, env)}</figure>\n'
            if not t.meta.get("live"):
                return command_block(tokens, idx) or plain(tokens, idx, options, env)
            # A live example (docs/site/live.js): an editor and its output.
            # The output of the page shows until the example runs. An
            # example of ztcl::vt also gets a view of the screen.
            term = ' data-term="1"' if "ztcl::vt" in t.content else ""
            # A DOM example runs in the page with ztcl-host.wasm, and its
            # HTML is the stage: the root element of `dom`.
            stage = f'<div class="ld-stage">{t.meta["dom"]}</div>' if "dom" in t.meta else ""
            dom = ' data-dom="1"' if stage else ""
            # An example of ztcl::typeset, ztcl::pdf, ztcl::probe, or
            # ztcl::disasm runs in ztcl-shell.wasm, the build that has
            # them, with the fonts of the site that it names (book/fonts/
            # on the site), and the page shows the SVG and PDF files that
            # it writes.
            kit = ""
            if re.search(r"ztcl::(typeset|pdf|probe|disasm)", t.content):
                fonts = " ".join(sorted(set(re.findall(r"book/fonts/[\w.-]+\.ttf", t.content))))
                kit = ' data-wasm="ztcl-shell.wasm"' + (f' data-files="{fonts}"' if fonts else "")
            return (f'<figure class="live-demo" id="{t.meta["id"]}"{term}{dom}{kit}><div class="ld-code"><pre><code class="language-tcl">'
                    f'{html.escape(t.content)}</code></pre></div>{stage}<pre class="ld-out" aria-live="polite">{html.escape(t.meta.get("out", ""))}</pre>'
                    f'<figcaption class="ld-bar"><span class="ld-tag">Live</span></figcaption></figure>\n')
        self.md.renderer.rules["fence"] = fence
        self.anchors = {}
        # Each command name of the reference and its page, for the links
        # of the lessons.
        self.ref_names = {n: f"reference/{reference.slug(e['name'])}/" for e in reference.parse() for n in reference.names(e) if "::" not in n or n.startswith("ztcl::")}
        self.checkpoints = {}
        self.files_of = {}
        self.links = []
        # The links to a URL of the site: (source, path, anchor).
        self.site_links = []
        # The head of a page of a TOML entry of the reference: its meta
        # description and its JSON-LD.
        self.meta = {}

    def live_blocks(self, src, tokens):
        """Reads the comment lines before a code block and drops them.

        `<!-- live -->` and `<!-- run -->` make a `tcl` block a live example.
        tools/doc-examples.tcl runs each `<!-- run -->` block, and a `text`
        block after it is its output: the page shows that output until the
        example runs in the page. `<!-- run: FLAGS -->` needs capabilities
        of the runner, so the page shows its blocks as plain code.

        `<!-- shell -->` puts the shell of the page (docs/site/shell.js) in
        place of a `tcl` block. The block is the state of the page: the
        shell runs it first, and the page shows it below the shell.
        `<!-- file: NAME -->` makes a code block a read-only file of that
        shell. `<!-- helper: TITLE -->` makes a `tcl` block a helper
        (docs/site/helper.js): a ztk app that builds a command and gives
        it to the shell. Each other comment line stops the build, so that
        no comment shows as text on a page."""
        out, i, count = [], 0, 0
        self.page_files, self.page_shell, helpers, needs_shell = {}, False, 0, False
        self.checkpoint = None
        while i < len(tokens):
            t = tokens[i]
            text = tokens[i + 1].content.strip() if t.type == "paragraph_open" and i + 1 < len(tokens) else ""
            if text.startswith("<!--"):
                fence = tokens[i + 3] if i + 3 < len(tokens) else None
                if fence is None or fence.type != "fence":
                    raise SystemExit(f"{src}: a comment line is not just before a code block: {text}")
                if text.startswith("<!-- file: ") and text.endswith(" -->"):
                    name = text[len("<!-- file: "):-4].strip()
                    self.page_files[name] = fence.content
                    fence.meta = {"file": name}
                    out.append(fence)
                    i += 4
                    continue
                if fence.info.strip() != "tcl":
                    raise SystemExit(f"{src}: a comment line is not just before a tcl block: {text}")
                if text.startswith("<!-- run:"):
                    i += 3
                    continue
                if text == "<!-- checkpoint -->" or text.startswith("<!-- checkpoint: "):
                    # The state of a lesson at its start: the course shell
                    # runs it first, and the page shows it folded at the end.
                    self.checkpoint = fence.content
                    i += 4
                    continue
                if text == "<!-- define -->":
                    # The code box of a lesson, with a button that runs it
                    # in the course shell.
                    fence.meta = {"define": True}
                    out.append(fence)
                    i += 4
                    continue
                if text == "<!-- shell -->":
                    if self.page_shell:
                        raise SystemExit(f"{src}: a page has one shell")
                    self.page_shell = True
                    fence.meta = {"shell": True}
                    out.append(fence)
                    i += 4
                    continue
                if text.startswith("<!-- helper: ") and text.endswith(" -->"):
                    helpers += 1
                    fence.meta = {"helper": text[len("<!-- helper: "):-4].strip(), "id": f"helper-{helpers}"}
                    if not re.search(r"^# shell: none$", fence.content, re.M):
                        needs_shell = True
                    out.append(fence)
                    i += 4
                    continue
                if text == "<!-- dom -->":
                    # A live example of `dom`: a tcl block, then an html
                    # block with the elements of the stage.
                    stage = tokens[i + 4] if i + 4 < len(tokens) else None
                    if stage is None or stage.type != "fence" or stage.info.strip() != "html":
                        raise SystemExit(f"{src}: <!-- dom --> needs an html block after the tcl block")
                    count += 1
                    fence.meta = {"live": True, "id": f"live-{count}", "dom": stage.content}
                    out.append(fence)
                    i += 5
                    continue
                if text not in ("<!-- live -->", "<!-- run -->"):
                    raise SystemExit(f"{src}: an unknown comment line: {text}")
                count += 1
                fence.meta = {"live": True, "id": f"live-{count}"}
                out.append(fence)
                i += 4
                after = tokens[i] if i < len(tokens) else None
                if text == "<!-- run -->" and after is not None and after.type == "fence" and after.info.strip() == "text":
                    fence.meta["out"] = after.content
                    i += 1
                continue
            out.append(t)
            i += 1
        if needs_shell and not self.page_shell and self.checkpoint is None:
            raise SystemExit(f"{src}: a page with a helper needs a shell (<!-- shell -->)")
        return out

    def shell_html(self, setup):
        """The shell of a docs page, with the state of the page (setup)
        and its files. The poster is the first screen as text."""
        banner = "ztcl in your browser. No network or clock.\\nThe state of this page is loaded. Each command can use 10,000,000 compute units."
        files = "".join(f" {html.escape(n)}" for n in self.page_files)
        if files:
            banner += f"\\nRead-only files:{files}"
        poster = html.escape(banner.replace("\\n", "\n"))
        data = json.dumps({"setup": setup, "files": self.page_files}).replace("</", "<\\/")
        return f"""<div class="zshell zpage-shell" id="shell" style="--rows: 12" data-rows="12" data-label="ztcl shell of this page. Type a Tcl command. Tab completes." data-banner="{html.escape(banner)}">
  <div class="bar"><i></i><i></i><i></i><span>ztcl shell</span><button type="button" class="zshell-dock" aria-pressed="false" hidden>Keep in view</button><label><input class="zshell-vi" type="checkbox" disabled> vim keys</label></div>
<pre class="zshell-poster" aria-hidden="true">{poster}
<span class="p">%</span> </pre>
  <div class="zshell-foot">
    <span class="zshell-hint" id="shell-hint"><kbd>Tab</kbd> completes. <kbd>Up</kbd> is history. <kbd>Ctrl-X</kbd> <kbd>Ctrl-E</kbd> edits. <kbd>Alt-I</kbd> inspects the last result. <kbd>Esc</kbd> <kbd>Tab</kbd> leaves.</span>
    <span class="zshell-meter"><span>Compute limit: 10,000,000 compute units for each command</span><progress value="0" max="10000000" aria-label="Compute units of the last command"></progress></span>
  </div>
  <noscript><p class="zshell-foot">The shell needs JavaScript and WebAssembly.</p></noscript>
  <script type="application/json" class="zpage-state">{data}</script>
</div>
<details class="zsetup"><summary>The state of the shell</summary><pre><code class="language-tcl">{html.escape(setup)}</code></pre></details>
"""

    @staticmethod
    def course_html(page, setup, files):
        """The shell of the Learn course. It starts closed, as the button
        Try it at the bottom right of the window. The button and each Run
        link open it: as a panel at the bottom right of a wide window,
        which the reader can resize and close, and as a sheet at the
        bottom of a narrow one. It is fixed in the window, so that a Run
        link never scrolls the page. shell.js runs the checkpoint of the
        lesson (setup), then the commands that the reader ran on this
        lesson in this tab. With no JavaScript the button and the shell
        stay hidden."""
        banner = "ztcl in your browser. No network or clock.\\nThe state of this page is loaded.\\nEach command can use 10,000,000 compute units."
        if files:
            banner += "\\nRead-only files:" + "".join(f" {n}" for n in files)
        data = json.dumps({"setup": setup or "", "files": files}).replace("</", "<\\/")
        lesson = page.strip("/").replace("/", ":")
        return f"""<aside class="zcourse-dock" aria-label="The shell of the course">
<button type="button" class="zcourse-open" aria-controls="shell" aria-expanded="false" hidden>Try it</button>
<div class="zshell zpage-shell zcourse" id="shell" data-rows="12" data-lesson="{lesson}" data-label="ztcl shell of this page. Type a Tcl command. Tab completes." data-banner="{html.escape(banner)}">
  <span class="zcourse-grip" aria-hidden="true" title="Drag to resize"></span>
  <div class="bar"><i></i><i></i><i></i><span>ztcl shell</span><button type="button" class="zcourse-again">Start again</button><button type="button" class="zcourse-close">Close</button></div>
<pre class="zshell-poster" aria-hidden="true">{html.escape(banner.replace("\\n", chr(10)))}
<span class="p">%</span> </pre>
  <div class="zshell-foot">
    <span class="zshell-hint" id="shell-hint">A <kbd>Run</kbd> link on this page runs its command here. <kbd>Tab</kbd> completes. <kbd>Up</kbd> is history. <kbd>Esc</kbd> <kbd>Tab</kbd> leaves.</span>
    <span class="zshell-meter"><span>Compute limit: 10,000,000 compute units for each command</span><progress value="0" max="10000000" aria-label="Compute units of the last command"></progress></span>
  </div>
  <noscript><p class="zshell-foot">The shell needs JavaScript and WebAssembly.</p></noscript>
  <script type="application/json" class="zpage-state">{data}</script>
</div></aside>
"""

    @staticmethod
    def helper_html(title, hid, script):
        """A helper: a ztk app in a box of a fixed height, so that the page
        does not move when it starts. The code shows below it."""
        lines = script.count("\n")
        m = re.search(r"^# height: (\d+)$", script, re.M)
        height = int(m.group(1)) if m else 240
        # The comment is `<!-- helper: TITLE | CAPTION -->`. The title
        # names the tool, and the caption says what to do with it.
        title, _, caption = title.partition("|")
        t = html.escape(title.strip())
        c = html.escape(caption.strip())
        # A helper with the line `# shell: none` runs no command. It shows
        # the shape of the commands of a module that the page cannot run.
        alone = re.search(r"^# shell: none$", script, re.M)
        hint = ("Its commands do not run in this page." if alone else
                "Put in the shell puts the command on the line of the shell of this page.")
        # A helper with the line `# toy` is an app of a lesson, with no
        # command for the shell.
        toy = re.search(r"^# toy$", script, re.M)
        tag, what = ("Toy", "this window") if toy else ("Tool", "this tool")
        if toy:
            hint = ""
        return (f'<figure class="zhelper" id="{hid}" aria-label="Helper: {t}"{' data-shell="none"' if alone else ''}>'
                f'<figcaption class="zhelper-bar"><span class="zhelper-tag">{tag}</span><span class="zhelper-title">{t}</span>'
                f'{f"<span class=\"zhelper-caption\">{c}</span>" if c else ""}{f'<span class="zhelper-hint">{hint}</span>' if hint else ""}</figcaption>'
                f'<div class="zhelper-app" style="height: {height}px"><p class="zhelper-poster">It starts when it comes into view. It needs JavaScript and WebAssembly.</p></div>'
                f'<details><summary>How {what} is made: {lines} lines of Tcl with the ztk GUI toolkit</summary><pre><code class="language-tcl">{html.escape(script)}</code></pre></details></figure>\n')

    def render(self, src, page, text=None):
        if text is None:
            text = (ROOT / src).read_text(encoding="utf-8")
            if src == "CHANGELOG.md":
                # The entries of changes/ that no release has moved yet.
                sys.path.insert(0, str(ROOT / "tools"))
                import changelog
                found = [t for _, t in changelog.entries(ROOT)]
                if found:
                    text = changelog.with_entries(text, found)
        tokens = self.live_blocks(src, self.md.parse(text))
        ids, seen, title, linked = set(), {}, None, set()
        for i, token in enumerate(tokens):
            if token.type == "heading_open":
                text = inline_text(tokens[i + 1])
                title = title or text
                base = slug(text)
                n = seen.get(base, 0)
                seen[base] = n + 1
                anchor = base if n == 0 else f"{base}-{n}"
                token.attrSet("id", anchor)
                ids.add(anchor)
            if token.type == "inline":
                kids = token.children or []
                for k, child in enumerate(kids):
                    if child.type == "link_open" and child.attrGet("href") == "run:":
                        # A Run link: [`command`](run: "result"). A click runs
                        # the command in the course shell.
                        code = kids[k + 1] if k + 1 < len(kids) else None
                        if code is None or code.type != "code_inline" or kids[k + 2].type != "link_close":
                            raise SystemExit(f"{src}: a run: link has one code span: {inline_text(token)}")
                        cmd = html.escape(code.content, quote=True)
                        want = child.attrGet("title")
                        want = "" if want is None else f' data-want="{html.escape(want, quote=True)}"'
                        child.type, child.tag = "html_inline", ""
                        child.content = f'<span class="zrun" role="button" tabindex="0" data-cmd="{cmd}"{want} aria-label="Run in the shell: {cmd}">'
                        kids[k + 2].type, kids[k + 2].content = "html_inline", "</span>"
                    elif child.type == "link_open":
                        child.attrSet("href", self.link(src, page, child.attrGet("href")))
                    elif child.type == "image" and re.sub(r"^(\.\./)+", "", child.attrGet("src")).startswith("images/"):
                        # docs/images/ goes to images/ of the site. A page in
                        # a folder of docs/ names it as ../images/.
                        child.attrSet("src", re.sub(r"^(\.\./)+", "", child.attrGet("src")))
                        if not (ROOT / "docs" / child.attrGet("src")).exists():
                            raise SystemExit(f"{src}: a missing image: {child.attrGet('src')}")
                        child.attrSet("src", rel(page, "images/") + child.attrGet("src")[len("images/"):])
                    elif (page.startswith("learn/") and child.type == "code_inline" and child.content in self.ref_names
                          and child.content not in linked and not (k > 0 and kids[k - 1].type in ("link_open", "html_inline"))):
                        # The first mention of a command in a lesson links
                        # to its page of the command reference.
                        linked.add(child.content)
                        target = rel(page, self.ref_names[child.content])
                        child.type, child.tag = "html_inline", ""
                        child.content = f'<a class="ref-link" href="{target}"><code>{html.escape(child.content)}</code></a>'
        self.anchors[page] = ids
        self.checkpoints[page] = self.checkpoint
        self.files_of[page] = self.page_files
        body = self.md.renderer.render(tokens, self.md.options, {})
        body = body.replace("<table>", '<div class="table"><table>').replace("</table>", "</table></div>")
        # A chart of docs/site/bench/ (an image of its light form in the
        # Markdown) becomes a <picture> of assets/bench/ with its dark form.
        def chart(m):
            src = f'{rel(page, "")}assets/bench/{m.group(1)}'
            return (f'<picture><source media="(prefers-color-scheme: dark)" srcset="{src}-dark.svg">'
                    f'<img class="chart-img" src="{src}-light.svg" alt="{m.group(2)}" loading="lazy"></picture>')
        body = re.sub(r'<img src="(?:\.\./)*(?:docs/)?site/bench/([\w-]+)-light\.svg" alt="([^"]*)"\s*/?>', chart, body)
        # A picture of the panel of `ztcl top` (docs/images/observe/) has a
        # light and a dark form, as a chart.
        def term(m):
            return (f'<picture><source media="(prefers-color-scheme: dark)" srcset="{m.group(1)}-dark.svg">'
                    f'<img class="term-img" src="{m.group(1)}-light.svg" alt="{m.group(2)}" loading="lazy"></picture>')
        body = re.sub(r'<img src="((?:\.\./)*images/observe/[\w-]+)-light\.svg" alt="([^"]*)"\s*/?>', term, body)
        return title or src, heading_vars(self.alerts(body))

    def link(self, src, page, href):
        if href.startswith(SITE):
            # A link to a URL of the site, as a README has it: a relative
            # link on the site. check_site_links checks its target.
            path, _, frag = href[len(SITE):].partition("#")
            self.site_links.append((src, path, frag))
            if path in PAGE_OF.values():
                return rel(page, path) + (f"#{frag}" if frag else "")
            return href
        if re.match(r"^[a-z][a-z0-9+.-]*:", href) or href.startswith("//"):
            return href
        if href.startswith("#"):
            self.links.append((src, page, href[1:]))
            return href
        path, _, frag = href.partition("#")
        target = posixpath.normpath(posixpath.join(posixpath.dirname(src), path))
        if target in PAGE_OF:
            other = PAGE_OF[target]
            if frag:
                self.links.append((src, other, frag))
            return rel(page, other) + (f"#{frag}" if frag else "")
        if not (ROOT / target).exists():
            raise SystemExit(f"{src}: link to a missing file: {href}")
        kind = "tree" if (ROOT / target).is_dir() else "blob"
        return f"{REPO}/{kind}/main/{target}" + (f"#{frag}" if frag else "")

    @staticmethod
    def alerts(body):
        def replace(match):
            kind, rest = match.group(1).lower(), match.group(2)
            css = "alert warning" if kind in ("warning", "caution", "important") else "alert"
            return f'<div class="{css}"><p>{rest.strip()}</p></div>'
        return re.sub(r"<blockquote>\s*<p>\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(.*?)</p>\s*</blockquote>", replace, body, flags=re.S)

    def nav(self, page):
        # Each group is closed, except the group of the page.
        # A part of a group starts with a small heading.
        out, group, part = [], None, None
        # A page of the reference is in the group of reference/.
        home = "reference/" if page.startswith("reference/") else page
        active = next((section.partition("/")[0] for _, other, section, _ in PAGES if other == home), None)
        for _, other, section, label in PAGES:
            head, _, sub = section.partition("/")
            if head != group:
                if group is not None:
                    out.append("</details>")
                state = " open" if head == active else ""
                out.append(f"<details{state}><summary>{html.escape(head)}</summary>")
                group, part = head, None
            if sub and sub != part:
                out.append(f'<p class="navpart">{html.escape(sub)}</p>')
                part = sub
            current = ' aria-current="page"' if other == page else ""
            out.append(f'<a class="item" href="{rel(page, other)}"{current}>{html.escape(label)}</a>')
            if other == "reference/":
                # Each command of the reference, so that the rail keeps its
                # place on a reference page: the command of the page (or of
                # its subcommand) is the current entry (ztcl#1287).
                for title, top in getattr(self, "ref_tops", []):
                    mark = ' aria-current="page"' if top == page else ' aria-current="true"' if page.startswith(top) else ""
                    out.append(f'<a class="item cmd" href="{rel(page, top)}"{mark}>{html.escape(title)}</a>')
        if group is not None:
            out.append("</details>")
        out.append("<h2>Source</h2>")
        out.append(f'<a class="item" href="{REPO}">GitHub</a>')
        out.append(f'<a class="item" href="{REPO}/releases">Releases</a>')
        return "\n".join(out)

    def pdf_head(self, body, root):
        """Puts the icon of the PDF of all the docs on the line of the first
        heading of a page."""
        icon = ('<a class="page-pdf" href="{root}ztcl.pdf" title="All the docs as one PDF" aria-label="Download all the docs as one PDF"><svg width="16" height="16" viewBox="0 0 32 32" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M19 3H8a2 2 0 0 0-2 2v22a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V10Z"/><path d="M19 3v7h7"/><path d="M16 14v9M12 19.5l4 4 4-4"/></svg></a>').replace("{root}", root)
        m = re.match(r"\s*(<h1[^>]*>.*?</h1>)", body, re.S)
        if not m:
            return icon + body
        return f'<div class="page-head">{m.group(1)}{icon}</div>' + body[m.end():]

    def ref_pager(self, page):
        """The previous and the next page of the reference, in the order
        of the rail (each command, then its subcommands), and the index."""
        seq = self.ref_seq
        i = next(n for n, (other, _) in enumerate(seq) if other == page)
        out = []
        if i > 0:
            other, label = seq[i - 1]
            out.append(f'<a class="prev" href="{rel(page, other)}"><span>Previous</span>{html.escape(label)}</a>')
        if i + 1 < len(seq):
            other, label = seq[i + 1]
            out.append(f'<a class="next" href="{rel(page, other)}"><span>Next</span>{html.escape(label)}</a>')
        out.append(f'<a class="up" href="{rel(page, "reference/")}"><span>Index</span>All commands</a>')
        return f'<nav class="pager" aria-label="Pages">{"".join(out)}</nav>'

    @staticmethod
    def pager(page):
        pages = [(other, label) for _, other, _, label in PAGES]
        i = next(n for n, (other, _) in enumerate(pages) if other == page)
        out = []
        if i > 0:
            other, label = pages[i - 1]
            out.append(f'<a class="prev" href="{rel(page, other)}"><span>Previous</span>{html.escape(label)}</a>')
        if i + 1 < len(pages):
            other, label = pages[i + 1]
            out.append(f'<a class="next" href="{rel(page, other)}"><span>Next</span>{html.escape(label)}</a>')
        return f'<nav class="pager" aria-label="Pages">{"".join(out)}</nav>'

    def document(self, page, title, body):
        root = rel(page, "")
        meta = self.meta.get(page, {})
        name = f"{html.escape(title)} · {'Tcl command · ' if meta.get('head') else ''}ztcl"
        script = f'\n<script type="module" src="{root}assets/live.js"></script>' if 'class="live-demo"' in body else ""
        course, dock = page.startswith("learn/") or (page.startswith("reference/") and page != "reference/"), ""
        if course:
            setup = self.checkpoints.get(page) or ""
            dock = self.course_html(page, setup, self.files_of.get(page) or {})
            if setup:
                body += (f'<details class="zsetup"><summary>The state of the shell at the start of this lesson</summary>'
                         f'<pre><code class="language-tcl">{html.escape(setup)}</code></pre></details>\n')
        if 'class="zshell' in body or course:
            script += f'\n<script type="module" src="{root}assets/shell.js"></script>'
        if 'class="zhelper"' in body:
            script += f'\n<script type="module" src="{root}assets/helper.js"></script>'
        desc = html.escape(meta.get("description") or "A sandboxed Tcl interpreter in Zig, with a bytecode VM and a JIT.", quote=True)
        return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{name}</title><meta name="description" content="{desc}">
<link rel="canonical" href="{SITE}{page}">
<meta property="og:type" content="website"><meta property="og:site_name" content="beetlebug">
<meta property="og:title" content="{name}"><meta property="og:description" content="{desc}">
<meta property="og:url" content="{SITE}{page}"><meta property="og:image" content="{SITE}assets/social.png">
<meta property="og:image:width" content="2400"><meta property="og:image:height" content="1260">
<meta property="og:image:alt" content="ztcl: Modern Tcl for the AI era."><meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="{root}assets/favicon.svg" type="image/svg+xml">
<link rel="preload" href="{root}assets/fonts/Inter-Regular-Latin1.woff2" as="font" type="font/woff2" crossorigin><link rel="preload" href="{root}assets/fonts/Inter-Bold-Latin1.woff2" as="font" type="font/woff2" crossorigin><link rel="stylesheet" href="{root}assets/site.css"><link rel="stylesheet" href="{root}assets/reference.css">{script}{meta.get("head", "")}</head>
<body{' class="course"' if course else ''}><a class="skip" href="#content">Skip to the content</a>
<header class="top docs-top"><div class="wrap"><details class="bb-switch"><summary aria-label="beetlebug projects"><svg width="18" height="18" viewBox="0 0 32 32" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M11 6.5 8.5 3.5M21 6.5l2.5-3"/><circle cx="16" cy="9" r="4"/><path d="M16 13c-5.5 0-8.5 4-8.5 8.5S11 29 16 29s8.5-3 8.5-7.5S21.5 13 16 13Z"/><path d="M16 13v16"/><path d="M7.5 18 4 16.5M7.6 23.5 4 25M24.5 18l3.5-1.5M24.4 23.5 28 25"/></svg><span>beetlebug</span><span class="bb-caret">▾</span></summary><div class="bb-menu" role="menu"><a class="bb-home" href="https://beetlebug.org/"><span class="bb-glyph"><svg width="16" height="16" viewBox="0 0 32 32" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M11 6.5 8.5 3.5M21 6.5l2.5-3"/><circle cx="16" cy="9" r="4"/><path d="M16 13c-5.5 0-8.5 4-8.5 8.5S11 29 16 29s8.5-3 8.5-7.5S21.5 13 16 13Z"/><path d="M16 13v16"/><path d="M7.5 18 4 16.5M7.6 23.5 4 25M24.5 18l3.5-1.5M24.4 23.5 28 25"/></svg></span><span class="bb-name">beetlebug.org</span><small>All projects and builds</small></a><p>Toolkit</p><a href="https://beetlebug.org/ztcl/" aria-current="page"><span class="bb-glyph">tcl</span><span class="bb-name">ztcl</span><small>Tcl in Zig</small></a><a href="https://beetlebug.org/ztk/"><span class="bb-glyph">tk</span><span class="bb-name">ztk</span><small>Tk in Zig</small></a><a href="https://beetlebug.org/flight-manual/"><span class="bb-glyph">fm</span><span class="bb-name">Flight Manual</span><small>Docs sites in ztcl</small></a><a href="https://beetlebug.org/hangar-floor/"><span class="bb-glyph">hf</span><span class="bb-name">Hangar Floor</span><small>Projects run by AI</small></a><p>Desktop</p><a href="https://beetlebug.org/boxedin/"><span class="bb-glyph">bx</span><span class="bb-name">BoxedIn</span><small>Tiling for macOS</small></a><p>Printing</p><a href="https://zslice.beetlebug.org/docs.html"><span class="bb-glyph">zs</span><span class="bb-name">zslice</span><small>FDM slicer in Zig</small></a><a href="https://beetlebug.org/printdeck/"><span class="bb-glyph">pd</span><span class="bb-name">printdeck</span><small>Klipper touch deck</small></a><a href="https://printdeck.beetlebug.org/"><span class="bb-glyph">pd</span><span class="bb-name">printdeck cloud</span><small>Prints from anywhere</small></a><p>Marine</p><a href="https://beetlebug.org/lookout-marine/"><span class="bb-glyph">lm</span><span class="bb-name">lookout marine</span><small>ENC chartplotter</small></a></div></details><span class="bb-sep">/</span><nav class="sites" aria-label="Sites"><a href="{root}" aria-current="true">ztcl</a><a href="https://beetlebug.org/ztk/">ztk</a></nav><script>addEventListener("DOMContentLoaded",function(){{var c=document.querySelector(".sites a[aria-current]"),o=document.querySelector(".sites a:not([aria-current])");if(!c||!o)return;var r=c.href,h=location.href.split(/[?#]/)[0];if(h.indexOf(r)!=0)return;var s=h.slice(r.length).split("/")[0];if(!s||s=="index.html")return;var p={{"reference":"reference/","playground":"play/","try":"play/"}}[s];o.href=o.href+(o.href.slice(-1)=="/"?"":"/")+(p===undefined?"overview/":p);}});</script>
<nav class="toplinks" aria-label="Site"><a href="{root}try/">Shell</a><a href="{root}playground/">Playground</a><a href="{root}reference/" title="Command reference">Reference</a><a href="{REPO}">GitHub</a><a href="{root}overview/" aria-current="page">Docs</a></nav></div></header>
<div class="docs"><input class="toc-toggle" type="checkbox" id="toc"><label class="toc-button" for="toc">Contents</label>
<aside class="sidebar"><nav aria-label="Documentation">{self.nav(page)}</nav></aside>
<script>
// The menu keeps its scroll place and the open and closed state of each
// group from page to page, before the first paint. The group of the
// current entry is always open. The menu moves only when the current
// entry is outside its visible part.
(function () {{
  var s = document.currentScript.previousElementSibling, k = "nav-scroll", ko = "nav-open";
  if (!s) return;
  var ds = s.querySelectorAll("details"), open = {{}};
  try {{ open = JSON.parse(sessionStorage.getItem(ko) || "{{}}"); }} catch (e) {{}}
  ds.forEach(function (d) {{
    var n = d.querySelector("summary").textContent;
    if (n in open && !d.querySelector("a[aria-current]")) d.open = open[n];
    d.addEventListener("toggle", function () {{
      open[n] = d.open;
      try {{ sessionStorage.setItem(ko, JSON.stringify(open)); }} catch (e) {{}}
    }});
  }});
  if (s.offsetParent === null) return;
  try {{ var v = sessionStorage.getItem(k); if (v !== null) s.scrollTop = +v; }} catch (e) {{}}
  var c = s.querySelector("a[aria-current]");
  if (c) {{
    var cr = c.getBoundingClientRect(), sr = s.getBoundingClientRect(), pad = 48;
    if (cr.top < sr.top + pad) s.scrollTop -= sr.top + pad - cr.top;
    else if (cr.bottom > sr.bottom - pad) s.scrollTop += cr.bottom - (sr.bottom - pad);
  }}
  addEventListener("pagehide", function () {{ try {{ sessionStorage.setItem(k, s.scrollTop); }} catch (e) {{}} }});
}})();
</script>
<main class="prose" id="content">{self.pdf_head(body, root)}{self.pager(page) if any(p == page for _, p, _, _ in PAGES) else self.ref_pager(page) if page in self.ref_index_of else ""}</main></div>{dock}
<footer class="foot docs-foot"><div class="wrap"><span>ztcl · Code <a href="https://github.com/beetlebugorg/ztcl/blob/main/LICENSE">BSD-2-Clause</a> · Docs <a href="https://github.com/beetlebugorg/ztcl/blob/main/LICENSE-docs">CC BY-NC-SA 4.0</a></span><span class="right"><a href="{root}">Home</a><a href="https://beetlebug.org/ztk/">ztk</a><a href="{REPO}">Source on GitHub</a></span></div></footer>
</body></html>
"""

    def check_html(self, path, at):
        """Checks each relative link of the HTML page `path` in the folder `at`."""
        text = path.read_text(encoding="utf-8")
        name = path.relative_to(ROOT)
        for href in re.findall(r'(?:href|src)="([^"]+)"', text):
            if re.match(r"^[a-z][a-z0-9+.-]*:", href) or href.startswith("//"):
                continue
            target, _, frag = href.partition("#")
            target = target.partition("?")[0]
            full = posixpath.normpath(posixpath.join(at, target or "."))
            full = "" if full == "." else full
            if full.startswith("assets/"):
                if not (SITE_DIR / full[len("assets/"):]).exists():
                    raise SystemExit(f"{name}: link to a missing file: {href}")
                continue
            if full.startswith("images/"):
                # The pictures of docs/images, which the build copies.
                if not (ROOT / "docs" / full).exists():
                    raise SystemExit(f"{name}: link to a missing file: {href}")
                continue
            if full in ("llms.txt", "llms-full.txt", "reference/api.json"):
                # The files for agents (agents()).
                continue
            if full == "ztcl.pdf":
                # The book of the site (pdf()).
                continue
            if full.startswith("playground/") and not href.endswith("/") and target:
                if not (self.playground_file(full[len("playground/"):])).exists():
                    raise SystemExit(f"{name}: link to a missing file: {href}")
                continue
            page = "" if full == "" else full.rstrip("/") + "/"
            if page == at:
                ids = set(re.findall(r'id="([^"]+)"', text))
            elif page in self.anchors:
                ids = self.anchors[page]
            elif page in {p for _, p in HTML_PAGES}:
                ids = set(re.findall(r'id="([^"]+)"', (SITE_DIR / page / "index.html").read_text(encoding="utf-8")))
            else:
                raise SystemExit(f"{name}: link to a missing page: {href}")
            if frag and frag not in ids:
                raise SystemExit(f"{name}: link to a missing anchor: {href}")

    @staticmethod
    def playground_file(name):
        if name in WEB_FILES:
            return ROOT / "web" / name
        if name.endswith(".wasm"):
            return ROOT / "zig-out" / "lib" / name
        return PLAYGROUND / name

    @staticmethod
    def agents(out):
        """The files for agents (https://llmstxt.org): llms.txt lists the
        pages, and llms-full.txt has the Markdown of each page."""
        intro = ("# ztcl\n\n> A Tcl interpreter in Zig with a bytecode VM and a JIT. A new interpreter has no host "
                 "access: the host turns on each capability by name, and sets a compute limit and a memory limit "
                 "before it runs a script that it did not write. It runs as a CLI, as a library in Zig, and in a "
                 "browser as WebAssembly.\n\n")
        lines, full, group = [intro], [intro], None
        for src, page, section, label in PAGES:
            section = section.partition("/")[0]
            if section != group:
                lines.append(f"\n## {section}\n\n")
                group = section
            lines.append(f"- [{label}]({SITE}{page})\n")
            full.append(f"\n\n<!-- {SITE}{page} -->\n\n" + (ROOT / src).read_text(encoding="utf-8"))
        lines.append(f"\n## For agents\n\n- [Full text]({SITE}llms-full.txt): the Markdown of each page above and of each command.\n"
                     f"- [api.json]({SITE}reference/api.json): each command with its synopsis, options, subcommands, capability, compute cost, examples, and errors.\n"
                     f"- [ztk](https://beetlebug.org/ztk/llms.txt): Tk on ztcl, for GUI apps.\n")
        (out / "llms.txt").write_text("".join(lines), encoding="utf-8")
        (out / "llms-full.txt").write_text("".join(full), encoding="utf-8")

    def reference_pages(self):
        """The pages of the command reference (tools/reference.py), and the
        list of each area for the index page reference/."""
        entries = reference.parse()
        # The pages of the Tcl entries, by entry, and the page of each
        # command and subcommand name of them.
        ref2 = reference.refdoc_json("pages") if any(e.get("format") == 2 for e in entries) else []
        self.ref2 = {p["title"]: p["page"] for p in ref2}
        self.legacy_pages = {n: f"reference/{reference.slug(e['name'])}/" for e in entries for n in reference.names(e)}
        pages, areas = [], []
        for area, label in reference.AREAS:
            items = [e for e in entries if e["area"] == area]
            if not items:
                continue
            rows = []
            for e in items:
                slug = reference.slug(e["name"])
                page = f"reference/{slug}/"
                if e.get("format") == 2:
                    for p in ref2:
                        if not p["page"].startswith(page):
                            continue
                        body = re.sub(r'href="refdoc:([^"]*)"', lambda m, at=p["page"]: f'href="{html.escape(self.ref_link(html.unescape(m.group(1)), at))}"', p["body"])
                        self.anchors[p["page"]] = set(re.findall(r'id="([^"]+)"', body))
                        self.meta[p["page"]] = {"description": p["description"], "head": p["head"]}
                        pages.append((p["page"], p["title"], body))
                else:
                    text = reference.markdown(e, lambda n: n)
                    title, body = self.render(f"docs/reference/{slug}/index.md", page, text)
                    self.meta[page] = {"description": reference.first_sentence(e["does"])}
                    pages.append((page, title, body))
                cap = f' <span class="ref-cap">{html.escape(e["cap"])}</span>' if "cap" in e else ""
                first = e["does"].split(". ")[0].rstrip(".") + "."
                rows.append(f'<li data-name="{html.escape(" ".join(reference.names(e)).lower())}"><a href="{slug}/"><code>{html.escape(e["name"])}</code></a>{cap} {re.sub(r"`([^`]+)`", r"<code>\1</code>", html.escape(first))}</li>')
            areas.append(f'<section class="ref-area"><h2 id="{area}">{html.escape(label)}</h2><ul class="ref-list">{"".join(rows)}</ul></section>')
        index = ('<p class="ref-search"><label>Find a command <input type="search" id="ref-q" autocomplete="off" spellcheck="false" placeholder="lsort, dict get, socket"></label></p>'
                 '<p class="ref-none" hidden>No command matches.</p>' + "".join(areas) +
                 '<script>{const q=document.getElementById("ref-q"),none=document.querySelector(".ref-none");'
                 'q.addEventListener("input",()=>{const t=q.value.trim().toLowerCase();let n=0;'
                 'document.querySelectorAll(".ref-list li").forEach(li=>{const on=!t||li.dataset.name.includes(t)||li.textContent.toLowerCase().includes(t);li.hidden=!on;if(on)n++;});'
                 'document.querySelectorAll(".ref-area").forEach(s=>{s.hidden=!s.querySelector("li:not([hidden])");});none.hidden=n>0;});}</script>')
        self.reference_md = [(page, reference.markdown(e, lambda n: n)) for e in entries for page in [f"reference/{reference.slug(e['name'])}/"]]
        self.api_json = reference.api(entries)
        return pages, index

    def ref_link(self, target, page):
        """The href of a link target of a Tcl entry (refdoc.tcl pages): a
        URL, `cmd:NAME` or `cmd:NAME#anchor` for a command or a
        subcommand, or a folder of the site with an optional anchor."""
        if re.match(r"^[a-z][a-z0-9+.-]*:", target) and not target.startswith("cmd:"):
            return target
        path, _, frag = target.partition("#")
        if path.startswith("cmd:"):
            name = path[4:]
            other = self.ref2.get(name) or self.legacy_pages.get(name) or self.legacy_pages.get(name.split()[0])
            if other is None:
                raise SystemExit(f"{page}: a link to a command with no page: {name}")
        else:
            other = path
            if other not in PAGE_OF.values() and other not in self.anchors and not other.startswith("reference/"):
                raise SystemExit(f"{page}: a link to a missing page: {target}")
        if frag:
            self.links.append((page, other, frag))
        return rel(page, other) + (f"#{frag}" if frag else "")

    def check_readmes(self):
        """Checks the links of each README.md outside docs/ that GitHub
        shows. A link to the Markdown file of a page of the site is an
        error: the link must be the URL of the page. A link to a URL of
        the site goes to check_site_links."""
        names = subprocess.run(["git", "ls-files", "--", "README.md", "*/README.md"], cwd=ROOT,
                               capture_output=True, text=True, check=True).stdout.split()
        bad = []
        for src in names:
            if src.startswith("docs/"):
                continue
            for token in self.md.parse((ROOT / src).read_text(encoding="utf-8")):
                for child in token.children or []:
                    if child.type != "link_open":
                        continue
                    href = child.attrGet("href")
                    if href.startswith(SITE):
                        self.site_links.append((src, *href[len(SITE):].partition("#")[::2]))
                        continue
                    if re.match(r"^[a-z][a-z0-9+.-]*:", href) or href.startswith(("#", "//")):
                        continue
                    path, _, frag = href.partition("#")
                    target = posixpath.normpath(posixpath.join(posixpath.dirname(src), path))
                    if target in PAGE_OF:
                        bad.append(f"{src}: {href} is a page of the site: link to {SITE}{PAGE_OF[target]}{'#' + frag if frag else ''}")
        if bad:
            raise SystemExit("README links to Markdown pages:\n" + "\n".join(bad))

    @staticmethod
    def theme(out):
        """Puts the color theme into each page with a head: a script that
        sets data-theme on <html> from localStorage before the first paint,
        and assets/theme.js, which adds the button of the header."""
        for path in out.rglob("*.html"):
            text = path.read_text(encoding="utf-8")
            if "</head>" not in text or "assets/theme.js" in text:
                continue
            up = os.path.relpath(out, path.parent).replace(os.sep, "/")
            root = "" if up == "." else up + "/"
            head = (THEME_HEAD + f'<script src="{root}assets/theme.js" defer></script>\n')
            path.write_text(text.replace("</head>", head + "</head>", 1), encoding="utf-8")

    def check_site_links(self, out):
        """Checks each link to a URL of the site against the output folder:
        a page with its anchor, or a file."""
        bad = []
        for src, path, frag in self.site_links:
            path = path.partition("?")[0]
            target = out / path
            if path == "" or path.endswith("/"):
                target = target / "index.html"
            if not target.is_file():
                bad.append(f"{src}: link to a missing page: {SITE}{path}")
            elif 'http-equiv="refresh"' in (text := target.read_text(encoding="utf-8", errors="replace")):
                bad.append(f"{src}: link to a redirect: {SITE}{path}")
            elif frag and f'id="{frag}"' not in text:
                bad.append(f"{src}: link to a missing anchor: {SITE}{path}#{frag}")
        if bad:
            raise SystemExit("links to the site:\n" + "\n".join(bad))

    @staticmethod
    def check_capabilities():
        """Checks that the table of capabilities in SECURITY.md has each
        name of `Capability` in src/caps.zig, and no other name."""
        zig = (ROOT / "src" / "caps.zig").read_text(encoding="utf-8")
        body = re.search(r"pub const Capability = enum\(u32\) \{(.*?)\n    pub fn", zig, re.S).group(1)
        names = set(re.findall(r"^    (\w+) = \d+,", body, re.M))
        text = (ROOT / "SECURITY.md").read_text(encoding="utf-8")
        table = re.search(r"^\| Capability \| What it adds \| Default \|\n((?:\|.*\n)+)", text, re.M)
        if table is None:
            raise SystemExit("SECURITY.md: no table with the header | Capability | What it adds | Default |")
        rows = set(re.findall(r"^\| `(\w+)` \|", table.group(1), re.M))
        if rows != names:
            raise SystemExit(f"SECURITY.md: the table of capabilities differs from Capability of src/caps.zig: "
                             f"missing {sorted(names - rows)}, extra {sorted(rows - names)}")

    @staticmethod
    def sitemap(out, pages):
        """sitemap.xml: the URL of each page."""
        urls = "".join(f"<url><loc>{html.escape(SITE + p)}</loc></url>\n" for p in pages)
        (out / "sitemap.xml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n'
                                         '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
                                         f"{urls}</urlset>\n", encoding="utf-8")

    @staticmethod
    def check_pages(out):
        """Checks each page of the output folder for search engines: a
        title, a meta description, one h1, a canonical link to its own
        URL, and a line in sitemap.xml. A redirect page has none of them
        and is not in the sitemap."""
        listed = set(re.findall(r"<loc>([^<]+)</loc>", (out / "sitemap.xml").read_text(encoding="utf-8")))
        bad, count = [], 0
        for path in sorted(out.rglob("index.html")):
            text = path.read_text(encoding="utf-8")
            folder = path.parent.relative_to(out).as_posix()
            url = SITE + ("" if folder == "." else folder + "/")
            if 'http-equiv="refresh"' in text:
                if url in listed:
                    bad.append(f"{url}: a redirect in the sitemap")
                continue
            count += 1
            title = re.search(r"<title>([^<]+)</title>", text)
            desc = re.search(r'<meta name="description" content="([^"]+)"', text)
            canon = re.search(r'<link rel="canonical" href="([^"]+)"', text)
            h1 = len(re.findall(r"<h1[ >]", text))
            for ok, what in ((title, "no title"), (desc, "no meta description"), (h1 == 1, f"{h1} h1 elements, not one"),
                             (canon and html.unescape(canon.group(1)) == url, "no canonical link to its URL"), (url in listed, "not in sitemap.xml")):
                if not ok:
                    bad.append(f"{url}: {what}")
        if bad:
            raise SystemExit("the pages for search engines:\n" + "\n".join(bad))
        return count

    def run(self, out):
        self.check_capabilities()
        self.check_readmes()
        ref_pages, ref_index = self.reference_pages()
        # The commands of the rail, and the pages of the reference in its
        # order: each command, then its subcommands.
        self.ref_tops = [(t, p) for p, t, _ in ref_pages if re.fullmatch(r"reference/[^/]+/", p)]
        self.ref_seq = [(p, t) for p, t, _ in ref_pages]
        self.ref_index_of = {p for p, _ in self.ref_seq}
        rendered = [(page, *self.render(src, page)) for src, page, _, _ in PAGES]
        rendered = [(p, t, b + ref_index if p == "reference/" else b) for p, t, b in rendered] + ref_pages
        for src, page, anchor in self.links:
            if anchor not in self.anchors.get(page, set()):
                raise SystemExit(f"{src}: link to a missing anchor: {page}#{anchor}")
        for name in WASM_FILES:
            if not (ROOT / "zig-out" / "lib" / name).exists():
                raise SystemExit(f"zig-out/lib/{name} is missing: run `zig build wasm wasm-threads wasm-shell wasm-host` first")
        for path, at in HTML_PAGES:
            self.check_html(path, at)
        if out.exists():
            shutil.rmtree(out)
        for page, title, body in rendered:
            folder = out / page
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "index.html").write_text(self.document(page, title, body), encoding="utf-8")
        shutil.copy(SITE_DIR / "index.html", out / "index.html")
        (out / "assets").mkdir()
        for name in ("site.css", "reference.css", "favicon.svg", "theme.js", "live.js", "shell.js", "helper.js", "compat.json", "social.png"):
            shutil.copy(SITE_DIR / name, out / "assets" / name)
        if (ROOT / "docs" / "images").is_dir():
            shutil.copytree(ROOT / "docs" / "images", out / "images")
        # The fonts of the book, under the OFL, for the live examples of
        # ztcl::typeset and ztcl::pdf and the @font-face of site.css.
        (out / "book" / "fonts").mkdir(parents=True)
        for f in (ROOT / "book" / "fonts").iterdir():
            if f.suffix in (".ttf", ".txt"):
                shutil.copy(f, out / "book" / "fonts" / f.name)
        # The IBM Plex fonts of site.css, with their license.
        shutil.copytree(SITE_DIR / "fonts", out / "assets" / "fonts")
        # The charts of bench/compare/chart.py.
        if (SITE_DIR / "bench").is_dir():
            shutil.copytree(SITE_DIR / "bench", out / "assets" / "bench")
        (out / "try").mkdir()
        shutil.copy(SITE_DIR / "try" / "index.html", out / "try" / "index.html")
        (out / "playground").mkdir()
        for name in [p.name for p in PLAYGROUND.iterdir()] + WEB_FILES + WASM_FILES:
            shutil.copy(self.playground_file(name), out / "playground" / name)
        for old, new in REDIRECTS.items():
            if not new.startswith("https:"):
                page, _, frag = new.partition("#")
                if page not in self.anchors or (frag and frag not in self.anchors[page]):
                    raise SystemExit(f"redirect {old}: link to a missing page or anchor: {new}")
                new = rel(old, page) + (f"#{frag}" if frag else "")
            (out / old).mkdir(parents=True, exist_ok=True)
            target = html.escape(new)
            (out / old / "index.html").write_text(
                f'<!doctype html><meta charset="utf-8"><title>Moved</title>'
                f'<meta http-equiv="refresh" content="0; url={target}">'
                f'<link rel="canonical" href="{target}"><a href="{target}">This page moved.</a>\n',
                encoding="utf-8")
        # learn/ was one long page. Its old anchors go to their lessons.
        table = {a: rel("learn/", p) for a, n in LEARN_ANCHORS.items() for _, p, _, _ in LESSONS if p.startswith(f"learn/{n}-")}
        first = rel("learn/", FIRST_LESSON)
        (out / "learn" / "index.html").write_text(
            f'<!doctype html><meta charset="utf-8"><title>Learn Tcl</title>'
            f'<link rel="canonical" href="{SITE}{FIRST_LESSON}">'
            f'<script>const t = {json.dumps(table)}; location.replace(t[location.hash.slice(1)] || "{first}");</script>'
            f'<meta http-equiv="refresh" content="0; url={first}"><a href="{first}">The course starts here.</a>\n',
            encoding="utf-8")
        self.agents(out)
        (out / "reference" / "api.json").write_text(self.api_json, encoding="utf-8")
        with (out / "llms-full.txt").open("a", encoding="utf-8") as f:
            for page, text in self.reference_md:
                f.write(f"\n\n<!-- {SITE}{page} -->\n\n{text}")
        (out / ".nojekyll").write_text("", encoding="utf-8")
        self.sitemap(out, [p for _, p in HTML_PAGES] + [p for p, _, _ in rendered])
        self.theme(out)
        self.pdf(out)
        checked = self.check_pages(out)
        self.check_site_links(out)
        print(f"wrote {len(rendered) + len(HTML_PAGES)} pages to {out}, and checked {checked} pages and sitemap.xml")


    def pdf(self, out):
        """All the pages of the menu as one book: ztcl.pdf, set by
        tools/site-pdf.tcl with ztcl::typeset on the runner of zig-out/bin."""
        sys.path.insert(0, str(ROOT / "tools"))
        from reference import runner
        listing = out / "pdf-pages.txt"
        listing.write_text("".join(f"{src}\n" for src, _, _, _ in PAGES), encoding="utf-8")
        r = subprocess.run([runner(), "--allow", "file,channels", "--tclsh", str(ROOT / "tools" / "site-pdf.tcl"),
                            str(ROOT), str(listing), str(out / "ztcl.pdf")], capture_output=True, text=True, timeout=600)
        listing.unlink()
        if r.returncode != 0:
            raise SystemExit(f"tools/site-pdf.tcl failed:\n{r.stdout}{r.stderr}")
        print(f"ztcl.pdf: {r.stdout.splitlines()[0] if r.stdout else ''}")


if __name__ == "__main__":
    Build().run(Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "zig-out" / "docs-site")
