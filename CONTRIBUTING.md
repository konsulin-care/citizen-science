# Contributing

Thanks for helping with this citizen science research on mental health. This
guide covers the environment (mise), the git hooks (lefthook), linting (rumdl),
structure validation (opendraft) and what happens when you open a pull request.

## Prerequisites

- git
- [mise](https://mise.jdx.dev/) — the version manager that installs everything
  else from this repository's `mise.toml`

## 1. Initialize the environment

```bash
mise trust     # accept this repository's mise.toml when prompted
mise install   # quarto 1.11.9 (conda-forge), opendraft 0.0.3 (npm, on its own Node 22), jq 1.8.2, rumdl 0.3.3, lefthook 2.2.2
mise x -- quarto --version     # should print 1.11.9
mise x -- opendraft --help     # prints the CLI commands
```

quarto is installed through mise's conda backend directly from conda-forge,
so no conda or mamba is needed. The OpenDraft CLI comes from npm with the `node`
tool option set, so mise installs a Node for the CLI alone and leaves `node` off
the project `PATH`: nothing else here runs JavaScript, and the manuscripts keep
rendering with quarto's own toolchain. `jq` reads the CLI's JSON report inside
`src/shell/validate.sh`. Everything is pinned in `mise.toml`; do not install
quarto, opendraft, jq, rumdl or lefthook globally for this project — CI uses the
same file.

## 2. Install the git hooks (lefthook)

```bash
mise run hooks   # runs `lefthook install`
```

Two hooks are configured in `lefthook.yml`:

- **pre-commit** — runs `mise run lint:md` on the staged `.md` and `.qmd`
  files; the job is skipped when no markdown is staged. Fix violations before
  committing, usually with `mise x -- rumdl fmt <file>`.
- **pre-push** — runs `mise run lint:md` over all repository markdown and
  `mise run validate` over the whole project, so broken markdown or a manuscript
  the OpenDraft protocol rejects cannot leave your machine.

Both hooks run through `mise run`, which loads the toolchain from `mise.toml`,
so they work regardless of your `PATH`.

## 3. Lint your writing

```bash
mise run lint:md        # lint all markdown and Quarto markdown (what the hooks and CI run)
mise run lint:md <path> # narrow the scope, e.g. manuscripts/case-series-review
mise x -- rumdl fmt manuscripts/  # auto-fix whitespace issues
```

`mise run lint` runs every `lint:*` task — `lint:md` today, with `lint:py` and
`lint:R` planned for other sources later.

Configuration lives in `.rumdl.toml`: `.qmd` files are linted with rumdl's
quarto flavor, while `MD013` (line length), `MD041` (first line heading) and
`MD069` (duplicate list marker) are disabled — manuscript prose is not
reflowed to 80 columns, Quarto files start with YAML frontmatter, and
`- - Cell` rows are official Quarto list-table syntax.

## 4. Validate the structure

The manuscripts follow the OpenDraft protocol: `opendraft.yml` pins a protocol
revision and registers the manuscripts, and every manuscript carries
`article.qmd`, `_frontmatter.yml`, `_author.yml` and `_abstract.yml` with its
sections split into `blocks/_*.qmd`. The CLI checks that structure, so a missing
block, a stray include or malformed metadata fails before a reviewer sees it.

```bash
mise run validate          # commit-level check (what the hook and CI run)
mise run validate:release  # publish-level check (what the release workflow runs)
```

`mise run validate` fails on what must be true before a commit: an unreadable
`opendraft.yml`, a missing required file, malformed YAML or metadata, a missing
title, an include without its block file, or a heading class the protocol does
not allow. It deliberately tolerates early-phase gaps: `authors: []` and an
empty abstract are warnings, so a paper can take its structure before its
metadata is complete. `mise run validate:release` is the publisher's view and
escalates the publish-level issues — no authors, an author without an
affiliation, a repository mismatch — to errors.

Two findings are knowingly tolerated today. `blocks/_declarations.qmd` and
`blocks/_author-contribution.qmd` carry the `.unnumbered` heading class, which
Quarto needs to leave the back matter unnumbered and the pinned protocol
rejects; `src/shell/validate.sh` suppresses exactly those two and prints
`[validate] N allowed findings suppressed`, so no other finding slips through.
Two consequences are worth knowing. While the class is tolerated the RDF stage
reports `RDF skipped`, so the compiled graph is not checked yet. And the
allowlist is temporary: delete it, together with the wrapper's filter, when
`mise run protocol:upgrade` moves to a protocol revision that accepts the class.

Authoring goes through the CLI as well:

```bash
mise run manuscript:add -- <id>                   # scaffold and register a new paper
mise run block:add -- "<Section title>" -m <id>   # new block, included in the assembly
mise run block:ls -m <id>                         # blocks in reading order
mise run block:normalize -m <id>                  # rewrite legacy includes, anchors and headings
mise run protocol:upgrade                         # re-pin opendraft.yml after bumping the CLI
```

Flags belong after `--`, which is what mise passes through to the task.
`manuscript:add` scaffolds `authors: []` and an empty abstract: validation
reports both as warnings, and `validate:release` turns the missing authors into
an error, so fill `_author.yml` and `_abstract.yml` before submitting.

A freshly scaffolded manuscript is a **draft**: it has structure but no
content. Record that in its own frontmatter metadata by adding one key to
`manuscripts/<id>/_frontmatter.yml`:

```yaml
draft: true
```

The marker only steers this repository's shell automation. It is inert for
Quarto, because no pdf template reads a `draft` variable, and inert for
`opendraft validate`, because unknown metadata keys are ignored. What it does
is keep the paper out of the render matrix (section 7), out of a
whole-repository release tag, and out of the release validation gate. Remove
the key the moment the paper is writable — that is, once it has authors, an
abstract, the journal metadata and a first citation — because every one of
those is what the submission pipeline needs to assemble an archive. The
journal metadata is a `_journal.yml` beside `article.qmd` that names the
journal and carries `cite-style: authoryear` plus the highlight bullets; a
scaffold has none of it, which is why its render cannot be assembled.

Two pins move together. `mise.toml` pins the CLI and `opendraft.yml` pins the
protocol revision the manuscripts are written against: Renovate bumps the CLI,
which bundles newer protocol revisions, and `mise run protocol:upgrade` is what
adopts one. An older pin stays valid against a newer CLI; a pin newer than the
installed CLI is an error telling you to upgrade the CLI.

## 5. Writing a manuscript

- One directory per paper: `manuscripts/<id>/article.qmd` is the entry point.
  Split sections into `blocks/_*.qmd` and include them from `article.qmd`.
- Cite with `@citekey`; keys live in the shared `manuscripts/references.bib`.
- A manuscript directory may also contain an optional `title-page.qmd`,
  `supplementary.qmd`, `graphical-abstract.tex` and `cover-letter.qmd` (or
  `cover-letter.md` / `cover-letter.tex`) beside `article.qmd`.

Render locally before pushing. Every render task takes the manuscript
directory, not the `.qmd` path, and the manuscript is identified by that
directory:

```bash
mise run render manuscripts/<id>              # all components, in fixed order
mise run render:article manuscripts/<id>      # article.qmd, mandatory
mise run render:titlepage manuscripts/<id>    # title-page.qmd when present
mise run render:supplementary manuscripts/<id> # supplementary.qmd when present
mise run render:graphic manuscripts/<id>      # graphical-abstract.tex with lualatex
mise run render:cover manuscripts/<id>        # cover letter when present
```

`mise run render` renders the components in the order graphic, titlepage,
article, supplementary, cover. The graphical abstract goes first because the
article embeds it: the manuscript's own frontmatter includes
`graphical-abstract.pdf` in the Elsevier journal block, so the article is only
renderable once that PDF exists. Rendering the article alone therefore
requires `mise run render:graphic` to have run first; without the PDF the
article component stops with one `[render] error` line instead of leaving
lualatex to discover the missing file. Rendering is sequential on purpose:
concurrent `quarto render` runs share the project cache and race. `article.qmd`
is mandatory and its absence is an error. An absent optional component is
skipped with one `[render] info: <name> is not found` line. Every rendered
component writes its full output to
`manuscripts/<id>/build/logs/<component>.log` and prints one
`[render] <component>` status line; the first failure stops the run and prints
that component's log tail.

The rendered article PDF lands at `manuscripts/<id>/article.pdf`, the separate
title page at `manuscripts/<id>/title-page.pdf`, a supplementary PDF at
`manuscripts/<id>/supplementary.pdf`, the graphical abstract at
`manuscripts/<id>/graphical-abstract.pdf` and the cover letter at
`manuscripts/<id>/cover-letter.pdf`. The graphical abstract is compiled at the
14 x 5.5 cm size Elsevier accepts. The title page is rendered from the shared
author metadata and is submitted as the Editorial Manager Title Page item
type; it never inherits the article's review model, so it always carries the
author names, affiliations and corresponding-author e-mail.

## 6. Submitting a manuscript

Three submission tasks cover the pipeline. Each takes a manuscript directory
relative to the repository root, for example `manuscripts/case-series-review`.

```bash
mise run submission manuscripts/<id>       # render, assemble, check and publish
mise run submission:check <archive>        # validate an existing archive
mise run submission:clean manuscripts/<id> # remove build/ logs and leftovers
```

**Submission** — `mise run submission` is the single entry point. It works
through these steps in order:

1. render every component through `render` in the dependency order graphic,
   titlepage, article, supplementary, cover, so the graphical abstract exists
   before the article that embeds it.
2. assemble the archive in a staging directory under
   `manuscripts/<id>/build/`, so the final move stays on one filesystem. A
   component is included only when its authored source exists, never because
   a stale rendered PDF is lying around. `title-page.pdf` is packaged as the
   Title Page item type whenever `title-page.qmd` exists.
3. check the staged archive with `submission:check`. The check reads the
   archive alone: the rendered article source carries the abstract, keywords
   and bibliography style, so a downloaded release archive can be validated
   with no manuscript directory at all.
4. publish the archive as `submissions/<id>.tar.gz` only after the check
   passes.

**Archive contents** — every member sits at the archive root: `article.tex`,
`article.pdf`, the LaTeX class file, the author-year `.bst`, the pruned
`references.bib` and, when their sources exist, the title page, supplementary,
cover letter and graphical abstract PDFs. The archive ships no compiled
`.bbl`. Editorial Manager refuses several LaTeX source files that share one
basename, so `article.tex`, `article.pdf` and `references.bib` keep distinct
stems, and the bibliography is built by the journal from the `.bib` plus the
bundled `.bst`. The assembler still runs BibTeX over the pruned `.bib` before
packaging, so a malformed bibliography fails here instead of at the journal,
and the `.bbl` it produces is discarded.

A trap on exit, interrupt and termination removes the staging directory, so a
failed run leaves no partial state. A failed check is reported with its log
tail and the full log is preserved at
`manuscripts/<id>/build/check-submission.log`; the previous archive in
`submissions/` is left untouched, so a failing run never overwrites a good
archive. The archive is a build product and `submissions/` is untracked and
git-ignored; never commit it.

**Check** — `mise run submission:check <archive>` validates an archive on its
own, with no manuscript directory. It enforces the journal rules: an abstract
above 250 words, more than six keywords, fewer than three or more than five
highlight bullets, a bullet above 85 characters, a numbered bibliography
style, a citation that is not closed over the bibliography, a missing
competing-interest statement, a MANIFEST.md that does not match the archive
exactly, and a member with a parent-directory path. It then extracts the
archive into an empty directory and compiles `article.tex` there under both
pdflatex and lualatex, so a broken bundle fails before submission. Fix the
manuscript, not the gate.

**Clean** — `mise run submission:clean manuscripts/<id>` removes the
manuscript's `build/` directory, including render logs and staging leftovers.

### Manuscript ignore file

`manuscripts/.gitignore` blacklists by default: its first rule is `*`, and
only explicit patterns are whitelisted (`!*qmd`, `!*md`, `!*bib`, `!*yml`,
`!*ignore`, `!*/` and specific files such as `!graphical-abstract.tex`).
Because of that blacklist-by-default rule, a new authored file under
`manuscripts/` needs a whitelist entry, or it will be absent from every
checkout even though it exists on your machine. Add the narrowest pattern that
covers the file.

Generated render output must stay ignored after widening the whitelist:
`article.tex`, `supplementary.tex`, `title-page.tex`, `*.pdf`, `*.cls` and
`*.bst` are listed explicitly after the whitelist patterns, so they remain
untracked.

## 7. What a pull request must pass

CI runs on every PR (`.github/workflows/ci.yml`):

**Lint** — `mise run lint:md` (rumdl over all repository markdown), using the
toolchain from `mise.toml`.

**Validate** — `mise run validate` in a job of its own, so a structure failure
and a markdown failure report as different checks. It needs no TeX engine and
no cache, which is why it is separate from the render matrix.

**Submission** — every affected manuscript runs
`mise run submission manuscripts/<id>` (render, assemble, check and publish),
as a matrix with `fail-fast: false` so one broken paper does not hide another.
Each rendered `article.pdf` is uploaded as an artifact named `<id>-pdf` and
the tarball as `<id>-tarball`, kept for 7 days, so a reviewer can download the
PDF or the submission bundle of a pull request without building it locally.
Affected manuscripts are derived from the changed files by
`src/shell/affected-manuscripts.sh`, following these rules:

- a change anywhere under `manuscripts/<id>/` (where `article.qmd` exists and
  the manuscript is not a draft) renders that manuscript
- shared or toolchain changes — files directly under `manuscripts/` (such as
  `references.bib`), `mise.toml`, or files under `.github/workflows/` — render
  all manuscripts that are not drafts
- a change under a draft manuscript renders nothing, and the draft stays out of
  every render-all selection
- everything else (for example `src/` or `data/`) renders nothing

The draft marker is read by `src/shell/draft.sh`, and the selection is
covered by `sh src/shell/affected-manuscripts.test.sh`.

**TeX** — the render tasks first run the `setup:tinytex` task
(`src/shell/ensure-tex.sh`) so a PDF engine and the LaTeX packages the
manuscripts load are always available. It accepts an existing TeX installation
when `lualatex` is on `PATH`, accepts a TinyTeX installation under a known root
(`~/.TinyTeX`, `~/Library/TinyTeX` or Quarto's data directory) and only
otherwise installs TinyTeX through Quarto, verifying afterwards that the
install really produced an engine. Quarto installs TinyTeX *off* `PATH` on
purpose, so the scripts that compile TeX directly — `render.sh` for the
graphical abstract, `check-submission.sh` for the both-engine check — add its
`bin/<arch>` directory to `PATH` themselves through `src/shell/tex-path.sh`
when no engine is already on `PATH`. The check reads the engine binary rather
than `quarto list tools`, so it reports only what a compile would actually find.

Quarto installs TinyTeX as `scheme-infraonly` plus a curated package list, so a
fresh tree carries the engine but not every package the manuscripts need: a
cold install cannot compile the graphical abstract, because `standalone.cls`
requires `luatex85` under LuaTeX and the bundle leaves it out. The packages
this repository needs beyond a bare TinyTeX are therefore declared in
`src/tex/tex-packages.txt`, one `<tlmgr package> <file>` pair per line, and
`src/shell/ensure-tex.sh` probes that list with `kpsewhich`, installs whatever
is missing with the tree's own `tlmgr`, and otherwise fails with one line that
names the package and the command to run. A manuscript that needs a package the
bundle lacks means adding a line there. CI caches `~/.TinyTeX` as an
optimisation, not as a source of `PATH` or of packages: the cache key covers
`mise.toml` and `src/tex/tex-packages.txt`, and a warm cache that predates a
newly declared package is still repaired by the setup step. The TinyTeX version
is not pinned: `quarto install` has no version flag, and `mise.toml` has no TeX
tool to pin. The behaviour is covered by `sh src/shell/ensure-tex.test.sh`,
`sh src/shell/tex-path.test.sh`, `sh src/shell/render.test.sh` and
`sh src/shell/check-submission.test.sh`.

## Releases

Publish a release from the GitHub UI while on `main`
(`.github/workflows/release.yml` runs on `release: published`). Each build first
runs `mise run validate:release` — the same wrapper CI uses at commit level,
escalated so publish-level metadata gaps stop a release. A draft manuscript is
exempt from that escalation: its `no authors` and `missing abstract` findings
are reported as suppressed draft findings instead of failing the run, because a
scaffold cannot help carrying them. Structural findings still fail, inside a
draft exactly as anywhere else. Each build then runs
`mise run submission manuscripts/<id>`, which renders every component,
checks the archive and writes `submissions/<id>.tar.gz`, then attaches three
assets per manuscript:

- `<id>.pdf` — the article PDF
- `<id>-supplementary.pdf` — the supplementary material PDF
- `<id>.tar.gz` — the self-contained submission archive from `submissions/`

The tag decides which manuscripts are built and therefore which assets are
attached to the release you created:

- `v<major>.<minor>.<patch>` (for example `v1.2.3`) attaches the PDFs of every
  manuscript that is not a draft
- `<manuscript-id>-v<major>.<minor>.<patch>` (for example
  `case-series-review-v1.0.0`) attaches that manuscript only, and fails the run
  when `manuscripts/<id>/article.qmd` does not exist, so a typo cannot publish
  an empty release silently
- `<manuscript-id>-v<major>.<minor>.<patch>` naming a draft fails the run the
  same way, so a tag can never publish a scaffold silently
- any other tag (`latest`, `v1.0`, `v1.0.0-rc1`) is ignored and the run ends
  without changes

PDFs are added to the release you created, so the release notes stay yours; the
workflow never creates a release. Tag matching is handled by
`src/shell/resolve-release-manuscripts.sh`, covered by
`sh src/shell/resolve-release-manuscripts.test.sh`.

## Commits

Use conventional prefixes (`feat:`, `fix:`, `chore:`, `docs:`, `ci:`), keep
subjects under 75 characters, and say what changed and why.
