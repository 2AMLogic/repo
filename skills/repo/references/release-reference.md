# `/repo:release` Reference

Deep reference for per-project release policy seams, version-source declarations, and multi-source/ecosystem apply details used by `commands/repo/release.md`.

## Extension points — per-project release policy

Projects customize `/repo:release` without forking it via **one** repo-root file: **`.repo/release-policy.md`**. Advisory reminders ("bump the protocol version when the API changes") stay in `CLAUDE.md`; `.repo/release-policy.md` holds procedural steps bound to named phase boundaries (**seams**) and optional `## version-source` data.

### Phase 0 policy validation

```bash
POLICY_FILE=".repo/release-policy.md"
KNOWN_SEAMS="pre-flight pre-changelog-style pre-apply pre-push post-push pre-github-release post-summary"
AUGMENT_ONLY="post-push post-summary"
if [ ! -f "$POLICY_FILE" ]; then
  echo "(no $POLICY_FILE — running with built-in phases only)"
else
  echo "Project release policy: $POLICY_FILE"
  grep -E '^##[[:space:]]+seam:[[:space:]]*' "$POLICY_FILE" | while IFS= read -r header; do
    name="$(printf '%s' "$header" | sed -E 's/^##[[:space:]]+seam:[[:space:]]*//; s/[[:space:]]*\(replace\)[[:space:]]*$//; s/[[:space:]]+$//')"
    mode="augment"; printf '%s' "$header" | grep -Eq '\(replace\)[[:space:]]*$' && mode="replace"
    case " $KNOWN_SEAMS " in
      *" $name "*) case " $AUGMENT_ONLY " in
        *" $name "*) [ "$mode" = replace ] && echo "  WARNING: seam '$name' is augment-only — '(replace)' ignored" || echo "  bound: $name (augment)" ;;
        *) echo "  bound: $name ($mode)" ;;
      esac ;;
      *) echo "  WARNING: unknown seam '$name' — will NOT run" ;;
    esac
  done
fi

VS_READ="" ; VS_BUMP=""
if [ -f "$POLICY_FILE" ] && grep -Eq '^##[[:space:]]+version-source[[:space:]]*$' "$POLICY_FILE"; then
  VS_BODY="$(awk '/^##[[:space:]]+version-source[[:space:]]*$/{f=1;next} /^##[[:space:]]/{f=0} f' "$POLICY_FILE")"
  VS_READ="$(printf '%s\n' "$VS_BODY" | sed -nE 's/^-[[:space:]]*read:[[:space:]]*`(.*)`[[:space:]]*$/\1/p' | head -1)"
  VS_BUMP="$(printf '%s\n' "$VS_BODY" | sed -nE 's/^-[[:space:]]*bump:[[:space:]]*`(.*)`[[:space:]]*$/\1/p' | head -1)"
  if [ -n "$VS_READ" ] && [ -n "$VS_BUMP" ]; then echo "version-source declared (VERSION_TOOL='declared-policy')"
  else echo "  WARNING: '## version-source' incomplete/unparsed — expected '- read: \`…\`' and '- bump: \`…\`'"; fi
fi
```

### Seam format & semantics

Each seam is an H2 heading `## seam: <name>` (optionally suffixed `(replace)`). Non-seam prose is ignored.

- **Augment (default):** policy steps run *in addition to* the phase's built-in action at that boundary.
- **`(replace)`:** policy steps stand in for the phase's default action (ignored with a warning on augment-only seams `post-push` and `post-summary`).

| Seam | Fires | Augment (default) | `(replace)` |
|---|---|---|---|
| `pre-flight` | start of Phase 1 | run policy steps, then built-in pre-flight checks | policy steps become the pre-flight gate; skip built-in checks |
| `pre-changelog-style` | before Phase 4 drafts | run policy steps (e.g. house style), then default draft + `## Unreleased` fold | policy steps produce the entry (and own folding `## Unreleased`) |
| `pre-apply` | before Phase 5 applies | run policy steps (e.g. extra manifests), then bump + commit + tag | policy steps perform bump/commit/tag; skip default apply dispatch |
| `pre-push` | before Phase 6 `git push` | run policy steps (final gate), then push | policy steps perform the push; skip default `git push` |
| `post-push` | after push succeeds | run policy steps | **augment-only** (`(replace)` ignored with warning) |
| `pre-github-release` | before `gh release create` | run policy steps (e.g. wait for publish workflows), then create Release | policy steps create/skip Release; skip default `gh release create` |
| `post-summary` | after Phase 7 summary | run policy steps (e.g. deploy docs/notify) | **augment-only** (`(replace)` ignored with warning) |

```markdown
# Release policy — my-project

## seam: pre-github-release

Hold the GitHub Release until publish workflows finish (`gh run watch <run-id>`).
On Antigravity CLI (10s synchronous `run_command` ceiling), launch `gh run watch` with `NotificationTimeoutSeconds` and wait for reactive background task wakeup instead of `sleep` polling.

## seam: post-summary

Deploy the docs site: `gh workflow run deploy-site.yml`.

## seam: pre-push (replace)

`git -c user.name="release-bot" push --atomic origin "$(git symbolic-ref --short HEAD)" "refs/tags/v$NEW"`
```

