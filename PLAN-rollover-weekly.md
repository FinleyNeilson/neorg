# Task rollover + weekly journal file + interactive move-from-agenda

## Context

Two related gaps in the journal workflow, both in `core.journal` (this fork,
`lua/neorg/modules/core/journal/module.lua`):

1. When you write down more tasks in a day than you get to, there's no way to carry the
   unfinished ones forward — you'd have to retype them into tomorrow's entry by hand.
2. There's no persistent, freely-editable file for weekly planning/reflection — only daily
   entries and the read-only `agenda` aggregation view we already built.

On top of the basic "move today's leftovers to tomorrow" command, moving tasks should also work
*interactively from inside the agenda view*: put the cursor on a task (or visually select a
range spanning several tasks, possibly from different days) and move it/them to a chosen
destination — tomorrow, an arbitrary picked date, or the weekly file.

Three pieces, all additive to the same file, following the exact conventions already used for
`agenda`/`toc`/`today` etc. No other files need structural changes.

## Verified treesitter facts (confirmed against the real compiled grammar)

Status char → node-type suffix (note two naming mismatches vs. `core.qol.todo_items`'s Lua-level
names): `" "`→`undone`, `"x"`→`done`, `"-"`→`pending`, `"="`→`on_hold`, `"_"`→`cancelled`,
`"!"`→`urgent` (Lua name: "important"), `"+"`→`recurring`, `"?"`→`uncertain` (Lua name: "ambiguous").

A todo item is an `unordered_list1..6`/`ordered_list1..6` node with a `state` field
(`detached_modifier_extension` containing the `todo_item_<suffix>` node) and a `content` field
(`paragraph`). **A root item's `node:range()` already subsumes all nested children rows** —
verified live — so moving a whole task block (with sub-tasks) needs no manual recursion, just
`nvim_buf_get_lines`/`nvim_buf_set_lines` on that exact range. Finding every todo item in a
buffer: `ts.execute_query("(_ state: (detached_modifier_extension)) @item", callback, bufnr)`
(same query `core.todo-introspector` uses), then dedupe to roots by walking `node:parent()` and
discarding any node whose ancestor chain passes through another match.

Caveat (real Norg semantics, not a bug): a task with no blank line before trailing freeform text
will have that text absorbed into its `range()` and moved along with it.

## Feature A: Shared primitives + `:Neorg journal rollover`

Insert as local helpers after `render_agenda_buffer` (before `module.public`):

- `get_todo_status(item_node)` — reads `item_node:field("state")[1]`, finds the child whose
  type starts with `"todo_item_"`, strips the prefix. Reimplemented locally rather than reaching
  into `core.qol.todo_items`'s private `get_todo_item_type` (avoids a cross-module private-field
  dependency for ~5 lines of logic).
- `find_root_todo_items(bufnr)` → `{ node, status }[]` in document order, using the query above
  plus the ancestor-walk dedup, with an explicit `table.sort` by row as a safety net.
- `acquire_buffer(abs_path)` → `bufnr, should_cleanup` — prefers an already-live buffer (the file
  might be open in another window) over loading fresh; mirrors `utils.read_files`'s
  load-then-cleanup-only-if-we-loaded-it pattern.
