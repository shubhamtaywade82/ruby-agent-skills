# Stack Pack Manifest Schema (v1)

**Status**: implemented (RFC 0001, Phase 1); `api_version: 1` is provisional until the kit-side SDK contract freezes (RFC 0001 open question Q1).
**Consumed by**: `agentic-sdlc-kit` through its Stack Pack SDK adapter (kit-side, trusted, versioned).
**Validated by**: `scripts/audit_stack_pack_manifest.rb` (wired into `bin/validate`) and `test/stack_pack_manifest_system_test.rb`.
**Design**: `docs/rfc/0001-agentic-rails-pack.md`.

---

## 1. What this manifest is

`stack-pack/manifest.yml` is the repository's second consumption surface (Surface B). It is a
declarative data file that the kit resolves through its proposed six-method interface:

| SDK method (proposal) | Resolves from this manifest |
|---|---|
| `detect()` | `detection.markers` (+ `bin/runtime-profile` evidence in the consumer project) |
| `contributeProfile()` | `language`, `runtimes`, `profile.conventions`, `profile.defaults` |
| `resolveCommands()` | `commands` (id, exec, purpose, runs-in) |
| `getRules()` | `rules` (`AGENTS.md`, `router/ROUTING.md`) plus per-skill contracts via `skills.manifest` |
| `getSkills()` | `skills.manifest` -> `skill-manifest.yml` (v3; single source of truth) and `skills.mcp` |
| `getVerificationChecks()` | `verification` (checks, `system_tests`, `evaluation_cases`) |

The Agent Skills surface (Surface A: `SKILL.md` files, `bin/install`, `npx skills`, the MCP
server, `bin/skill-pack-verify`) is unchanged by this file. The two surfaces meet in exactly
one place: `skills.manifest` names `skill-manifest.yml`, so skill content is never duplicated
between them.

## 2. Trust and security model

1. **The manifest is data.** It is parsed with `YAML.safe_load` (no permitted classes, no
   aliases). Unknown keys are rejected by the pack-side audit, not ignored; drift is loud.
2. **The kit executes only its own adapter.** Nothing in this repository is executed by the
   kit. The manifest carries no `eval`, no script URLs, no code fields. Any key outside the
   sets below fails `scripts/audit_stack_pack_manifest.rb`.
3. **Pack commands run in the consumer's project, at the user's direction** (`runs_in:
   consumer-project`), under the same fail-closed discipline the pack applies to
   `mcp/permissions.yml` preflight.
4. **Integrity** rides the existing release line: `vX.Y.Z` tags + `SHA256SUMS` checksummed
   archives (`distribution`); the kit's `packs.lock` pins tag + SHA as a kit-owned artifact.
5. **Priority model**: pack recommendations rank 4 — below mandatory safety constraints (1),
   developer decisions (2), and the consuming repo's verified conventions (3), above bare
   agent suggestions (5). A pack never overrides a repo's own verified convention.

## 3. Field reference

### Top level

| Key | Type | Value (this pack) | Meaning |
|---|---|---|---|
| `api_version` | integer | `1` | Stack-pack manifest schema version; provisional until Q1 |
| `kind` | string | `technology-pack` | Pack type (of the ecosystem's three pack types) |
| `id` | string | `agentic-rails-pack` | Stable identifier, decoupled from the repository name |
| `display` | string | `Agentic Rails Pack` | Human-facing name |
| `language` | string | `ruby` | Primary language |
| `runtimes` | map | `ruby: ">= 3.2"`, `rails: ">= 7.0"` | VersionConstraint-consumable ranges |
| `detection` | map | `markers` list | Input to `detect()` |
| `profile` | map | `conventions`, `defaults` | Input to `contributeProfile()` |
| `commands` | list | `verify-change`, `runtime-profile` | Input to `resolveCommands()` |
| `rules` | list | `AGENTS.md`, `router/ROUTING.md` | Input to `getRules()` |
| `skills` | map | `manifest`, `mcp` | Input to `getSkills()` |
| `verification` | map | `checks`, `system_tests`, `evaluation_cases` | Input to `getVerificationChecks()` |
| `compatibility` | map | `sdk` (name, version) | Adapter contract negotiated by the kit |
| `distribution` | map | `git`, `release_tag_format`, `checksums` | Where the pack is published |

### `detection.markers`

Each marker is `{path: <relative path>, contains: <optional substring>}` — evidence the kit
looks for in the *consumer's* project: `Gemfile` containing `rails`, `config/application.rb`
containing `class Application < Rails::Application`, and `bin/rails`. Paths must be relative;
the audit rejects absolute paths and `..` segments.

### `commands`

Each entry is `{id, exec, purpose, runs_in}`. `exec` must resolve to a real file in this
repository; `runs_in` must be `consumer-project` (the pack ships no code that the kit runs on
its own behalf).

### `verification`

- `checks`: list of `{id, exec, strict?}` — `verify-change` (`strict: true`, for CI) and
  `skill-pack-verify` (installed-pack integrity).
- `system_tests`: `test/` — the dedicated system/contract suite `bin/validate` executes.
- `evaluation_cases`: `evals/` — the deterministic evaluation corpus.

## 4. Validation

```bash
ruby scripts/audit_stack_pack_manifest.rb             # pack-side schema audit
ruby -I test test/stack_pack_manifest_system_test.rb  # contract test
bin/validate                                          # runs both, plus the full suite
```

The audit enforces: closed key sets at every level (unknown keys are errors), required keys
present, type/shape of every field, `exec`/`rules`/`skills.manifest`/`skills.mcp.server`/
`verification.checks[].exec` resolve to real files in this repository, `skills.mcp.tools`
mirrors the MCP server's tool surface, and the distribution discipline (`git` home,
`vX.Y.Z` tags, `SHA256SUMS`).

## 5. Versioning policy

- `api_version` bumps only on incompatible schema changes; field additions within v1 land
  as additive keys *with* audit + schema-doc updates in the same change.
- The kit's adapter is selected by `api_version` on the kit side; `compatibility.sdk.version`
  states the minimum SDK generation this manifest targets.
- Until the kit-side RFC freezes the SDK contract (Q1), key names here are provisional in
  semantics but enforced in shape: any change to them must update
  `scripts/audit_stack_pack_manifest.rb`, this document, and the contract test together.

## 6. Relationship to other contracts

- `skill-manifest.yml` (v3): the Agent Skills surface manifest; the single source of truth
  for skills. The stack-pack manifest references it, never copies from it.
- `docs/CROSS_PACK_SCHEMA.md` (v3.1): companion-pack routing (Surface A concern), unchanged.
- `AGENTS.md`: this repository's own engineering contract; a *consuming* project's
  `AGENTS.md` is a different artifact (the Phase 3 `rails-agents-md` skill governs those).
- `mcp/permissions.yml`: fail-closed MCP tool classification; the same discipline governs
  pack commands (`runs_in: consumer-project`, at the user's direction).