A `pre-push (replace)` policy performs the whole push, since the default one is skipped: keep the branch and the tag in one `--atomic` push.

### Unknown seams & `/loom:release` migration

Phase 0 validates every `## seam: <name>` against the known set and warns before Phase 1 proceeds if any name is unrecognized or `(replace)` is placed on `post-push`/`post-summary`.

All five seams from Loom's removed `/loom:release` carry over with identical names (`pre-changelog-style`, `pre-push`, `post-push`, `pre-github-release`, `post-summary`); `/repo:release` adds `pre-flight` and `pre-apply`.

### Declaring a version source (`## version-source`)

For versions in arbitrary source constants (e.g., Swift `AppVersion.current`, `CFBundle*`, module `__version__`) that Phase 2 heuristics cannot find:

```markdown
## version-source

- read: `sed -n 's/.*AppVersion\.current = "\(.*\)".*/\1/p' Sources/App/Version.swift`
- bump: `sed -i '' "s/AppVersion\.current = \".*\"/AppVersion\.current = \"${1}\"/" Sources/App/Version.swift`
```

- **Data, not a seam:** no `(replace)` suffix or augment/replace mode.
- **Precedence:** outranks every Phase 2 heuristic (including `scripts/version.sh`, warning if both exist).
- **Asymmetry guard:** Phase 0 warns if only one of `read:` or `bump:` is present.
- **Post-verify:** Phase 5 runs `sh -c "$VS_BUMP" _ "$NEW"` and immediately asserts `sh -c "$VS_READ"` equals `"$NEW"` before committing or tagging.
- **First manual release:** on `[m]` manual, offer to append `## version-source` to `.repo/release-policy.md` once the operator confirms both commands.

## Phase 2 & Phase 5 implementation notes

### Phase 2 version-tool detection

```bash
VERSION_TOOL="" ; WHY=""
if [ -n "$VS_READ" ] && [ -n "$VS_BUMP" ]; then VERSION_TOOL="declared-policy"; WHY=".repo/release-policy.md"
elif [ -x ./scripts/version.sh ]; then VERSION_TOOL="version.sh"; WHY="./scripts/version.sh"
elif command -v cargo-release >/dev/null 2>&1 && [ -f Cargo.toml ]; then VERSION_TOOL="cargo-release"; WHY="cargo-release"
elif command -v cargo-set-version >/dev/null 2>&1 && [ -f Cargo.toml ]; then VERSION_TOOL="cargo-set-version"; WHY="cargo-edit"
elif [ -f Cargo.toml ] && grep -q '^\[workspace\.package\]' Cargo.toml; then VERSION_TOOL="cargo-workspace"; WHY="Cargo workspace"
elif command -v bumpversion >/dev/null 2>&1 && { [ -f .bumpversion.cfg ] || [ -f setup.cfg ]; }; then VERSION_TOOL="bumpversion"; WHY="bumpversion"
elif command -v bump2version >/dev/null 2>&1 && [ -f .bumpversion.cfg ]; then VERSION_TOOL="bump2version"; WHY="bump2version"
elif command -v poetry >/dev/null 2>&1 && [ -f pyproject.toml ] && grep -q '\[tool.poetry\]' pyproject.toml; then VERSION_TOOL="poetry"; WHY="poetry"
elif [ -f pyproject.toml ] && grep -qE '^\[project\]' pyproject.toml && \
     awk '/^\[project\]/{f=1;next} /^\[/{f=0} f' pyproject.toml | grep -qE '^version[[:space:]]*='; then VERSION_TOOL="pyproject"; WHY="PEP 621"
elif command -v npm >/dev/null 2>&1 && [ -f package.json ] && grep -q '"version"' package.json; then VERSION_TOOL="npm"; WHY="npm"
elif [ -f VERSION ]; then VERSION_TOOL="version-file"; WHY="VERSION file"; fi
echo "${VERSION_TOOL:-<none>} — ${WHY:-no tool detected}"
```

### Cross-source reconciliation (`VERSION` vs `package.json`) & drift gate

- If Phase 2 selects `npm` and a root `VERSION` file also exists, compare `package.json`'s `version` against `VERSION`. If they agree, keep `npm`; if they disagree, stop and confirm with the operator using the latest git tag as the tie-breaker.
- Within-tool drift (`./scripts/version.sh check`, `bumpversion --dry-run --allow-dirty`) runs before reading the version. `uv.lock` is a derived cache refreshed by Phase 5, not an independent source. `declared-policy` names one source so the drift gate is a no-op.

### `pyproject` PEP 621 apply branch

1. Line-anchored scoping (`(?:(?!^\[)[^\n]*\n)*?`) avoids stopping early on list keys (`classifiers`, `dependencies`, `keywords`) inside `[project]`.
2. Zero substitutions exit with `ERROR: no [project].version found in pyproject.toml`.
3. Quote character (`"` or `'`) is captured and preserved.
4. `uv.lock` is regenerated via `if [ -f uv.lock ] && command -v uv >/dev/null 2>&1; then uv lock; fi` (propagating real `uv lock` errors rather than masking with `|| :`) and staged alongside `pyproject.toml` and `CHANGELOG.md`.

