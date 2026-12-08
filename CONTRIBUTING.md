# Contributing

Thanks for helping with this citizen science research on mental health. This
guide covers the environment (mise), the git hooks (lefthook), linting (rumdl)
and what happens when you open a pull request.

## Prerequisites

- git
- [mise](https://mise.jdx.dev/) — the version manager that installs everything
  else from this repository's `mise.toml`

## 1. Initialize the environment

```bash
mise trust     # accept this repository's mise.toml when prompted
mise install   # quarto 1.11.9 (conda-forge), rumdl 0.3.3, lefthook 2.2.2
mise x -- quarto --version   # should print 1.11.9
```

quarto is installed through mise's conda backend directly from conda-forge,
so no conda or mamba is needed. Everything is pinned in `mise.toml`; do not
install quarto, rumdl or lefthook globally for this project — CI uses the same
file.

## 2. Install the git hooks (lefthook)

```bash
mise run hooks   # runs `lefthook install`
```

Two hooks are configured in `lefthook.yml`:

- **pre-commit** — runs `mise run lint:md` on the staged `.md` and `.qmd`
  files; the job is skipped when no markdown is staged. Fix violations before
  committing, usually with `mise x -- rumdl fmt <file>`.
- **pre-push** — runs `mise run lint:md` over all repository markdown, so
  broken markdown cannot leave your machine.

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
reflowed to 80 columns, Quarto files start with YAML frontmatter, and `- - Cell`
rows are official Quarto list-table syntax.

## 4. Writing a manuscript

- One directory per paper: `manuscripts/<id>/article.qmd` is the entry point.
  Split sections into `blocks/_*.qmd` and include them from `article.qmd`.
- Cite with `@citekey`; keys live in the shared `manuscripts/references.bib`.
- Render locally before pushing:
  `mise run render manuscripts/<id>/article.qmd`.
- A manuscript directory may also contain an optional `supplementary.qmd`
  beside `article.qmd`. It is rendered by the same `mise run render` task,
  uploaded as the `<id>-supplementary-pdf` artifact and attached to releases
  next to the article PDF.

## 5. Submitting a manuscript

Three tasks cover the submission pipeline. Each takes a manuscript directory
relative to the repository root, for example `manuscripts/case-series-review`.

```bash
mise run figure manuscripts/<id>            # compile the graphical abstract
mise run check-submission manuscripts/<id>  # run the journal's pre-flight gate
mise run build-submission manuscripts/<id>  # write the submission tarball
```

Alongside `article.qmd`, a submission-ready manuscript carries
`graphical-abstract.tex`, `supplementary.qmd`, `cover-letter.tex` (or their
rendered PDFs), and an author-year `.bst` file.

**Figure** — `mise run figure` compiles `graphical-abstract.tex` with
lualatex into `manuscripts/<id>/build/graphical-abstract/` and copies the PDF
to `manuscripts/<id>/graphical-abstract.pdf`. The figure is exactly the
14 x 5.5 cm Elsevier accepts.

**Check** — `mise run check-submission` reads the rendered LaTeX and the
manuscript YAML and fails on any journal rule: an abstract above 250 words,
more than six keywords, fewer than three or more than five highlight bullets,
a bullet above 85 characters, a numbered bibliography style, a citation that
is not closed over the bibliography, or a missing competing-interest statement.
Fix the manuscript, not the gate.

**Submission** — `mise run build-submission` renders the manuscript, runs the
check gate, then flattens everything into a self-contained tarball with no
parent-directory paths: `article.tex`, `article.bib`, the class file, the
author-year `.bst`, `article.bbl`, `article.pdf`, `supplementary.pdf`,
`cover-letter.pdf`, `graphical-abstract.pdf`, `highlights.txt` and
`MANIFEST.md`. It writes `submissions/<id>.tar.gz`, extracts the archive into
an empty directory and compiles `article.tex` there under both pdflatex and
lualatex, so a broken bundle fails before submission. The `submissions/`
directory is untracked and git-ignored; the archive is a build product, never
committed.

## 6. What a pull request must pass

CI runs on every PR (`.github/workflows/ci.yml`):

**Lint** — `mise run lint:md` (rumdl over all repository markdown), using the
toolchain from `mise.toml`.

**Render** — every affected manuscript is rendered with
`mise run render manuscripts/<id>/article.qmd` (the task wraps `quarto render`),
as a matrix with
`fail-fast: false` so one broken paper does not hide another. Each rendered
`article.pdf` is uploaded as an artifact named `<id>-pdf`, kept for 7 days, so
a reviewer can download the PDF of a pull request without building it locally.
Affected manuscripts are derived from the changed files by
`src/shell/affected-manuscripts.sh`, following these rules:

- a change anywhere under `manuscripts/<id>/` (where `article.qmd` exists)
  renders that manuscript
- shared or toolchain changes — files directly under `manuscripts/` (such as
  `references.bib`), `mise.toml`, or files under `.github/workflows/` — render
  all manuscripts
- everything else (for example `src/` or `data/`) renders nothing

The selection logic itself is covered by
`sh src/shell/affected-manuscripts.test.sh`.

**TeX** — `mise run render` first runs the `setup:tinytex` task
(`src/shell/ensure-tex.sh`) so a PDF engine is always available. It uses an
existing TeX installation when `lualatex` is on `PATH`, or when Quarto already
manages a TinyTeX installation, and otherwise installs TinyTeX through Quarto.
CI caches `~/.TinyTeX` so the install happens at most once per lockfile change.
The TinyTeX version is not pinned. The behaviour is covered by
`sh src/shell/ensure-tex.test.sh`.

## Releases

Publish a release from the GitHub UI while on `main`
(`.github/workflows/release.yml` runs on `release: published`). Each build
first runs `mise run figure` and `mise run build-submission` (after rendering
`supplementary.qmd` when it exists), then attaches three assets per manuscript:

- `<id>.pdf` — the article PDF
- `<id>-supplementary.pdf` — the supplementary material PDF
- `<id>.tar.gz` — the self-contained submission tarball from `submissions/`

The tag decides which manuscripts are built and therefore which assets are
attached to the release you created:

- `v<major>.<minor>.<patch>` (for example `v1.2.3`) attaches the PDFs of every
  manuscript
- `<manuscript-id>-v<major>.<minor>.<patch>` (for example
  `case-series-review-v1.0.0`) attaches that manuscript only, and fails the run
  when `manuscripts/<id>/article.qmd` does not exist, so a typo cannot publish
  an empty release silently
- any other tag (`latest`, `v1.0`, `v1.0.0-rc1`) is ignored and the run ends
  without changes

PDFs are added to the release you created, so the release notes stay yours; the
workflow never creates a release. Tag matching is handled by
`src/shell/resolve-release-manuscripts.sh`, covered by
`sh src/shell/resolve-release-manuscripts.test.sh`.

## Commits

Use conventional prefixes (`feat:`, `fix:`, `chore:`, `docs:`, `ci:`), keep
subjects under 75 characters, and say what changed and why.
