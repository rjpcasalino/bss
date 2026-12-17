# bss — boring static site generator

A boring (and simple) static site generator written in Perl with a little help from `rsync`, Template Toolkit, and a built-in local dev server with live reload and in-browser editing.

## Getting Started

`bss` reads `manifest.ini` in the current working directory:

```ini
[build]
src=src
dest=_site
templates_dir=templates
collections=posts
exclude=*.md,*.markdown,templates,junk
encoding=UTF-8
# Set to 1 to allow [% PERL %] blocks in templates (disabled by default)
evaluate perl=0

[server]
port=9000
```

### Front Matter & Markdown

Pages begin (as in Jekyll) with a YAML front matter block:

```markdown
---
title: Nine Stories
layout: default
author: J.D. Salinger
---

A Perfect Day for Bananafish wherein Seymour ends his own life.
```

### Templates & Partials

Template files use [Template Toolkit](http://www.template-toolkit.org/index.html) and can use any of these extensions: `.tmpl`, `.template`, `.html`, `.tt`, `.tt2`.

You can include partials from your `templates_dir`:

```tt
[% footer = 'partials/footer.tt' %]
[% INCLUDE $footer %]
```

## Usage

```bash
# Build the site into `dest`
bss build

# Build, watch `src` for changes, and start the local dev server
BSS_DOCROOT=/path/to/your/_site bss build --server
```

- `BSS_DOCROOT` defaults to `_site` if unset.
- The dev server defaults to port `9000` (configurable via `[server] port` in `manifest.ini`) and includes live hot-reload, an in-browser source/template editor, and a **New Post** modal (`/__bss/new`). Use it for local development only.
- Short flags: `-s` (`--server`), `-v` (`--verbose`), `-h` (`--help`).

## Building with Nix

```bash
# Build locally (produces ./result/bin/bss)
nix build

# Or install into your Nix profile
nix profile install
```

*(If flakes aren't enabled globally in your `nix.conf`, add `--extra-experimental-features 'nix-command flakes'`.)*

## Examples & Tests

- Starter sites live in `examples/` (`blog`, `minimal`, `photoblog`, `portfolio`, `resume`, `wiki`).
- Run the test suite:
  ```bash
  prove -l t/
  ```

## Known Issues

- Collection discovery only picks up `.md`/`.markdown` files.
- If `templates_dir` is placed inside `src`, post-build `.html` cleanup may delete template `.html` files.
- `rsync` failure logs a warning rather than aborting the build.
- Because `bss` renders `.html` files in-place inside `src` before `rsync`ing to `dest` and cleaning up, interrupting a build mid-run can leave generated `.html` files in `src`.

See [CODE_REVIEW.md](CODE_REVIEW.md) for historical code review notes.
