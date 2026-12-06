# ztcl::markdown and Flight Manual

This is the design of two parts for issue #1198:

- `ztcl::markdown` is a Markdown reader in Zig, as a module of ztcl. It reads CommonMark with the tables, the task lists, the strike text, and the autolinks of GFM. It gives HTML, or a stream of events with source positions.
- Flight Manual is the docs site generator. It is a ztcl project in its own repository, `beetlebugorg/flight-manual`, under the MIT license. It uses `ztcl::markdown`, and it builds the sites of ztcl, ztk, and Hangar Floor in place of their generators of today. In a later stage, the same source also gives a PDF book (section 5.5).

No code starts before the owner approves this page. Section 9 lists the decisions that are still open.

## 1. The state of today

Each site has its own generator:

| Site | Generator | Markdown reader |
|---|---|---|
| ztcl | `tools/build-docs.py`, 1,006 lines of Python | markdown-it-py 3.0.0, with the tables and the strike text |
| ztk | `tools/build-docs.py`, 1,255 lines of Python | markdown-it-py |
| Hangar Floor | `tools/build-site.tcl` | `lib/markdown.tcl`, a reader in Tcl of 7,240 bytes |

Since 2026-12-06 Flight Manual builds the ztcl site (`tools/docs/site.tcl`, flight-manual#19), and `tools/build-docs.py` of ztcl is gone.

The two Python generators have the same core: a list of pages with their group in the menu, a check of each link and each anchor, a sitemap, `llms.txt` and `llms-full.txt`, and a check of each page (a title, a meta description, one h1, a canonical link). Each one also has parts of its own site: the live blocks and the shell of ztcl, the reference pages of `tools/refdoc.tcl`, and the web demos of ztk.

ztk-outliner reads its Markdown with code of its own in Tcl. Its graph of test has 42 MB of Markdown in 10,730 pages, and a query on the whole graph parses each file.

## 2. The reader

### 2.1 The syntax

The reader follows the CommonMark spec and the GFM spec. The version of each spec goes into the source at stage 1. The version of today is 0.31.2 for CommonMark; I did not check the latest version of the GFM spec for this page. The GFM extensions are the tables, the task lists, the strike text, and the extended autolinks. Each one is an option, so a program can read plain CommonMark.

Raw HTML is an option too. With `-html escape`, the default, the reader gives raw HTML as text. With `-html keep`, it gives raw HTML as it is. The ztcl site builds today with raw HTML off.

### 2.2 Two passes and the events

The reader has the two passes of the spec:

1. The block pass reads the lines. A stack of open containers (block quotes, lists, list items) decides what each line continues or closes. The pass gives the leaf blocks (paragraphs, headings, code blocks, HTML blocks, table rows) with the byte range of their text, and the link reference definitions.
2. The inline pass reads the text of each leaf block. It finds the code spans, the emphasis with a stack of delimiters, the links and images with a stack of brackets, the autolinks, the entities, and the escapes.

The output of both passes is one flat array of events:

| Event | Fields |
|---|---|
| `enter` | the kind, the attributes of the kind (the level of a heading, the info of a fence, the URL and the title of a link, the alignment of a column), and the byte range in the source |
| `exit` | the kind |
| `text` | a slice of the text |
| `break` | soft or hard |

The kinds are the node types of the spec plus the GFM kinds: `document`, `quote`, `list`, `item`, `paragraph`, `heading`, `code`, `html`, `rule`, `table`, `row`, `cell`, `emphasis`, `strong`, `strike`, `codespan`, `link`, `image`, `task`.

Each `text` is a slice of the source, or of a static table in the binary: an entity such as `&amp;` gives the bytes `&` from the table of entities, and an escape such as `\*` gives the byte `*` of the source. So the reader copies no text of the source. Two things are new strings in the arena: the normalized label of a link reference definition (the spec folds its case and collapses its spaces), and the URL of a link after the percent encoding of the spec.

HTML comes from the events with no tree. A program that wants a tree builds it from the events in one pass, and `ztcl::markdown tree` (section 3) does that.

### 2.3 Memory

One read uses one arena from the counting allocator of the interpreter, so it counts in the memory limit. An event is a struct of a fixed size: a tag, two `u32` offsets, and an index into a side array for the attributes. The events of a read are one array in the arena. The stack of containers and the stacks of the inline pass have a fixed bound from the nesting limit (section 2.6). At the end of a read, the arena goes in one free.

For a string of the script, the source is the bytes of the Tcl value, and the events point into it. The command keeps a reference to the value until the events are gone, so no copy of the source is needed.

### 2.4 The scan with vectors

The cost of both passes is in the scan of plain bytes. The block pass looks for the end of each line. The inline pass looks for the next byte of a set: `` \ ` * _ [ ] ! < & `` and the end of a line, plus `~` and `|` with GFM, plus `:` and `w` for the extended autolinks. The scan loads 64 bytes as an `@Vector(64, u8)`, compares them with each byte of the set, and makes one bit mask, as `src/json/index.zig` does for JSON. The wasm build uses the build with SIMD128 or the scalar loop, as the JSON index does. A test compares the vector scan with the scalar scan on random input.

### 2.5 A new read of the changed blocks

An editor such as ztk-outliner changes a few bytes and needs the events again. A document handle (section 3) keeps the source, the events, and the start of each top-level block. An edit gives the byte range that changed and the new text. The reader then:

1. Finds the first top-level block that the edit touches, and starts one block before it. A paragraph can become a setext heading by the line under it, and a lazy line can join the paragraph above it.
2. Reads from the start of that block with the block pass, with the state of the containers at that point.
3. Stops at the first start of a block that is also the start of a block in the old read, shifted by the change of length, with the same state of the containers. An open fence that now has no end reads to the end of the document, as the spec says.
4. Reads the inlines of the new leaf blocks only.

A change of a link reference definition changes the links of each block that uses its label. The handle keeps, for each label, the blocks that use it, and reads their inlines again.

The result of an edit is the range of the old top-level blocks and the events that replace them. The tests prove that a new read of the changed blocks gives the same events as a full read, after random edits of random documents.

### 2.6 The limits

- **Compute**: the reader spends one compute unit for each 256 bytes of source in each pass, and one for each step of the work of the stacks of delimiters and brackets. The known inputs of quadratic time (long runs of `*`, nested `[`, many backticks of different lengths) stay linear with the bounds of the spec's reference algorithm: the lower bound of the openers for each kind of delimiter, and the limit of a bracket that has failed.
- **Memory**: the arena of a read counts in the memory limit of the interpreter. A read past the limit gives the error of the limit.
- **Nesting**: the depth of the containers and the depth of the inlines stop at the nesting limit of the interpreter. Past it, the reader gives the error `ZTCL MARKDOWN NESTING`, as each other limit of ztcl gives an error.

A script must not crash the host, so the fuzz tests (section 6) run in a Debug build with each safety check.

## 3. The Tcl commands

`ztcl::markdown` is pure compute. It needs no capability, so it is in the default interpreter, in the library default, and in the wasm build. Its output depends only on its input.

```tcl
ztcl::markdown html TEXT ?OPTION VALUE ...?        -> HTML
ztcl::markdown events TEXT ?OPTION VALUE ...?      -> a list of events
ztcl::markdown tree TEXT ?OPTION VALUE ...?        -> a nested list
ztcl::markdown open TEXT ?OPTION VALUE ...?        -> md1
md1 edit START END NEWTEXT                         -> {FIRST LAST COUNT}: the old blocks and the count of new blocks
md1 events ?FIRST LAST?                            -> the events of the blocks FIRST to LAST
md1 html ?FIRST LAST?
md1 source
md1 close
```

The options of each command:

| Option | Value |
|---|---|
| `-gfm` | `1` (the default) for the GFM extensions, or a list of them: `table`, `tasklist`, `strike`, `autolink` |
| `-html` | `escape` (the default) or `keep` |
| `-positions` | `bytes` (the default) or `lines`: line and column in place of byte offsets |
| `-ids` | `1` gives each heading an `id` from its text, as the slug of the sites of today |

`html` also has hooks for a generator, so it needs no second pass in Tcl:

| Option | What runs |
|---|---|
| `-fence CMD` | CMD with the info string and the text of each fenced block. A result other than the empty string replaces the HTML of the block. |
| `-link CMD` | CMD with the URL of each link and image. The result is the URL to write. |
| `-heading CMD` | CMD with the level, the text, and the id of each heading. The result replaces the id. |

A hook runs in the interpreter with its own compute units. An error in a hook stops the read and gives that error.

An event in Tcl is a list: `enter heading 0 12 {level 2}`, `text 2 12`, `exit heading`. A `text` has its range in the source and, for an entity or an escape, its bytes as a fifth word. The tree is the same data as nested lists: `{heading {level 2} 0 12 {{text 2 12}}}`.

The page of the module is `docs/modules/markdown.md`, with a row in `docs/modules/README.md`, and each command and subcommand has its entry in `docs/reference/`.

## 4. The benchmark

A reader of the comparison is a program of the benchmark only. No build of ztcl or Flight Manual links one. The benchmark script installs each one in a folder of its own, outside the tree, and the docs say how.

| Reader | Language | Form |
|---|---|---|
| cmark | C | the reference implementation of CommonMark, a tree |
| cmark-gfm | C | cmark with the GFM extensions |
| md4c | C | a parser with callbacks and no tree |
| pulldown-cmark | Rust | a stream of events |
| markdown-it | JavaScript | tokens |
| markdown-it-py | Python | tokens; the reader of the ztcl and ztk sites of today |

The files:

- the CommonMark spec, 20 times in one file, as the benchmark of cmark uses it;
- all Markdown files of `docs/` of ztcl, in one file;
- the 42 MB graph of ztk-outliner, made by its `tools/gen-graph.tcl`, file by file;
- the pathological inputs of section 2.6, at 10 KB, 100 KB, and 1 MB, to show linear time.

The measures are the time of HTML out of a file in memory (best of 10 runs), the peak resident memory, and the count of allocations where the reader gives a way to count them. Each reader gets its own fastest setting. The goal is a better time and less memory than each reader of the table, on each file. The page of the results goes in `docs/dev/` with the machine and the version of each reader. A result where ztcl is slower opens an issue with its profile.

## 5. Flight Manual

### 5.1 What it does

Flight Manual builds a static site from a folder of Markdown files and a site file. It gives the structure of a site:

- the pages, the menu in groups, the pager of the previous and the next page, and the table of contents of a page;
- the check of each link to a page, an anchor, or a file of the output, with an error for a missing target;
- the check of each page: a title, a meta description, one h1, a canonical link to its own URL, and a line in the sitemap;
- `sitemap.xml`, `llms.txt`, and `llms-full.txt`;
- a search index and a search box that works with no server;
- the accessibility rules (section 5.4).

The parts of one site go into plugins of that site: the live blocks and the shell of ztcl, the reference pages of `refdoc.tcl`, the playground of ztk, and the status page of Hangar Floor. A plugin is a Tcl file in the repository of the site. It adds a hook for fences, a hook for links, more pages, or more files of the output.

The command:

```sh
flight-manual build ?-site FILE? OUT
flight-manual check OUT
flight-manual serve OUT ?-port N?
```

`build` reads `site.fm` at the top of the repository unless `-site` names another file. The site file has the form of `ztcl.project`: one key and its value on each line.

```
format   1
title    ztcl
url      https://beetlebug.org/ztcl/
style    docs/site
pages    docs/pages.fm
plugins  {tools/site-live.tcl tools/site-reference.tcl}
allow    {file channels exec}
```

`allow` gives the capabilities of the plugins. A plugin runs in a child interpreter with only these capabilities. The `ztcl` program of ztcl that `refdoc.tcl` needs is an `exec` that the site file shows. The core of Flight Manual needs `file` and `channels` for the folders of the site and the output.

### 5.2 The themes

Each site controls its own look. A style gives the look of the site and of its PDF (section 5.5). Its part for the site is the theme: a folder with

- the style sheets, the fonts, the pictures, and the scripts of the page;
- the templates that it changes: `page.html`, `landing.html`, `nav.html`, `footer.html`. A template that the theme does not have comes from the default theme of Flight Manual.

A template is HTML with slots such as `{{title}}`, `{{nav}}`, `{{toc}}`, `{{content}}`, and `{{pager}}`. A slot has no logic. A theme that needs logic adds a plugin. The sites of ztcl, ztk, and Hangar Floor move their style of today into a theme each, so their pages do not change.

What a theme can change:

- each color, font, size, space, and border, in the light theme and the dark theme;
- the markup around the slots: the header, the footer, the classes, the order of the parts of the page;
- the scripts of the page, such as the switch of the color theme;
- the landing page, which can be a page of its own HTML.

What a theme cannot change. The build or the check fails for each one:

- The page has `lang`, a `<title>`, the meta description, and the canonical link. Flight Manual writes them outside the templates.
- `page.html` has a `<main>` with the slot `{{content}}` in it, a `<nav>` with a name, and a link to skip to the main part as the first link of the page. The build checks the template.
- The headings of the content come from the Markdown in their order, with one h1. An image with no alt text is an error of the build. An image that is only decoration has an empty alt, written as `![](pic.png "")` in the Markdown.
- Each text has a contrast of 4.5 to 1 or more, and each control and its focus ring 3 to 1 or more, in the light theme and the dark theme. The check of section 5.4 measures the built pages, so a theme that breaks a color fails the check.
- Each link and button has a name, and the focus ring of each one is visible.
- The tables of the Markdown have their head cells as `<th scope="col">`.

The sites can become more consistent with each other. That is permitted, and it is no goal of the first steps.

### 5.3 The move of each site and its proof

Each site moves in a PR of its own repository, in this order: ztcl, ztk, Hangar Floor. The proof of each move is an empty diff of each file of the output, between the old generator and Flight Manual, on the same commit.

The ztcl and ztk sites use markdown-it-py today. Where markdown-it-py and the spec give different HTML, the diff is not empty. The output of the spec is the rule. Each such case goes into the PR of the move with the example, as a list of the pages that change, and the owner can keep the old output for a case. The diff of Hangar Floor compares with `tools/build-site.tcl`, and the same rule applies to the differences from `lib/markdown.tcl`.

The CI of each site gets Flight Manual from its release, by a version in the site file. The old generator goes out in the PR after the move.

### 5.4 The accessibility rules (#1197)

The generator comes first, and the work of #1197 then goes into Flight Manual, so each site gets it. Flight Manual gets `flight-manual check OUT`, which opens each page in a headless Chromium in the light theme and the dark theme, and checks:

- the contrast of each text and control (WCAG 2.2 AA), as `tests/site.tcl` of ztcl does for the head of a table;
- the name of each link, button, and form field;
- the landmarks, the skip link, and the order of the headings;
- the visible focus of each control by Tab.

The CI of each site runs `check` after `build`. A fault that needs a change of a brand color goes to the owner and is no change of the check.

### 5.5 The PDF output

One source gives both outputs: the site and the PDF. `flight-manual pdf ?-site FILE? ?-pages LIST? OUT.pdf` makes one PDF of all pages of the site, or of the pages or the group of the menu that `-pages` names. No outside program makes the PDF. It comes from these modules:

| Module | Where | What the PDF uses |
|---|---|---|
| `ztcl::markdown` | ztcl, new | the events of each page |
| `ztcl::typeset` | ztcl, `src/typeset/` | the line breaker of Knuth and Plass, the hyphenation, the font metrics, the pages with orphan and widow control, the running heads and the folios, the cross references, and the index |
| `ztcl::pdf` | ztcl, `src/typeset/pdf.zig` | the fonts as subsets, the text, the images, the links to URLs and to places, the outline (the bookmarks), and the page labels |
| the flex solver | ztk, `src/flex_solve.zig` | the layout of the boxes of a page: tables, asides, the title page, and the code blocks with a number column |

A book has a title page, a table of contents with page numbers, running heads, page numbers, links that work inside the PDF, bookmarks from the headings, and code blocks that break across pages.

These are the gaps in the modules of today. Each one is an issue of its own before the stage of the PDF:

1. **The reader of the typesetter.** `ztcl::typeset markdown` and `book` have their own reader (`src/typeset/md.zig`) with a subset of Markdown: no tables, no task lists, no strike text, and no images in the text. The typesetter gets a path from the events of `ztcl::markdown`. Its additions (`{#id}`, `{^term}`, `[](#id)`, the asides, the `run` blocks) become extensions of `ztcl::markdown` or a plugin of the book. `book/build.tcl` of ztcl must give the same PDF after the change.
2. **The flex solver is in ztk.** It imports only `std`, so it moves to ztcl as a file of its own, and ztk uses it from there. The typesetter then lays out boxes with it.
3. **Tables.** No module lays out a table on a page today. Each row of a table is a row of flex items, with the column widths from the widest cell and a line break of the text in each cell. A table that does not fit on one page repeats its head on the next page.
4. **The table of contents with page numbers.** The contents need the page of each heading, and the pages depend on the length of the contents. The typesetter sets the book one time to get the pages, then sets it again with the contents. It sets it a third time when the count of pages of the contents changed.
5. **Code blocks across pages.** The typesetter breaks a code block between its lines today. A line of code wider than the text is only a message (`code_wide`). The PDF needs a break of such a line, with a mark at the break.
6. **The fonts.** `ztcl::pdf` reads TrueType fonts. The ztcl site has Inter as TTF files, and IBM Plex Mono, its font of code, as WOFF2 files. The PDF needs the TTF file of each font in the theme, or a reader of WOFF2 in ztcl. WOFF2 needs Brotli, and ztcl has no Brotli decoder.
7. **The images.** `ztcl::pdf` places PNG and JPEG images. The ztcl site also has SVG images, such as its favicon and the charts of `docs/site/bench/`. SVG needs a path in `ztcl::pdf` from the shapes of an SVG file. Until then, the build gives an error for such an image in a PDF, and the theme can give a PNG file for it.
8. **The colors of code.** The PDF needs the tokens of each code block with the colors of the theme, through `ztcl::pdf text -color`.
9. **Tagged PDF.** `ztcl::pdf` writes no structure tree. A tagged PDF (PDF/UA) needs the structure tree, the marked content of each text, the alt text of each image, the language of the document, and the order of reading. The owner decided on 2026-12-02 that the PDF is tagged and fully accessible (PDF/UA).

#### The PDF styles

The PDF has styles, as the site has themes. A style is a folder with a file `pdf.fm` and the TTF files of its fonts. `pdf.fm` has the page size, the margins, the fonts, the sizes, and the colors of the text, the links, the headings, the asides, and the code, plus the form of the title page, the running heads, and the contents. These map to the `-style` and `-fonts` of the typesetter.

Flight Manual has these built-in styles, each selected by its name:

| Name | Proposed look |
|---|---|
| `1950s` | a flight manual of the 1950s: a typewriter face for the text, numbered paragraphs (1.2.3), a ruled running head with the section number and the revision, notes and warnings in ruled boxes, and figures with their numbers |
| `modern` | a sans face, wide margins, color in the headings and the links, and code in tinted boxes |
| `ztcl` | the look of the ztcl site: its fonts and colors |
| `ztk` | the look of the ztk site |
| `hangar-floor` | the look of the Hangar Floor site |

The faces of each built-in style are fonts with a license that permits their embedding, and their credit goes into the docs. One key of the site file, `style`, selects the look of the site and the look of the PDF: the name of a built-in style, or the folder of a style of the project. A style folder has the theme of the site (section 5.2) and the file `pdf.fm`. So each built-in style has a theme of the site too, also `1950s` and `modern`. With no `style`, the site has the built-in style with the name of the site when there is one, such as `ztcl`, and `modern` otherwise.

Each style keeps the rules of the tagged PDF, and a style cannot turn them off: the structure tree, the alt text of each image, the language, the order of reading, and a contrast of 4.5 to 1 or more of each text on its background. The check of each PDF in CI (stage 12) runs for each built-in style, so a style that breaks a rule fails the check.

## 6. The tests

- **Our examples**: a file of examples of our own in the repository, in Markdown and the HTML that we expect, for each block and inline of the syntax, each GFM extension, and each case of the limits. `zig build test` runs them with no network.
- **The spec**: `tools/test/markdown-spec.tcl` fetches the CommonMark spec and the GFM spec at a pinned version, checks the SHA-256 hash of each file, and runs each example with the HTML normalized as the test script of the spec does. CI runs it in a job of its own, and a developer runs it by hand. The files go into a cache folder outside the tree. Section 9 has the decision.
- **The events**: for each example, the events give the same HTML as `html`, each `enter` has its `exit`, and each range is inside the source and in order.
- **Fuzz**: `zig build fuzz-markdown` with the fuzzer of `std.testing`. The invariants: no crash and no leak, the events are balanced, the time is linear, and a new read after a random edit gives the events of a full read.
- **Limits**: tests of the compute limit, the memory limit, and the nesting limit, each with its error.
- **The PDF**: the hash of the PDF of each example, with the compression off, is the same on each platform. A test reads the PDF back and checks the outline, the page labels, the links, and the page of each entry of the contents.
- **Flight Manual**: each example of its docs builds in CI, and a test compares the output with a file of the expected output. The empty diff of each site of section 5.3 is a test of the CI of that site.

## 7. The repository of Flight Manual

The repository has the files of the owner's list, on the model of ztcl and of Hangar Floor:

| File | What it has |
|---|---|
| `README.md` | what it is, a short example, install, and links to the docs |
| `LICENSE` | MIT (already in the repository) |
| `CHANGELOG.md` | the changes of each release |
| `CONTRIBUTING.md` | how to build, test, and send a PR |
| `SECURITY.md` | how to report a fault, and the capabilities of the tool and of a plugin |
| `PROCESS.md` | the work model and the gate, as in ztcl |
| `AGENTS.md` | the commands and the rules for an agent |
| `WRITING.md` | the rules of the text, the same as ztcl |
| `DISCUSSIONS.md` | how an agent asks in a discussion |
| `ztcl.project` | `kind tool`, `main main.tcl`, its files, and its capabilities |
| `main.tcl` | the command line |
| `lib/` | the generator: pages, menu, templates, checks, search, plugins |
| `themes/default/` | the default theme |
| `tests/` | the tests that `ztcl test` runs, and the output files of the examples |
| `examples/` | small sites: one page, a theme, a plugin |
| `docs/` | the user guide and the reference |
| `tools/` | the release and the contrast check in Chromium |
| `.github/ISSUE_TEMPLATE/config.yml` | issues for the owner, and a link to the discussions |
| `.github/DISCUSSION_TEMPLATE/` | `bug.yml`, `idea.yml`, `question.yml` |
| `.github/actions/setup-ztcl/` | the step that installs ztcl, as in Hangar Floor |
| `.github/workflows/ci.yml` | the tests and the build of the examples |
| `.github/workflows/docs.yml` | the site of Flight Manual, built by Flight Manual |
| `.github/workflows/release.yml` | the built program of `ztcl build` for each platform |
| `.gitignore` | the output folders |

### 7.1 The docs

The site of Flight Manual is built by Flight Manual, with its default theme.

- **User guide**: Install; A first site in five minutes; The site file; Pages and the menu; Themes; Plugins; The checks; Deploy to GitHub Pages; Move from another generator.
- **Reference**: each command and option of `flight-manual`, each key of the site file, each slot of the templates, and each hook of a plugin.
- **Examples**: each site of `examples/`, with its output. The CI builds each one and compares it with the files of `tests/`.

## 8. The stages

Each stage is one PR or a few, with its tests.

1. The block pass and the inline pass in Zig, with HTML out, our examples, and the script that fetches and runs the spec tests of CommonMark and GFM.
2. The events with positions, the commands `html`, `events`, and `tree`, the limits, the fuzz tests, and the docs of the module.
3. The benchmark of section 4 and the vector scan, with the page of results.
4. The document handle and the new read of the changed blocks.
5. The repository files of Flight Manual, its core, and its docs. The ztcl site moves with an empty diff.
6. The ztk site and the Hangar Floor site move.
7. The accessibility rules of #1197 in Flight Manual.
8. The gaps 1 and 2 of section 5.5: the typesetter reads the events of `ztcl::markdown`, and the flex solver moves to ztcl. The book of ztcl gives the same PDF.
9. The gaps 3, 4, and 5: tables, the contents with page numbers, and code across pages.
10. `flight-manual pdf` and the styles `modern` and `1950s`, each with its theme of the site, for the docs of Flight Manual first.
11. The gaps 6, 7, and 8: fonts, images, and the colors of code, each when a site needs it.
12. Tagged PDF (PDF/UA) in `ztcl::pdf` and the typesetter, with a check of each PDF in CI.
13. The styles `ztcl`, `ztk`, and `hangar-floor`, and the PDF of each of those sites.

ztk-outliner can use `ztcl::markdown` after stage 4, in an issue of its own.

Flight Manual needs a release of ztcl with `ztcl::markdown`. Stage 5 starts with a ztcl from the main branch in CI, and pins the release when there is one.

## 9. Decisions

The owner decided on 2026-12-02:

- The PDF is tagged and fully accessible (PDF/UA), and Flight Manual has the built-in PDF styles of section 5.5.
- The examples of the CommonMark spec and of the GFM spec are not in the repository. The CommonMark spec is under CC BY-SA 4.0 (the LICENSE file of the spec repository), and rule 7 gets no exception. A script fetches the spec files for the tests, in CI and on request of a developer. It pins a version of each spec and checks the SHA-256 hash of each file. The repository has examples of our own for each part of the syntax, so `zig build test` stays offline and still tests the reader. A page in `docs/references/` credits each spec and names its license. The reader follows the rules of the spec in code of its own and copies no text of the spec.
- Past the nesting limit, the reader gives the error `ZTCL MARKDOWN NESTING` (section 2.6).
- The site file has the key and value lines of `ztcl.project` (section 5.1).
- A template has slots with no logic. A theme that needs logic adds a plugin (section 5.2).
- One key, `style`, selects the look of the site and of the PDF. Each built-in style, also `1950s` and `modern`, has a theme of the site. The default is the style with the name of the site, and `modern` otherwise (section 5.5).
- Where markdown-it-py and the spec differ, the output of the spec is the rule, and the owner can keep the old output for a case in the PR of the move (section 5.3).