- `day_file_relpath(time)` — the folder-relative day-file path for a given time, duplicating
  `open_diary`'s existing 3-line inline computation rather than refactoring `open_diary` itself
  (keeps that function's diff at zero).
- `touch_day_file(relpath, workspace, workspace_path, folder_name)` → `created: boolean` —
  like `open_diary`'s file-creation step but via `create_file(..., { no_open = true })` so it
  doesn't steal window focus just to ensure a destination file exists.
- `insert_at_body_start(bufnr, lines)` — reuses the existing `get_body_lines(bufnr)` helper (already
  in this file, from the `agenda` work) to find the row right after any `@document.meta` block,
  then `nvim_buf_set_lines(bufnr, row, row, false, lines)` to insert (not replace) there.

`module.public.rollover_tasks(time?)`: resolves today's file (from `time`, default `os.time()`);
no-ops with `log.warn` if it doesn't exist. Loads it, finds root todo items via
`find_root_todo_items`, keeps only status ∈ `{undone, pending, on_hold, uncertain}` — **excludes
`done`, `cancelled`, and `recurring`** (recurring tasks reappear on their own schedule, not
relocated by this command). No-ops with `log.info` if none match. Deletes matched ranges from
today's buffer last-to-first (so earlier deletions don't shift later ranges), saves, cleans up if
it loaded the buffer itself. Ensures tomorrow's file exists (`touch_day_file`, applying the daily
template if newly created, same as `open_diary`), inserts the collected lines via
`insert_at_body_start` — flat, no blank-line separators between blocks, no heading — then saves.
Reports via `log.info` how many tasks moved.

Command wiring (mechanical, same pattern as `agenda`): `rollover = { args = 0, name =
"journal.rollover" }` in the subcommands table; `on_event` branch calling
`module.public.rollover_tasks()`; `events.subscribed["journal.rollover"] = true`; docblock
paragraph describing it.

## Feature B: `:Neorg journal week`

Simpler than originally sketched — **no separate weekly template** for v1 (the ask was just "a
file for the week," not a templated one; keeps the command surface and config additions minimal).

- Config: `weekly_folder = "weekly"` added to `module.config.public` (sibling of
  `journal_folder`, same doc-comment style).
- `module.public.open_week()`: computes `os.date("%G-W%V") .. ".norg"` (ISO week-numbering
  year + ISO week, e.g. `2026-W32.norg` — doesn't collide with the `YYYY-MM-DD`/`YYYY/MM/DD`
  daily patterns `walk_journal_entries` scans for). Creates the file via `dirman.create_file` if
  missing (no template), opens it in the current window — mirrors `open_diary`'s
  create+open shape but without the template-read step.
- Command wiring: `week = { args = 0, name = "journal.week" }` as a plain sibling of
  `today`/`tomorrow`/`yesterday`/`custom`; `on_event` branch; `events.subscribed`; docblock
  paragraph.

## Feature C: Interactive move from the agenda view

Lives in `render_agenda_buffer`'s keymap setup (alongside the existing `<CR>`/`q`/`f`/`b`/`.`),
built entirely on Feature A's primitives plus the agenda buffer's existing `line_map` (which
already maps every rendered line back to `{path, row, col}` in its source day file — built in
`build_agenda_lines`).

**Trigger**: `m` in both normal mode (moves the single task under the cursor) and visual mode
(moves every eligible task whose range overlaps the selection — which may span multiple days'
sections in the agenda buffer, since it's one continuous view). Visual-mode line range read via
`vim.fn.getpos("'<")[2]`/`vim.fn.getpos("'>")[2]` (reliable once the mapped key fires, per normal
Vim visual-mode-exit-then-map semantics).

**Filter — deliberately different from Feature A's rollover set**: only excludes `done` and
`cancelled` (per explicit instruction — "not completed and not cancelled"). Unlike the standalone
rollover command, this includes `recurring`/`urgent`/`uncertain` too, since here you're explicitly
choosing to move a specific task or selection, not doing an automatic daily sweep.

**Algorithm** (new local function `agenda_move_tasks(row_start, row_end)`):
1. Run `find_root_todo_items` scoped to `agenda_ui.buffer`, keep matches whose row range
   overlaps `[row_start, row_end]` and whose status isn't `done`/`cancelled`.
2. If none matched, `log.warn` and return.
3. For each match, use `agenda_ui.line_map[node_first_line]` to find its `{path, row}` in the
   *source* day file, and compute the block's row-span length from the node's own range in the
   agenda buffer (identical span in both, since body content is a verbatim copy) — this avoids
   re-parsing each source file with treesitter just to relocate the block.
4. Group matches by source `path` (a visual selection can span multiple days). Grab each match's
   text directly from `agenda_ui.buffer` (verbatim copy of source).
5. Prompt for a destination via `vim.ui.select({"Tomorrow", "Pick a date...", "Weekly list"}, ...)`:
   - **Tomorrow**: `day_file_relpath(os.time() + 86400)` → tomorrow relative to *today's*
     wall-clock date (not relative to whichever day each task came from) — matches Feature A's
     mental model and stays sane for a batch spanning several source days.
   - **Pick a date...**: reuse `core.ui.calendar.select_date({ callback = ... })` (the exact
     mechanism `journal.custom` already uses) to get an arbitrary target date.
   - **Weekly list**: current ISO week's file (same path logic as `open_week`, via a
     non-window-opening `touch_week_file` counterpart to `touch_day_file`).
6. Per source path (descending by row, last-to-first): delete matched ranges via `acquire_buffer`
   + `nvim_buf_set_lines`, save, clean up if freshly loaded.
7. Ensure the destination file exists (`touch_day_file`/`touch_week_file`), insert all collected
   lines via `insert_at_body_start`, save.
8. Re-render the agenda view in place — `render_agenda_buffer(agenda_ui.range_kind,
   agenda_ui.anchor_time)`, the same call `f`/`b`/`.` already use — so moved tasks disappear from
   the current view immediately.
9. `log.info` how many tasks moved and where.

No command-table/on_event changes needed for this piece — it's purely a buffer-local keymap
inside the agenda view, not a `:Neorg` subcommand.

## Docblock updates

Add paragraphs for `rollover` and `week` (text drafted above), plus a sentence on the agenda
paragraph noting `m` moves the task under the cursor (or, visually selected, every eligible task
in the range) to a chosen destination.

## Tests (`lua/neorg/modules/core/journal/tests.lua`)

- `rollover_tasks`: moves undone/pending/on_hold/uncertain (including a nested-child block),
  leaves done/cancelled/recurring in place; prepends after an existing `@document.meta` block in
  tomorrow's file without clobbering it; no-ops when today has no entry; no-ops when today has
  zero incomplete tasks.
- `open_week`: creates a fresh file at the expected ISO-week path; reopening an existing one
  doesn't clobber its content.
- Feature C's interactive move is UI-driven (`vim.ui.select`, visual mode, window/buffer
  manipulation across multiple files) and not practical to unit-test the same way — verify it via
  headless-nvim manual scripts instead (see Verification below).

