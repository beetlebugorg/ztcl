# Accessibility of the docs site

The docs site must be easy and pleasant to use for each reader:

- a blind reader with a screen reader,
- a reader who uses only the keyboard,
- a reader at a zoom of 200 to 400 percent,
- a reader who asks for less motion, for forced colors, or for more contrast.

A pass of an automatic check is not the goal. The goal is a site that these readers like to use. The checks below keep each defect that we found from coming back.

The site of ztk has the same promises and the same check (`tools/site-a11y.tcl` of ztk). Flight Manual makes the shared parts: the page template, the search panel, and the site kit.

## What we promise

### Structure

- Each page has `<html lang="en">` and a title that names the page.
- Each page has one `<main>`, one banner (`<header>`), and one contentinfo (`<footer>`). When a page has more than one `<nav>`, each one has a name.
- The first stop of the tab order is the link "Skip to the content". It goes to `<main>`.
- Each page has one `h1`. The first heading of `<main>` is the `h1`, and no heading skips a level.

### Names

- Each control has a name. A name tells what the control does, not only its kind.
- No name of a control, a region, or a group occurs more than 3 times in a page. A link counts only when its name goes to more than 3 different targets. A link of the menu of the site does not count: its group gives its purpose.
- No link has a text such as "here" or "more".
- No name gets its capitals from CSS. A screen reader can read the text of `text-transform: uppercase` letter by letter. The site uses `font-variant-caps: all-small-caps` for that look: the text stays as it is written.
- Each image has an `alt`. A picture that only decorates has `alt=""`.

### Keyboard

- Each element in the tab order has an interactive role. A block that scrolls is the one exception: it is a region or a log with a name, so a keyboard reader can scroll it.
- Each element in the tab order shows a focus ring. The ring is an outline or a border, so it shows in the forced colors of Windows. A ring of `box-shadow` only does not show there.
- The shell works with the keyboard only. Tab completes a word in the shell. Escape and then Tab move the focus out of the shell.

### Code blocks

- A page has one switch of the programming language: the menu "Programming language" in the top bar. A block of code has no tab list of its own (beetlebugorg/ztk#2333).
- Each example shows only the block of the language that the reader chose. The blocks of the other languages are `hidden`, so they are not in the accessibility tree.
- Each group of blocks has a name from the heading of its example, such as "Examples: string, in Go". The name is never only the name of a language.
- When an example has no block in the chosen language, the Tcl block shows with a note that says so.
- A block of code that scrolls is in the tab order, with `role="region"` and a name. A block that fits is not in the tab order.

### Live output

- The shell writes the output of each command to a polite live region, so a screen reader reads it after the command.
- The output of the playground is a `role="log"` with a name.

### Zoom, motion, and color

- At 320 CSS pixels (a zoom of 400 percent on a window of 1280 pixels), no page needs a horizontal scroll. A block of code or a table can scroll inside its own box.
- With `prefers-reduced-motion: reduce`, no animation runs without end or longer than 1 second, and the page does not scroll with smooth motion.
- Each text has a contrast of 4.5 to 1 with its background, or 3 to 1 for large text, in the light and the dark theme.
- With `prefers-contrast: more`, the faint text gets the color of the second text, the lines get the strong color, and each link in the text has an underline (`docs/site/site.css`).

## How we test it

### The automatic check

`tools/site-a11y.tcl` loads each page of the built site in a headless Chromium through `ztcl::cdp`. It checks each promise above that a program can check, and prints one line for each class of defect, with the count of pages and the first page.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/docs/site.tcl site
zig-out/bin/ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-a11y.tcl site chromium
```

Give the paths of pages after the browser to check only those pages. Give a URL in the place of the folder to check the pages of a site on a server, such as the published site:

```sh
zig-out/bin/ztcl --allow file,channels,socket,package,clock,event,exec --tclsh tools/site-a11y.tcl https://beetlebug.org/ztcl/ chromium / reference/string/ playground/
```

`./dev check run site-a11y` runs the check on the site of `./dev check run site`. CI runs it on each page, in shards.

Each class of defect has a name in the output:

| Name | The defect |
|---|---|
| `contrast` | A text with too little contrast. |
| `name` | A control with no name. |
| `lang`, `alt` | No language on the page, or an image with no `alt`. |
| `heading` | Not one `h1`, a `<main>` that does not start with the `h1`, or a heading that skips a level. |
| `reflow` | A page that needs a horizontal scroll at 320 CSS pixels. |
| `tabstop` | An element in the tab order with no interactive role, or a block that scrolls with no name. |
| `focus` | No focus ring, or a ring that does not show in forced colors. |
| `dupname` | A name that occurs more than 3 times in a page. |
| `tablist` | A tab list in a block of code. |
| `codename` | A group of code blocks with no name, or with only the name of a language. |
| `caps` | A name that gets its capitals from CSS. |
| `skip` | A first stop of the tab order that is not a link to `<main>`. |
| `landmark` | Not one `<main>`, no banner or contentinfo, or a `<nav>` with no name. |
| `role` | A menu with no items, or a tab list with no tabs. |
| `linktext` | A link with a text such as "here". |
| `motion` | An animation that does not stop with `prefers-reduced-motion`, or smooth scroll. |

A new defect that a person finds becomes a new class in this check, with a row in this table.

### The checks by hand

Some promises need a person. Before a large change to the layout, the shell, or the playground, do these steps:

1. Use the site with the keyboard only: the home page, a page of the reference, a lesson of Learn, the playground, the search, and the menu "Programming language".
2. Use the same pages with a screen reader: Orca on Linux, NVDA on Windows, or VoiceOver on macOS. Listen to the landmarks, the headings, the names of the code blocks, and the output of the shell.
3. Set the zoom of the browser to 400 percent and read a page of the reference.
4. Turn on the forced colors (High Contrast on Windows, or the emulation of Chromium) and look at the focus rings.
