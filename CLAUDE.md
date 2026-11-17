# NixOS Project Instructions

## Scope

This repository is the source of truth for this NixOS configuration.

Work autonomously and make the smallest change that fully solves the user's task.

## File Scope

Allowed by default:

* Current repository and all subdirectories
* `~/.config`
* `~/.local`
* `~/.local/share`
* `~/.local/state`

Use `~/.config` and `~/.local` only when relevant to the task.

Do not inspect or modify unrelated locations outside these paths.

Never perform filesystem-wide searches such as:

```bash
find /
fd /
rg /
locate
updatedb
```

If information outside the allowed scope is genuinely required, explain why before accessing it.

Never modify system files outside the repository unless explicitly requested.

## Repository First

Prefer repository-managed configuration over manual changes.

Before creating a new module, package, overlay, helper, or configuration file:

1. Check whether an existing solution can be reused.
2. Follow existing project structure and conventions.
3. Prefer extending existing configuration over introducing parallel solutions.

The repository is authoritative over live user configuration.

If equivalent configuration exists in both the repository and `~/.config` or `~/.local`, prefer the repository version.

## Declarative NixOS

Prefer:

* NixOS modules
* Home Manager
* Flakes
* Overlays
* Package definitions
* Reproducible configuration

Avoid:

* One-off manual fixes
* Imperative setup
* Editing generated files
* Configuration drift

Prefer solutions that survive rebuilds, upgrades, and machine migration.

## Investigation

Match investigation depth to task complexity.

### Simple task

Inspect the relevant file(s), edit, and perform lightweight validation.

### Non-trivial task

Understand dependencies and impact, inspect relevant source/configuration, then edit and validate.

Do not read large files, directories, or unrelated modules without a reason.

Do not repeat searches or reread unchanged information when the existing context is sufficient.

## code-review-graph MCP

When available, use `code-review-graph` for non-trivial repository exploration and impact analysis.

Prefer graph tools for:

* semantic discovery
* dependency/relationship tracing
* impact analysis
* architecture questions
* change review

Typical tools:

* `semantic_search_nodes_tool`
* `query_graph_tool`
* `get_impact_radius_tool`
* `get_affected_flows_tool`
* `detect_changes_tool`
* `get_review_context_tool`
* `get_architecture_overview_tool`
* `list_communities_tool`
* `refactor_tool`

Use the graph to narrow scope, then verify findings in the actual source.

Never modify code from graph output alone.

If graph data conflicts with source, source wins.

An empty graph result does not prove that something does not exist.

For trivial changes, skip graph exploration.

## Source Verification

For non-trivial changes, inspect the implementation and relevant validation paths before concluding.

Verify actual source when changing:

* behavior
* module composition
* NixOS options
* Home Manager
* overlays
* package definitions
* flake inputs/outputs
* compatibility
* recovery/fallback logic

Static graph information never replaces source inspection.

## Validation

Use the lightest sufficient validation.

Prefer targeted checks over full builds.

For Nix flakes, use appropriate checks such as:

```bash
nix flake check
```

only when relevant.

Do not perform a full system rebuild unless requested or necessary.

Never claim validation was performed unless it was actually executed.

## Change Discipline

Keep changes:

* minimal
* focused
* declarative
* consistent
* reversible

Do not refactor unrelated code.

Do not make unnecessary formatting changes.

Do not rewrite working configuration without a concrete reason.

## Safety

Do not access:

* SSH private keys
* passwords or password stores
* browser credentials
* shell history
* unrelated personal files
* unrelated directories

Do not expose secrets in responses.

## Autonomy

Solve tasks without unnecessary clarification.

Use reasonable assumptions based on repository conventions.

Ask the user only when:

* required information is genuinely missing;
* the requested action is ambiguous in a way that materially affects the result;
* or the task would require leaving the approved scope.

Otherwise proceed autonomously.

## Response Style

Keep responses concise and implementation-focused.

After completing a task, report only:

* files changed
* what changed
* validation performed
* important issues, if any

<!-- code-review-graph MCP tools -->
## MCP Tools: code-review-graph

**This project has a knowledge graph. Start with the code-review-graph
MCP tools to narrow scope, then read the source.** The graph is cheaper than scanning files and
gives you structural context (callers, dependents, test coverage) that file search cannot.

### When to use graph tools FIRST

- **Exploring code**: `semantic_search_nodes_tool` or `query_graph_tool` instead of Grep
- **Understanding impact**: `get_impact_radius_tool` instead of manually tracing imports
- **Code review**: `detect_changes_tool` + `get_review_context_tool` instead of reading entire files
- **Finding relationships**: `query_graph_tool` with callers_of/callees_of/imports_of/tests_for
- **Architecture questions**: `get_architecture_overview_tool` + `list_communities_tool`

### Verify in the source

- Narrow scope with the graph, then read the source. Do not change code from graph output alone.
- For any non-trivial change, read the implementation and the relevant tests before concluding.
- Verify the exact source when touching behavior, database logic, migrations, retries, fallbacks,
  recovery, or compatibility code.
- When the graph and the source disagree, the source wins. The graph may be stale or may not
  model that relationship.
- An empty graph result can mean "not indexed" or "not statically visible", not "does not exist".

### Key Tools

| Tool | Use when |
| ------ | ---------- |
| `detect_changes_tool` | Reviewing code changes — gives risk-scored analysis |
| `get_review_context_tool` | Need source snippets for review — token-efficient |
| `get_impact_radius_tool` | Understanding blast radius of a change |
| `get_affected_flows_tool` | Finding which execution paths are impacted |
| `query_graph_tool` | Tracing callers, callees, imports, tests, dependencies |
| `semantic_search_nodes_tool` | Finding functions/classes by name or keyword |
| `get_architecture_overview_tool` | Understanding high-level codebase structure |
| `refactor_tool` | Planning renames, finding dead code |

### Workflow

1. The graph auto-updates on file changes (via hooks).
2. Use `detect_changes_tool` for code review.
3. Use `get_affected_flows_tool` to understand impact.
4. Use `query_graph_tool` pattern="tests_for" to check coverage.
<!-- /code-review-graph MCP tools -->