### `npm` apply branch

Phase 5 step 1 edits the tracked `CHANGELOG.md` before the bump, and `npm version` in its default, self-committing mode refuses any dirty tree: it exits 1 with `Git working directory not clean.`, the manifest keeps the old version and no tag is created. The `npm` arm therefore calls `npm_release <level>`, which makes the release commit itself:

1. The function records the Git blob ID of the approved `CHANGELOG.md`. Then `npm version <level> --no-git-tag-version` rewrites `package.json`, plus `package-lock.json` and `npm-shrinkwrap.json` when they exist. In this mode npm does not check the tree, commit or tag. If npm exits non-zero, the function stops before its own staging, commit and tag steps. npm may already have written the new version, and files staged by lifecycle scripts remain in the index. Check `git status` before retrying.
2. The version is read back from `package.json` and must equal `$NEW`, the version the operator confirmed in Phase 3. On a mismatch the function stops with the bumped files uncommitted and no tag.
3. The function stages `CHANGELOG.md` and compares its index entry with the approved blob ID. If a lifecycle script rewrites or removes the notes, the release stops before committing or tagging. Review the changelog and index before retrying. On a match, the function stages `package.json` and each tracked lockfile. A lockfile that `.gitignore` excludes is still rewritten on disk and stays out of the commit.
4. The function records the staged tree and reads the version from its `package.json`. It must equal `$NEW`, even if npm wrote the expected version to disk. Each tracked npm lockfile in the same tree must also carry `$NEW` at the top level and in `packages[""]` when present. A missing, unreadable or stale manifest or tracked lockfile stops the release before committing.
5. The function makes one commit (`chore: release v$NEW`) and compares the changelog, manifest and npm lockfile paths in that commit with the recorded tree. If a commit hook restaged a release file, the command lists the changed paths and stops before tagging or pushing. The local commit remains available for inspection. When the files match, it creates the annotated tag `v$NEW` on the verified commit ID. Phase 6 pushes the branch and tag after confirmation.

npm's lifecycle scripts still run during step 1. Files that a `version` script stages (`npm run build && git add -A dist`) are in the index, so they join the release commit. `postversion` runs when `npm version` returns, which is before the release commit and tag exist; with a self-committing `npm version` it ran after them. A project that pushed or published from `postversion` should do that from a `post-push` seam instead, after Phase 6 has pushed with the operator's confirmation. Git makes the commit and the tag, so npm's own settings for them (`sign-git-commit`, `sign-git-tag`, `tag-version-prefix`, `message`) do not apply; git's `commit.gpgSign` and `tag.gpgSign` do. `commands/repo/tests/test-release-npm-commit.sh` runs the published arm against real npm in scratch projects.

### Phase 4 `## Unreleased` coherence check

Before producing the final draft, read captured `## Unreleased` bullets and git-log-derived items together as one release document and flag any **contradictory/superseded** or **near-duplicate** pairs by quoting both verbatim side by side. Report-and-confirm only; stay silent when clean.

### Phase 5 merged-work coverage notes

Matches `FILTER='^(feat|fix|security)(\(|:)'` so `docs: update WORK_LOG` or `build(deps): …` commits stay off the list. Confirm each `UNLOGGED:` item (PR cited under its closed issue `#N` rather than PR `#N`, or non-note-worthy internal refactor) one at a time.

### Phase 6 tag push & retry

- Phase 6 publishes the release branch and the tag in **one atomic push**: `git push --atomic origin "$(git symbolic-ref --short HEAD)" "refs/tags/v$NEW"`. Either ref is updated or neither is. The explicit tag refspec carries lightweight and annotated tags alike, so there is no `--follow-tags` (annotated tags only) and no `ls-remote` probe followed by a second push: run as two pushes, a rejected branch push (`! [rejected] main -> main (fetch first)`) did not stop the tag from landing on a commit the release branch never accepted, and the block still exited 0.
- A refused ref leaves the remote unchanged — a diverged branch keeps the tag unpublished, a tag that already exists on the remote keeps the branch unpublished — and the block exits non-zero, so the Release is never created for a push that did not land. Resolve the rejection and re-run the push.
- `--atomic` needs the remote's `atomic` capability (GitHub advertises it). A remote without it fails the push outright rather than falling back to two pushes. `commands/repo/tests/test-release-push-atomic.sh` runs the published block against a local bare remote.
- `extract_release_notes` uses portable `awk` (not GNU `sed \?` which fails on BSD/macOS) into `NOTES_FILE`, guards `[ ! -s "$NOTES_FILE" ]`, and passes `--notes-file "$NOTES_FILE"` to both initial and retry `gh release create` calls.
- On Antigravity CLI (10s synchronous `run_command` ceiling), use `NotificationTimeoutSeconds` for long CI/publish workflow waits (`gh run watch`) and rely on reactive background task wakeup rather than multi-turn `sleep` polling.
