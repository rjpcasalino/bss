# Code Review Notes

A frank review of the codebase by Claude Opus (historical notes from the initial audit):

## Bugs Fixed
- `lookup_file` in `Web.pm` was missing its final `return` statement — the function would always return `undef`.
- MIME types for GIF and JPEG were `text/gif` and `text/jpeg` instead of `image/gif` and `image/jpeg`.
- Path traversal regex used `\\.` (literal backslash + any char) instead of `\.\.` (two literal dots).
- YAML front matter was being stripped line-by-line in `write_html`, which never actually matched the multi-line block; now stripped properly before markdown conversion.
- `undef $/` permanently clobbered the global input record separator; now `local $/`.
- `next` was used inside `find()` callbacks (which are subs, not loops); changed to `return`.
- Operator precedence bug: `do_build() if ... or die` — the `or` binds more loosely than `and`, causing `die` to always execute on non-build commands.
- `mkdir DEST` was immediately followed by `rm -rf DEST` — the mkdir was pointless, and the rm deleted user content; removed the `rm`.
- HTML typo `<.p>` in redirect response.
- `.git_ignore` renamed to `.gitignore` so Git actually reads it.
- Template directory pruning used `$_ =~ /$config{TT_DIR}/` which compared a basename against an absolute path — never matched; fixed to use `abs_path($File::Find::name)`.
- `no warnings "uninitialized"` removed — proper `//` defaults added for `$yaml->{title}`, `$yaml->{layout}`, and `$config{COLLECTIONS}`.
- Image extension regex had operator precedence bug (`\.png|\.jpg|...` — only last alternative was anchored); fixed to `\.(png|jpe?g|gif|svg)$`.
- `\&build(%config)` in wanted callback — unnecessary reference operator removed.
- `$config{COLLECTIONS} = \%collections` was inside the `for` loop; moved outside.

## Performance Improvements
- Template lookup in `write_html` previously ran `find()` over the template directory for every markdown file processed. Replaced with a one-time pre-scan that builds a `%template_map` hash, reducing build time from O(n×m) to O(n+m) where `n` = files and `m` = templates.
- MIME type hash in `Web.pm` moved from per-request allocation to package-level declaration.

## Security Notes
- `EVAL_PERL` in Template Toolkit config allows arbitrary Perl execution — documented the risk with an inline comment. Disabled by default (`// 0`).
- `rsync` exit status is now checked and warned on failure.

## Remaining Observations
- *(Resolved)* Automated tests have since been added in `t/` (`t/build_pipeline.t`, `t/web_server.t`, `t/web_url_mapping.t`).
- The `find()` + `rsync` build pipeline is still fragile: files are converted in-place in `SRC`, rsync'd to `DEST`, and then the generated `.html` files are deleted from `SRC`. If the process is interrupted mid-build, `SRC` can be left dirty.