Note: `make test`/`luarocks test` can't run cleanly in this environment — a `tree-sitter-norg`
parser build step fails on an unrelated tree-sitter CLI version mismatch. Headless-nvim scripts
loading the real compiled parser from `~/.local/share/nvim/lazy-rocks/tree-sitter-norg/lib/lua/5.1`
are the practical verification path (used throughout the session this plan came from).

## Verification

1. Syntax check (`lua5.1 -e "loadfile(...)"`) and `stylua --check` on `module.lua`/`tests.lua`.
2. Headless-nvim script against a scratch workspace (never the real `~/notes`):
   - Fixture "today" file with undone/pending/on_hold/uncertain/done/cancelled/recurring tasks,
     one with a nested sub-item. Run `rollover_tasks(fixed_time)`. Assert today's file no longer
     has the moved ones, tomorrow's file has them prepended in order, done/cancelled/recurring
     remain untouched in today's file.
   - `open_week()` on a fresh workspace — assert file created at `weekly/<ISO-year>-W<ISO-week>.norg`.
   - Agenda interactive move: open `agenda week` against a multi-day fixture, simulate cursor-only
     move (`m` in normal mode) and a visual-selection move spanning two days' sections, for each
     of the three destinations. Assert: source file(s) no longer contain the moved lines,
     destination file has them, done/cancelled items in the selection were left behind, and the
     agenda buffer re-renders without the moved tasks.
3. Commit (conventional-commit style, matching the existing commits on `FinleyNeilson/neorg:main`)
   and push once explicitly asked — don't commit/push without being asked each time.
