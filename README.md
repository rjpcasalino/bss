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

For each directory listed in `collections` (e.g. `collections=posts`), templates receive:
- `collection_items.<name>` — items sorted newest-first with front matter metadata (`title`, `url`, `file`, `date`, `year`, `month`, `month_short`, `day`, `author`, `description`), falling back to a cleaned filename title if `title` is omitted in front matter:
  ```tt
  [% FOREACH post = collection_items.posts %]
    <p>[% post.month_short %] [% post.year %] <a href="[% post.url %]">[% post.title %]</a></p>
  [% END %]
  ```
- `collection_titles.<name>.<file>` — lookup map from `.html` filename to front matter `title`.
- `collections.<name>` — flat list of `.html` filenames (kept for backwards compatibility).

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

See [CODE_REVIEW.md](CODE_REVIEW.md) for historical code review notes.
