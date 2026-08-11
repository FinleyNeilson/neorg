--[[
    file: Journal
    title: Dear diary...
    description: The journal module allows you to take personal notes with zero friction.
    summary: Easily track a journal within Neorg.
    ---
The journal module exposes a total of seven commands.
The first three, `:Neorg journal today|yesterday|tomorrow`, allow you to access entries
for a given time relative to today. A file will be opened with the respective date as a `.norg` file.

The fourth command, `:Neorg journal custom`, allows you to specify a custom date as an argument.
The date must be formatted according to the `YYYY-mm-dd` format, e.g. `2023-01-01`.

The `:Neorg journal template` command creates a template file which will be used as the base whenever
a new journal entry is created.

The `:Neorg journal toc open|update` commands open or create/update a Table of Contents
file found in the root of the journal. This file contains links to all other journal entries, alongside
their titles.

`:Neorg journal agenda [range] [qflist]` opens a read-only, aggregated view of every journal
entry whose date falls within `range`, anchored on today. `range` may be `day`, `week` (Monday-Sunday),
`month` (the current calendar month), or a bare integer `N` meaning "the last N days including today";
it defaults to `agenda_default_range` when omitted. Unlike the table of contents, the agenda view shows
each entry's full body content, not just its title, in chronological order. Any weekly file (see
`:Neorg journal week`) whose ISO week overlaps `range` and already exists is shown too, ahead of the day
entries, regardless of `range`. Press `<CR>` on any line to jump to that exact location in the source
journal file, or `q` to close the view. Press `f`/`b` to page the view forward/backward by one span (e.g.
one week, for a `week` range), or `.` to jump back to today -- mirroring Emacs org-agenda's
`org-agenda-later`/`org-agenda-earlier`/`org-agenda-goto-today`. Passing `qflist` as a second argument
sends a one-line-per-entry summary to the quickfix list instead of opening a buffer (this mode does not
support paging, and does not include weekly files). Press `m` on a task (or, in visual mode, on a range
that may span several days' sections) to move it/them to a chosen destination -- tomorrow, an arbitrary
picked date, or the weekly file -- leaving `done`/`cancelled` tasks behind and refreshing the view in
place.

`:Neorg journal rollover` moves every unfinished task (not `done`, `cancelled`, `recurring` -- those
reappear on their own schedule rather than being relocated -- or empty) from today's entry into
tomorrow's, prepending them there. A task with a mix of finished and unfinished sub-tasks is split: its
header stays behind hosting the finished ones, and is duplicated at the destination to host the rest.

Finally, `:Neorg journal week` opens a persistent, freely-editable file for the current ISO week, at
`<journal_folder>/<YYYY>/<MM>/W<WW>.norg` (year/month taken from that week's Monday, e.g.
`journal/2026/08/W32.norg`), creating it first if it doesn't exist yet.
--]]

local neorg = require("neorg.core")
local config, lib, log, modules, utils = neorg.config, neorg.lib, neorg.log, neorg.modules, neorg.utils

local module = modules.create("core.journal")

module.examples = {
    ["Changing TOC format to divide year in quarters"] = function()
        -- In your ["core.journal"] options, change toc_format to a function like this:

        require("neorg").setup({
            load = {
                -- ...
                ["core.journal"] = {
                    config = {
                        -- ...
                        toc_format = function(entries)
                            -- Convert the entries into a certain format

                            local output = {}
                            local current_year
                            local current_quarter
                            local last_quarter
                            local current_month
                            for _, entry in ipairs(entries) do
                                -- Don't print the year if it hasn't changed
                                if not current_year or current_year < entry[1] then
                                    current_year = entry[1]
                                    current_month = nil
                                    table.insert(output, "* " .. current_year)
                                end

                                -- Check to which quarter the current month corresponds to
                                if entry[2] <= 3 then
                                    current_quarter = 1
                                elseif entry[2] <= 6 then
                                    current_quarter = 2
                                elseif entry[2] <= 9 then
                                    current_quarter = 3
                                else
                                    current_quarter = 4
                                end

                                -- If the current month corresponds to another quarter, print it
                                if current_quarter ~= last_quarter then
                                    table.insert(output, "** Quarter " .. current_quarter)
                                    last_quarter = current_quarter
                                end

                                -- Don't print the month if it hasn't changed
                                if not current_month or current_month < entry[2] then
                                    current_month = entry[2]
                                    table.insert(output, "*** Month " .. current_month)
                                end

                                -- Prints the file link
                                table.insert(output, "   " .. entry[4] .. string.format("[%s]", entry[5]))
                            end

                            return output
                        end,
                        -- ...
                    },
                },
            },
        })
    end,
}

module.setup = function()
    return {
        success = true,
        requires = {
            "core.dirman",
            "core.integrations.treesitter",
            "core.ui",
        },
    }
end

---@type core.integrations.treesitter
local ts
module.load = function()
    ts = module.required["core.integrations.treesitter"] --[[@as core.integrations.treesitter]]

    if module.config.private.strategies[module.config.public.strategy] then
        module.config.public.strategy = module.config.private.strategies[module.config.public.strategy]
    end

    modules.await("core.neorgcmd", function(neorgcmd)
        neorgcmd.add_commands_from_table({
            journal = {
                min_args = 1,
                max_args = 2,
                subcommands = {
                    tomorrow = { args = 0, name = "journal.tomorrow" },
                    yesterday = { args = 0, name = "journal.yesterday" },
                    today = { args = 0, name = "journal.today" },
                    custom = { max_args = 1, name = "journal.custom" }, -- format :yyyy-mm-dd
                    template = { args = 0, name = "journal.template" },
                    toc = {
                        args = 1,
                        name = "journal.toc",
                        subcommands = {
                            open = { args = 0, name = "journal.toc.open" },
                            update = { args = 0, name = "journal.toc.update" },
                        },
                    },
                    agenda = {
                        min_args = 0,
                        max_args = 2,
                        name = "journal.agenda",
                        -- content[1] = range ("day"|"week"|"month"|"<N>"), content[2] = "qflist" (optional)
                        complete = { { "day", "week", "month" }, { "qflist" } },
                    },
                    rollover = { args = 0, name = "journal.rollover" },
                    week = { args = 0, name = "journal.week" },
                },
            },
        })
    end)
end

module.config.public = {
    -- Which workspace to use for the journal files, the default behaviour
    -- is to use the current workspace.
    --
    -- It is recommended to set this to a static workspace, but the most optimal
    -- behaviour may vary from workflow to workflow.
    workspace = nil,

    -- The name for the folder in which the journal files are put.
    journal_folder = "journal",

    -- The strategy to use to create directories.
    -- May be "flat" (`2022-03-02.norg`), "nested" (`2022/03/02.norg`),
    -- a lua string with the format given to `os.date()` or a lua function
    -- that returns a lua string with the same format.
    strategy = "nested",

    -- The name of the template file to use when running `:Neorg journal template`.
    template_name = "template.norg",

    -- Whether to apply the template file to new journal entries.
    use_template = true,

    -- Formatter function used to generate the toc file.
    -- Receives a table that contains tables like { yy, mm, dd, link, title }.
    --
    -- The function must return a table of strings.
    toc_format = nil,

    -- The default range for `:Neorg journal agenda` when no range argument is given.
    -- May be "day", "week", "month", or a lua string containing a positive integer
    -- (interpreted as "last N days including today").
    agenda_default_range = "week",

    -- Formatter function used to generate the heading for each entry in the agenda view.
    -- Receives a table `{ year, month, day, title }` for the entry, where `title` is nil
    -- if the entry has no `title` in its `@document.meta` block.
    --
    -- The function must return a single string (heading text, without a leading `*`).
    agenda_heading_format = nil,
}

module.config.private = {
    strategies = {
        flat = "%Y-%m-%d.norg",
        nested = "%Y" .. config.pathsep .. "%m" .. config.pathsep .. "%d.norg",
    },
}

-- ===== Agenda: internal state =====
---@type { buffer: integer, window: integer, source_win: integer?, line_map: table, range_kind: string?, anchor_time: number? }?
local agenda_ui

-- Forward-declared: `render_agenda_buffer`'s keymap setup below closes over this, but the
-- actual definition lives further down (after the Feature A/C helpers it depends on).
---@type fun(row_start: integer, row_end: integer)
local agenda_move_tasks

-- Forward-declared for the same reason as `agenda_move_tasks` above: it depends on
-- `acquire_buffer`, which is defined further down the file.
---@type fun(character: string)
local agenda_set_task_status

---Recursively walks the journal folder honoring both the "nested" (YYYY/MM/DD.norg)
---and "flat" (YYYY-MM-DD.norg) layouts, invoking `on_entry` for every matched day file.
---Unlike `create_toc`'s scan (which uses the async callback form of `vim.loop.fs_scandir`
---at the top level, forcing every subsequent buffer/treesitter call into `vim.schedule`),
---this walk uses the *synchronous* form throughout, so callers can safely call `vim.api`/
---treesitter functions directly inside `on_entry`.
---@param workspace_path PathlibPath
---@param folder_name string
---@param on_entry fun(year: number, month: number, day: number, relpath: string)
local function walk_journal_entries(workspace_path, folder_name, on_entry)
    local function scandir(subpath)
        local handle = vim.loop.fs_scandir(tostring(workspace_path / folder_name / (subpath or "")))
        return type(handle) == "userdata" and handle or nil
    end

    local top = scandir()
    if not top then
        return
    end

    while true do
        local name, ftype = vim.loop.fs_scandir_next(top)
        if not name then
            break
        end

        if ftype == "directory" and name:match("^%d%d%d%d$") then
            -- nested strategy: YYYY/
            local months = scandir(name)
            while months do
                local mname, mtype = vim.loop.fs_scandir_next(months)
                if not mname then
                    break
                end
                if mtype == "directory" then
                    local days = scandir(name .. config.pathsep .. mname)
                    while days do
                        local dname, dtype = vim.loop.fs_scandir_next(days)
                        if not dname then
                            break
                        end
                        local day = dtype == "file" and dname:match("^(%d%d)%.norg$")
                        if day then
                            on_entry(
                                tonumber(name),
                                tonumber(mname),
                                tonumber(day),
                                name .. config.pathsep .. mname .. config.pathsep .. dname
                            )
                        end
                    end
                end
            end
        elseif ftype == "file" then
            -- flat strategy: YYYY-MM-DD.norg
            local y, m, d = name:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)%.norg$")
            if y then
                on_entry(tonumber(y), tonumber(m), tonumber(d), name)
            end
        end
    end
end

---Strips the `@document.meta ... @end` block (if present) from a buffer and returns the
---remaining body lines, plus the 0-based row at which they start in the source buffer
---(used to build accurate jump targets).
---@param bufnr integer
---@return string[] lines, integer start_row
local function get_body_lines(bufnr)
    local meta_end_row
    ts.execute_query([[ (ranged_verbatim_tag) @tag ]], function(_, _, node)
        local name_node = node:named_child(0)
        if name_node and name_node:type() == "tag_name" and ts.get_node_text(name_node, bufnr) == "document.meta" then
            local _, _, end_row = node:range()
            meta_end_row = end_row
            return true -- stop after the first (only) meta tag
        end
    end, bufnr)

    local start_row = meta_end_row and (meta_end_row + 1) or 0
    local lines = vim.api.nvim_buf_get_lines(bufnr, start_row, -1, false)
    while lines[1] and lines[1]:match("^%s*$") do
        table.remove(lines, 1)
        start_row = start_row + 1
    end
    return lines, start_row
end

---Normalizes `time` to noon on the Monday of its ISO week (mirrors `parse_agenda_range`'s
---"week" calculation), so the same week always resolves to the same file path regardless of
---which day within it `time` falls on.
---@param time number
---@return number monday_noon
local function monday_of_week(time)
    local a = os.date("*t", time)
    local day_start = os.time({ year = a.year, month = a.month, day = a.day, hour = 0, min = 0, sec = 0 })
    local offset_from_monday = (a.wday + 5) % 7 -- os.date wday: 1=Sun..7=Sat
    return day_start - offset_from_monday * 24 * 60 * 60 + 12 * 60 * 60
end

---Computes the journal-folder-relative path for the weekly file covering the ISO week that
---`time` falls in (`<YYYY>/<MM>/W<WW>.norg`, year/month taken from that week's Monday so a
---week never resolves to two different paths depending on which of its days you ask from).
---@param time number
---@return string relpath
local function week_file_relpath(time)
    return os.date("%Y" .. config.pathsep .. "%m" .. config.pathsep .. "W%V.norg", monday_of_week(time))
end

---Returns the Monday-noon time of every distinct ISO week touched by `[from, to]` (inclusive,
---epoch seconds), in chronological order.
---@param from number
---@param to number
---@return number[] mondays
local function get_touched_weeks(from, to)
    local mondays, seen = {}, {}
    local day_secs = 24 * 60 * 60
    local cur = from
    while cur <= to do
        local monday = monday_of_week(cur)
        if not seen[monday] then
            seen[monday] = true
            table.insert(mondays, monday)
        end
        cur = cur + day_secs
    end
    return mondays
end

---Appends one entry's rendered section (heading, blank, body, blank) to `lines`/`line_map`.
---Shared by day-entry and weekly-file agenda rendering.
---@param lines string[]
---@param line_map table<integer, { path: string, row: integer, col: integer }>
---@param abs_path string
---@param bufnr integer
---@param heading string
local function append_agenda_section(lines, line_map, abs_path, bufnr, heading)
    table.insert(lines, heading)
    line_map[#lines] = { path = abs_path, row = 0, col = 0 }
    table.insert(lines, "")

    local body_lines, body_start_row = get_body_lines(bufnr)
    for j, body_line in ipairs(body_lines) do
        table.insert(lines, body_line)
        line_map[#lines] = { path = abs_path, row = body_start_row + j - 1, col = 0 }
    end
    table.insert(lines, "")
end

---Sends one line per agenda entry (title only, jumping to the top of the file) to the
---quickfix list. This is intentionally a lighter-weight summary than the full-body buffer
---view -- the quickfix list is for quick navigation between entries, not for reading content.
---@param entries table[]
local function agenda_qflist(entries)
    local qf = {}
    for _, entry in ipairs(entries) do
        local meta = ts.get_document_metadata(entry.abs_path)
        local title = meta and meta.title ~= vim.NIL and meta.title or nil
        local date = string.format("%04d-%02d-%02d", entry.year, entry.month, entry.day)
        table.insert(qf, {
            filename = entry.abs_path,
            lnum = 1,
            text = title and (date .. " - " .. title) or date,
        })
    end
    vim.fn.setqflist(qf, "r")
    vim.fn.setqflist({}, "a", { title = "Journal Agenda" })
    vim.cmd.copen()
end

---Computes the next anchor time for the `f`/`b` agenda navigation keymaps, stepping
---forward (`direction = 1`) or backward (`direction = -1`) by one span of `range_kind`.
---Mirrors Emacs org-agenda's `org-agenda-later`/`org-agenda-earlier`.
---@param range_kind string
---@param anchor_time number
---@param direction 1 | -1
---@return number
local function shift_agenda_anchor(range_kind, anchor_time, direction)
    if range_kind == "month" then
        local a = os.date("*t", anchor_time)
        return os.time({ year = a.year, month = a.month + direction, day = 1, hour = 12 })
    end

    local days = range_kind == "day" and 1 or range_kind == "week" and 7 or tonumber(range_kind) or 1
    return anchor_time + direction * days * 24 * 60 * 60
end

---Computes the entries for `range_kind`/`anchor_time`, (re)creates the read-only agenda
---scratch buffer if needed, and writes the result into it. Also wires up `<CR>` (jump to
---source), `q` (close), `f`/`b`/`.` (page forward/backward through the range, or jump back
---to today), `m` (move task(s) to another day/the weekly list), and the same
---`<LocalLeader>t<letter>` status keymaps `core.qol.todo_items` binds in a normal journal
---buffer (set the task under the cursor's status, dispatched to its source file) --
---mirroring Emacs org-agenda's `org-agenda-later`/`-earlier`/`-goto-today`/`t`/`p`/`:`.
---@param range_kind string
---@param anchor_time number
---@param focus boolean? Whether to jump the cursor into the agenda window on refresh.
---    Defaults to true; pass `false` for background refreshes (e.g. the write-triggered
---    autocmd below) so saving a file elsewhere doesn't yank focus away from the user.
---@param reset_cursor boolean? Whether to jump the in-window cursor back to the top of the
---    entries (past the header). Defaults to `focus` (a fresh open or `f`/`b`/`.` page turn
---    is a new view, so starting at the top makes sense); pass `false` for refreshes that
---    happen while the user is actively parked on a specific line (status-key edits, `m`
---    moves) so the cursor doesn't get yanked away from the task they're working on.
local function render_agenda_buffer(range_kind, anchor_time, focus, reset_cursor)
    if focus == nil then
        focus = true
    end
    if reset_cursor == nil then
        reset_cursor = focus
    end

    local from, to = module.public.parse_agenda_range(range_kind, anchor_time)
    if not from then
        return
    end

    local entries = module.public.get_entries_in_range(from, to)
    local body_lines, body_line_map = module.public.build_agenda_lines(entries)

    local week_entries = module.public.get_week_entries_in_range(from, to)
    local week_lines, week_line_map = module.public.build_week_lines(week_entries)

    local header = string.format(
        "*%s to %s (%s)%s*",
        os.date("%Y-%m-%d", from),
        os.date("%Y-%m-%d", to),
        range_kind,
        vim.tbl_isempty(entries) and vim.tbl_isempty(week_entries) and " -- no entries" or ""
    )

    local preamble_count = 3
    local lines = { header, "___", "" }
    vim.list_extend(lines, week_lines)
    vim.list_extend(lines, body_lines)

    local line_map = {}
    for lnum, target in pairs(week_line_map) do
        line_map[lnum + preamble_count] = target
    end
    for lnum, target in pairs(body_line_map) do
        line_map[lnum + preamble_count + #week_lines] = target
    end

    local source_win = vim.api.nvim_get_current_win()

    -- A valid `agenda_ui.buffer` alone isn't enough to reuse it: if the agenda window's
    -- displayed buffer was ever swapped out from under it (e.g. the user ran `:e` or opened
    -- a file directly while sitting in the agenda window), `agenda_ui.window` stays valid
    -- but no longer shows `agenda_ui.buffer` -- reusing it would silently rewrite an
    -- orphaned, invisible buffer and just move the cursor in whatever *is* on screen,
    -- looking like the agenda "didn't open".
    local reusable = agenda_ui
        and vim.api.nvim_buf_is_valid(agenda_ui.buffer)
        and vim.api.nvim_win_is_valid(agenda_ui.window)
        and vim.api.nvim_win_get_buf(agenda_ui.window) == agenda_ui.buffer

    if not reusable then
        if agenda_ui and vim.api.nvim_buf_is_valid(agenda_ui.buffer) then
            pcall(vim.api.nvim_buf_delete, agenda_ui.buffer, { force = true })
        end
        agenda_ui = nil

        local buf, win = module.required["core.ui"].create_vsplit(
            "journal-agenda",
            true,
            { ft = "norg" },
            { split = "right", win = 0 }
        )
        agenda_ui = { buffer = buf, window = win }

        -- Unlike other `core.ui.create_vsplit` consumers (TOC, looking-glass), the agenda
        -- view is meant to be paged through like a real journal buffer, so restore line
        -- numbers rather than keeping `create_vsplit`'s numberless default.
        vim.api.nvim_set_option_value("number", true, { win = win })
        vim.api.nvim_set_option_value("relativenumber", true, { win = win })

        -- Own augroup per agenda buffer so the write-triggered refresh autocmd below is
        -- torn down alongside the buffer instead of accumulating across reopens.
        local augroup = vim.api.nvim_create_augroup("neorg-journal-agenda-" .. buf, { clear = true })

        local function close()
            if agenda_ui and vim.api.nvim_buf_is_valid(agenda_ui.buffer) then
                vim.api.nvim_buf_delete(agenda_ui.buffer, { force = true })
            end
            pcall(vim.api.nvim_del_augroup_by_id, augroup)
            agenda_ui = nil
        end

        vim.keymap.set("n", "q", close, { buffer = buf })
        vim.api.nvim_create_autocmd("WinClosed", { pattern = tostring(win), once = true, callback = close })

        -- Saving any journal entry (in a normal split, not just via the agenda's own
        -- rollover/move actions) should refresh an already-open agenda so it doesn't
        -- silently show stale task state until the user closes and reopens it.
        vim.api.nvim_create_autocmd("BufWritePost", {
            group = augroup,
            pattern = "*.norg",
            callback = function()
                if agenda_ui and vim.api.nvim_buf_is_valid(agenda_ui.buffer) then
                    render_agenda_buffer(agenda_ui.range_kind, agenda_ui.anchor_time, false)
                end
            end,
        })

        vim.keymap.set("n", "<CR>", function()
            local lnum = vim.api.nvim_win_get_cursor(0)[1]
            local target = agenda_ui.line_map[lnum]
            if not target then
                return
            end

            local win2 = agenda_ui.source_win
            if not win2 or not vim.api.nvim_win_is_valid(win2) then
                win2 = vim.api.nvim_open_win(0, true, { win = 0, vertical = true })
            end
            vim.api.nvim_set_current_win(win2)
            vim.cmd.edit(vim.fn.fnameescape(target.path))
            vim.api.nvim_win_set_cursor(0, { target.row + 1, target.col })
        end, { buffer = buf })

        vim.keymap.set("n", "f", function()
            render_agenda_buffer(
                agenda_ui.range_kind,
                shift_agenda_anchor(agenda_ui.range_kind, agenda_ui.anchor_time, 1)
            )
        end, { buffer = buf, desc = "Journal agenda: later" })

        vim.keymap.set("n", "b", function()
            render_agenda_buffer(
                agenda_ui.range_kind,
                shift_agenda_anchor(agenda_ui.range_kind, agenda_ui.anchor_time, -1)
            )
        end, { buffer = buf, desc = "Journal agenda: earlier" })

        vim.keymap.set("n", ".", function()
            render_agenda_buffer(agenda_ui.range_kind, os.time())
        end, { buffer = buf, desc = "Journal agenda: jump to today" })

        vim.keymap.set("n", "m", function()
            local lnum = vim.api.nvim_win_get_cursor(0)[1]
            agenda_move_tasks(lnum, lnum)
        end, { buffer = buf, desc = "Journal agenda: move task under cursor" })

        vim.keymap.set("x", "m", function()
            local row_start = vim.fn.getpos("'<")[2]
            local row_end = vim.fn.getpos("'>")[2]
            -- A Lua-function xmap callback doesn't leave Visual mode on its own (unlike a
            -- `:normal` command would) -- without this, the editor is still in Visual mode,
            -- over a now-stale selection, once the move completes.
            vim.cmd("normal! \27")
            agenda_move_tasks(math.min(row_start, row_end), math.max(row_start, row_end))
        end, { buffer = buf, desc = "Journal agenda: move selected tasks" })

        -- Mirrors `core.qol.todo_items`'s own `<LocalLeader>t<letter>` keymaps, dispatched
        -- against the task's real source file (via `line_map`) rather than the agenda's
        -- own read-only mirror buffer -- same idea as org-agenda's `t`/`:`/`p` commands,
        -- which edit the source buffer behind a marker and refresh the agenda line.
        local status_keys = {
            d = "x", -- done
            u = " ", -- undone
            p = "-", -- pending
            h = "=", -- on-hold
            c = "_", -- cancelled
            i = "!", -- important
            r = "+", -- recurring
            a = "?", -- ambiguous
        }
        for key, character in pairs(status_keys) do
            vim.keymap.set("n", "<LocalLeader>t" .. key, function()
                agenda_set_task_status(character)
            end, { buffer = buf, desc = "Journal agenda: set task status to '" .. character .. "'" })
        end
    elseif focus then
        vim.api.nvim_set_current_win(agenda_ui.window)
    end

    -- Only update the `<CR>`-jump target on focused (explicit) refreshes; a background
    -- refresh from the write autocmd shouldn't repoint it at whatever window happened to
    -- have focus when the unrelated file was saved.
    if focus then
        agenda_ui.source_win = source_win
    end
    agenda_ui.range_kind = range_kind
    agenda_ui.anchor_time = anchor_time
    agenda_ui.line_map = line_map

    vim.bo[agenda_ui.buffer].modifiable = true
    vim.api.nvim_buf_set_lines(agenda_ui.buffer, 0, -1, true, lines)
    vim.bo[agenda_ui.buffer].modifiable = false

    -- Leave the header (bold markup on line 1) and rule (line 2) behind the cursor,
    -- so `concealcursor` doesn't reveal their raw `*`/`___` characters on open. Skipped
    -- whenever `reset_cursor` is false -- see its doc comment above.
    if reset_cursor then
        pcall(vim.api.nvim_win_set_cursor, agenda_ui.window, { math.min(3, #lines), 0 })
    end

    -- Agenda entries should read fully expanded by default, unlike regular journal
    -- entries (which may be configured to start folded via core.concealer's
    -- `init_open_folds`). The concealer computes folds asynchronously, so defer.
    local win_to_open = agenda_ui.window
    vim.schedule(function()
        if vim.api.nvim_win_is_valid(win_to_open) then
            vim.api.nvim_win_call(win_to_open, function()
                pcall(vim.cmd, "normal! zR")
            end)
        end
    end)
end

-- ===== Task rollover + weekly file: shared primitives =====

---Reads a root todo item's status suffix (e.g. "undone", "pending", "done", ...) off its
---`state` field. Reimplemented locally rather than reaching into `core.qol.todo_items`'s
---private `get_todo_item_type` for ~5 lines of logic.
---@param item_node TSNode
---@return string? status
local function get_todo_status(item_node)
    local state = item_node:field("state")[1]
    if not state then
        return nil
    end

    for child in state:iter_children() do
        local suffix = child:type():match("^todo_item_(.+)$")
        if suffix then
            return suffix
        end
    end

    return nil
end

---Finds every todo item in a buffer and reassembles the parent/child forest implied by their
---treesitter nesting (a matched node whose nearest matched ancestor is another matched node
---becomes that node's child), in document order at each level.
---@param bufnr integer
---@return { node: TSNode, status: string?, children: table[] }[] roots
local function build_todo_forest(bufnr)
    local matches = {}
    ts.execute_query([[ (_ state: (detached_modifier_extension)) @item ]], function(query, id, node)
        if query.captures[id] == "item" then
            table.insert(matches, node)
        end
    end, bufnr)

    table.sort(matches, function(a, b)
        local a_row = a:range()
        local b_row = b:range()
        return a_row < b_row
    end)

    local info_by_id = {}
    for _, node in ipairs(matches) do
        info_by_id[node:id()] = { node = node, status = get_todo_status(node), children = {} }
    end

    local roots = {}
    for _, node in ipairs(matches) do
        local parent = node:parent()
        local parent_info
        while parent do
            parent_info = info_by_id[parent:id()]
            if parent_info then
                break
            end
            parent = parent:parent()
        end

        if parent_info then
            table.insert(parent_info.children, info_by_id[node:id()])
        else
            table.insert(roots, info_by_id[node:id()])
        end
    end

    return roots
end

---A todo item's `node:range()` end position is *exclusive* and, when the item ends cleanly
---on a newline (the common case), lands at column 0 of the row right after its last content
---row -- not on that last content row itself. Converts a node's range into a `[start_row,
---exclusive_end_row)` pair directly usable with `nvim_buf_get_lines`/`nvim_buf_set_lines`.
---@param node TSNode
---@return integer start_row, integer exclusive_end_row
local function node_line_range(node)
    local start_row, _, end_row, end_col = node:range()
    return start_row, (end_col == 0 and end_row or end_row + 1)
end

---Loads a buffer for `abs_path`, preferring an already-live buffer (the file might be open in
---another window) over loading fresh. Mirrors `utils.read_files`'s load-then-cleanup pattern,
---but for a single file the caller wants to hold onto (edit + save) rather than just read.
---@param abs_path string
---@return integer bufnr, boolean should_cleanup
local function acquire_buffer(abs_path)
    local bufnr = vim.uri_to_bufnr(vim.uri_from_fname(abs_path))
    local should_cleanup = not vim.api.nvim_buf_is_loaded(bufnr)
    vim.fn.bufload(bufnr)
    return bufnr, should_cleanup
end

---Computes the journal-folder-relative day-file path for a given time, duplicating
---`open_diary`'s inline computation rather than refactoring `open_diary` itself.
---@param time number
---@return string relpath
local function day_file_relpath(time)
    return os.date(
        type(module.config.public.strategy) == "function" and module.config.public.strategy(os.date("*t", time))
            or module.config.public.strategy,
        time
    )
end

---Ensures a day file exists (creating it -- and applying the daily template, same as
---`open_diary` -- if it doesn't), without stealing window focus.
---@param relpath string
---@param workspace string
---@param workspace_path PathlibPath
---@param folder_name string
---@return boolean created
local function touch_day_file(relpath, workspace, workspace_path, folder_name)
    local abs_path = tostring(workspace_path / folder_name / relpath)
    local existed = module.required["core.dirman"].file_exists(abs_path)

    module.required["core.dirman"].create_file(folder_name .. config.pathsep .. relpath, workspace, { no_open = true })

    local template_name = module.config.public.template_name
    local template_path = tostring(workspace_path / folder_name / template_name)
    local should_apply_template = not existed
        and module.config.public.use_template
        and module.required["core.dirman"].file_exists(template_path)

    if should_apply_template then
        local bufnr, should_cleanup = acquire_buffer(abs_path)
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.fn.readfile(template_path))
        vim.api.nvim_buf_call(bufnr, function()
            vim.cmd("silent w")
        end)
        if should_cleanup then
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end
    end

    return not existed
end

---Ensures the current ISO week's weekly file exists, without stealing window focus. No
---template is applied -- weekly files are freely-editable scratch space, not day entries.
---@param workspace string
---@param folder_name string
---@return string relpath
local function touch_week_file(workspace, folder_name)
    local relpath = week_file_relpath(os.time())
    module.required["core.dirman"].create_file(folder_name .. config.pathsep .. relpath, workspace, { no_open = true })
    return relpath
end

---Inserts `lines` right after any `@document.meta` block in `bufnr` (reusing `get_body_lines`
---to find that row), without disturbing existing body content.
---@param bufnr integer
---@param lines string[]
local function insert_at_body_start(bufnr, lines)
    local _, start_row = get_body_lines(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, start_row, start_row, false, lines)
end

---Inserts each of `blocks` into `bufnr`. A block whose header text already matches an
---existing top-level task at the destination merges into it (its lines minus the header get
---appended at the end of that task's existing subtree) instead of adding a second duplicate
---header -- e.g. moving two different children of "AI Class" over in separate operations
---should extend the one "AI Class" entry at the destination, not produce two "AI Class"
---headers. A block matching an existing task but carrying no children of its own (the same
---already-childless task moved again) is simply dropped, since it's already there. Blocks
---with no match are inserted as new entries at the top of the body, in their original order.
---@param bufnr integer
---@param blocks { header_text: string, lines: string[] }[]
local function insert_task_blocks(bufnr, blocks)
    local existing_by_text = {}
    for _, root in ipairs(build_todo_forest(bufnr)) do
        local content = root.node:field("content")[1]
        local text = content and vim.trim(ts.get_node_text(content, bufnr)) or ""
        if text ~= "" and not existing_by_text[text] then
            existing_by_text[text] = root.node
        end
    end

    -- Group blocks by which existing destination node they merge into, so multiple blocks
    -- landing on the same parent in one batch become a single insert (preserving their
    -- relative order) rather than separate inserts racing for the same row.
    local merge_order, merge_groups, unmatched_lines = {}, {}, {}
    for _, block in ipairs(blocks) do
        local matched_node = block.header_text ~= "" and existing_by_text[block.header_text]
        if matched_node and #block.lines > 1 then
            local id = matched_node:id()
            if not merge_groups[id] then
                merge_groups[id] = { node = matched_node, lines = {} }
                table.insert(merge_order, id)
            end
            vim.list_extend(merge_groups[id].lines, vim.list_extend({}, block.lines, 2))
        elseif not matched_node then
            vim.list_extend(unmatched_lines, block.lines)
        end
    end

    -- Apply merges last-to-first by destination row, so an earlier (lower-row) merge's
    -- insertion doesn't shift a later (higher-row) one out from under it.
    local merges = {}
    for _, id in ipairs(merge_order) do
        local group = merge_groups[id]
        local _, exclusive_end = node_line_range(group.node)
        table.insert(merges, { row = exclusive_end, lines = group.lines })
    end
    table.sort(merges, function(a, b)
        return a.row > b.row
    end)
    for _, merge in ipairs(merges) do
        vim.api.nvim_buf_set_lines(bufnr, merge.row, merge.row, false, merge.lines)
    end

    if not vim.tbl_isempty(unmatched_lines) then
        insert_at_body_start(bufnr, unmatched_lines)
    end
end

---Recursively splits a todo item (and its descendants) into the lines that should move and
---the source row-ranges that should be deleted to enact that move.
---
---A node's own header line (its `content` field's rows, i.e. everything but its nested
---children) moves only if it isn't empty, `status_ok` accepts its status, and it -- or an
---ancestor -- is `selected` (selection propagates downward: selecting a parent selects its
---whole subtree, matching "move this task and its subtasks", but each descendant's own status
---still gates whether it actually moves). When some but not all of a node's descendants move,
---its header is duplicated: once into the moved output, to give the moved descendants
---somewhere to live, and once left untouched in the source, to keep hosting the rest --
---mirroring how you'd split the task by hand.
---@param info { node: TSNode, status: string?, children: table[] }
---@param bufnr integer
---@param status_ok fun(status: string?): boolean
---@param is_selected fun(header_start: integer, header_exclusive_end: integer): boolean
---@param ancestor_selected boolean
---@return string[]? move_lines
---@return { start_row: integer, exclusive_end: integer }[] delete_ranges
---@return boolean fully_moved
local function split_todo_item(info, bufnr, status_ok, is_selected, ancestor_selected)
    local header_start = select(1, info.node:range())
    local header_exclusive_end = header_start
    local is_empty = true

    local content = info.node:field("content")[1]
    if content then
        header_exclusive_end = select(2, node_line_range(content))
        -- Column-aware extraction (unlike the row-based `header_exclusive_end` above, which
        -- would otherwise include the "- ( )" marker itself and never read as empty).
        is_empty = vim.trim(ts.get_node_text(content, bufnr)) == ""
    end

    local selected = ancestor_selected or is_selected(header_start, header_exclusive_end)
    local movable = not is_empty and selected and status_ok(info.status)

    local child_move_lines, delete_ranges, all_children_fully_moved = {}, {}, true
    for _, child in ipairs(info.children) do
        local cmove, cdeletes, cfully = split_todo_item(child, bufnr, status_ok, is_selected, selected)
        vim.list_extend(delete_ranges, cdeletes)
        if cmove then
            vim.list_extend(child_move_lines, cmove)
        end
        all_children_fully_moved = all_children_fully_moved and cfully
    end

    local fully_moved = movable and all_children_fully_moved

    local move_lines
    if movable or not vim.tbl_isempty(child_move_lines) then
        move_lines = vim.api.nvim_buf_get_lines(bufnr, header_start, header_exclusive_end, false)
        vim.list_extend(move_lines, child_move_lines)
    end

    if fully_moved then
        table.insert(delete_ranges, { start_row = header_start, exclusive_end = header_exclusive_end })
    end

    return move_lines, delete_ranges, fully_moved
end

---Sets the status of the todo item under the agenda cursor to `character` (one of the
---markers `core.qol.todo_items` understands, e.g. `"x"` for done), by dispatching to the
---item's real source file rather than editing the (read-only) agenda buffer itself --
---mirrors org-agenda's marker-based `t`/`p`/`:` commands.
---@param character string
agenda_set_task_status = function(character)
    if not agenda_ui or not vim.api.nvim_buf_is_valid(agenda_ui.buffer) then
        return
    end

    local todo_items = modules.get_module("core.qol.todo_items")
    if not todo_items then
        log.error("[journal.agenda] `core.qol.todo_items` is not loaded! It is required for this operation.")
        return
    end

    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    local target = agenda_ui.line_map[lnum]
    if not target then
        log.warn("[journal.agenda] No task under the cursor.")
        return
    end

    local bufnr, should_cleanup = acquire_buffer(target.path)
    todo_items.set_at(bufnr, target.row + 1, character)
    vim.api.nvim_buf_call(bufnr, function()
        vim.cmd("silent w")
    end)
    if should_cleanup then
        vim.api.nvim_buf_delete(bufnr, { force = true })
    end

    -- Don't reset the cursor to the top -- the user is parked on a specific task and
    -- toggling its status doesn't change the surrounding line structure, so it should
    -- stay right where it is.
    render_agenda_buffer(agenda_ui.range_kind, agenda_ui.anchor_time, true, false)
end

---Moves every eligible todo item to a destination chosen via `vim.ui.select`. "Eligible" means:
---not empty, status not `done`/`cancelled`, and its own row (or an ancestor's) falls within the
---1-based, inclusive agenda-buffer rows `[row_start, row_end]`. A visual selection may span
---multiple days' sections in the agenda buffer, since it's one continuous view; a selection
---touching only some of a task's children duplicates the parent rather than moving siblings
---that weren't selected (see `split_todo_item`).
---@param row_start integer
---@param row_end integer
agenda_move_tasks = function(row_start, row_end)
    if not agenda_ui or not vim.api.nvim_buf_is_valid(agenda_ui.buffer) then
        return
    end

    local excluded_statuses = { done = true, cancelled = true }
    local function status_ok(status)
        return not excluded_statuses[status]
    end
    local function is_selected(header_start, header_exclusive_end)
        return header_start + 1 <= row_end and header_exclusive_end >= row_start
    end

    local roots = build_todo_forest(agenda_ui.buffer)

    local blocks, delete_ranges, moved_root_count = {}, {}, 0
    for _, root in ipairs(roots) do
        local mlines, dranges = split_todo_item(root, agenda_ui.buffer, status_ok, is_selected, false)
        if mlines then
            local content = root.node:field("content")[1]
            local header_text = content and vim.trim(ts.get_node_text(content, agenda_ui.buffer)) or ""
            table.insert(blocks, { header_text = header_text, lines = mlines })
            moved_root_count = moved_root_count + 1
        end
        vim.list_extend(delete_ranges, dranges)
    end

    if vim.tbl_isempty(delete_ranges) then
        log.warn("[journal.agenda] No eligible task under the cursor/selection.")
        return
    end

    -- Map each buffer-local delete range to its source file via `agenda_ui.line_map` (every
    -- rendered body line maps 1:1 to a source row, and a todo item never spans multiple days,
    -- so each range maps to a single contiguous run in exactly one source file).
    local by_path = {}
    for _, range in ipairs(delete_ranges) do
        local target = agenda_ui.line_map[range.start_row + 1]
        if target then
            by_path[target.path] = by_path[target.path] or {}
            table.insert(by_path[target.path], {
                row = target.row,
                exclusive_end = target.row + (range.exclusive_end - range.start_row),
            })
        end
    end

    vim.ui.select({ "Tomorrow", "Pick a date...", "Weekly list" }, {
        prompt = "Move task(s) to:",
    }, function(choice)
        if not choice then
            return
        end

        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local workspace_path = module.required["core.dirman"].get_workspace(workspace)
        local folder_name = module.config.public.journal_folder

        local function finish(dest_relpath)
            for path, path_ranges in pairs(by_path) do
                table.sort(path_ranges, function(a, b)
                    return a.row > b.row
                end)
                local bufnr, should_cleanup = acquire_buffer(path)
                for _, r in ipairs(path_ranges) do
                    vim.api.nvim_buf_set_lines(bufnr, r.row, r.exclusive_end, false, {})
                end
                vim.api.nvim_buf_call(bufnr, function()
                    vim.cmd("silent w")
                end)
                if should_cleanup then
                    vim.api.nvim_buf_delete(bufnr, { force = true })
                end
            end

            local dest_abs = tostring(workspace_path / folder_name / dest_relpath)
            local dbufnr, dshould_cleanup = acquire_buffer(dest_abs)
            insert_task_blocks(dbufnr, blocks)
            vim.api.nvim_buf_call(dbufnr, function()
                vim.cmd("silent w")
            end)
            if dshould_cleanup then
                vim.api.nvim_buf_delete(dbufnr, { force = true })
            end

            log.info(string.format("[journal.agenda] Moved %d task(s) to %s.", moved_root_count, dest_relpath))

            -- Don't reset the cursor to the top -- keep the user roughly where they were
            -- working instead of yanking them back to the start of the range.
            if agenda_ui then
                render_agenda_buffer(agenda_ui.range_kind, agenda_ui.anchor_time, true, false)
            end
        end

        if choice == "Tomorrow" then
            local relpath = day_file_relpath(os.time() + 24 * 60 * 60)
            touch_day_file(relpath, workspace, workspace_path, folder_name)
            finish(relpath)
        elseif choice == "Weekly list" then
            finish(touch_week_file(workspace, folder_name))
        elseif choice == "Pick a date..." then
            local calendar = modules.get_module("core.ui.calendar")
            if not calendar then
                log.error("[journal.agenda] `core.ui.calendar` is not loaded! It is required for this operation.")
                return
            end

            calendar.select_date({
                callback = vim.schedule_wrap(function(osdate)
                    local time = os.time({ year = osdate.year, month = osdate.month, day = osdate.day })
                    local relpath = day_file_relpath(time)
                    touch_day_file(relpath, workspace, workspace_path, folder_name)
                    finish(relpath)
                end),
            })
        end
    end)
end

---@class core.journal
module.public = {
    version = "0.0.9",

    --- Opens a diary entry at the given time
    ---@param time? number #The time to open the journal entry at as returned by `os.time()`
    ---@param custom_date? string #A YYYY-mm-dd string that specifies a date to open the diary at instead
    open_diary = function(time, custom_date)
        -- TODO(vhyrro): Change this to use Norg dates!
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local folder_name = module.config.public.journal_folder
        local template_name = module.config.public.template_name

        if custom_date then
            local year, month, day = custom_date:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")

            if not year or not month or not day then
                log.error("Wrong date format: use YYYY-mm-dd")
                return
            end

            time = os.time({
                year = year,
                month = month,
                day = day,
            })
        end

        local path = os.date(
            type(module.config.public.strategy) == "function" and module.config.public.strategy(os.date("*t", time))
                or module.config.public.strategy,
            time
        )

        local workspace_path = module.required["core.dirman"].get_workspace(workspace)

        local journal_file_exists =
            module.required["core.dirman"].file_exists(workspace_path .. "/" .. folder_name .. config.pathsep .. path)

        module.required["core.dirman"].create_file(folder_name .. config.pathsep .. path, workspace)

        module.required["core.dirman"].create_file(folder_name .. config.pathsep .. path, workspace)

        if
            not journal_file_exists
            and module.config.public.use_template
            and module.required["core.dirman"].file_exists(workspace_path .. "/" .. folder_name .. "/" .. template_name)
        then
            vim.cmd("$read " .. workspace_path .. "/" .. folder_name .. "/" .. template_name .. "| 1d | w")
        end
    end,

    --- Opens a diary entry for tomorrow's date
    diary_tomorrow = function()
        module.public.open_diary(os.time() + 24 * 60 * 60)
    end,

    --- Opens a diary entry for yesterday's date
    diary_yesterday = function()
        module.public.open_diary(os.time() - 24 * 60 * 60)
    end,

    --- Opens a diary entry for today's date
    diary_today = function()
        module.public.open_diary()
    end,

    create_template = function()
        local workspace = module.config.public.workspace
        local folder_name = module.config.public.journal_folder
        local template_name = module.config.public.template_name

        module.required["core.dirman"].create_file(
            folder_name .. config.pathsep .. template_name,
            workspace or module.required["core.dirman"].get_current_workspace()[1]
        )
    end,

    --- Opens the toc file
    open_toc = function()
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local index = modules.get_module_config("core.dirman").index
        local folder_name = module.config.public.journal_folder

        -- If the toc exists, open it, if not, create it
        if module.required["core.dirman"].file_exists(folder_name .. config.pathsep .. index) then
            module.required["core.dirman"].open_file(workspace, folder_name .. config.pathsep .. index)
        else
            module.public.create_toc()
        end
    end,

    --- Creates or updates the toc file
    create_toc = function()
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local index = modules.get_module_config("core.dirman").index
        local workspace_path = module.required["core.dirman"].get_workspace(workspace)
        local workspace_name_for_links = module.config.public.workspace or ""
        local folder_name = module.config.public.journal_folder

        -- Each entry is a table that contains tables like { yy, mm, dd, link, title }
        local toc_entries = {}

        -- Get a filesystem handle for the files in the journal folder
        -- path is for each subfolder
        local get_fs_handle = function(path)
            path = path or ""
            local handle =
                vim.loop.fs_scandir(workspace_path .. config.pathsep .. folder_name .. config.pathsep .. path)

            if type(handle) ~= "userdata" then
                error(lib.lazy_string_concat("Failed to scan directory '", workspace, path, "': ", handle))
            end

            return handle
        end

        ---Gets the title from the metadata of a file, must be called in a vim.schedule
        ---@param file PathlibPath | string
        ---@return string?
        local get_title = function(file)
            local path = workspace_path / folder_name / file
            local meta
            if vim.fn.bufexists(tostring(path)) == 1 then
                local buf = vim.fn.bufnr(tostring(path))
                meta = ts.get_document_metadata(buf)
            else
                meta = ts.get_document_metadata(path)
            end
            if meta then
                return meta.title
            end
        end

        vim.loop.fs_scandir(workspace_path .. config.pathsep .. folder_name .. config.pathsep, function(err, handle)
            assert(not err, lib.lazy_string_concat("Unable to generate TOC for directory '", folder_name, "' - ", err))

            while true do
                -- Name corresponds to either a YYYY-mm-dd.norg file, or just the year ("nested" strategy)
                local name, type = vim.loop.fs_scandir_next(handle) ---@diagnostic disable-line -- TODO: type error workaround <pysan3>

                if not name then
                    break
                end

                -- Handle nested entries
                if type == "directory" then
                    local years_handle = get_fs_handle(name)
                    while true do
                        -- mname is the month
                        local mname, mtype = vim.loop.fs_scandir_next(years_handle)

                        if not mname then
                            break
                        end

                        if mtype == "directory" then
                            local months_handle = get_fs_handle(name .. config.pathsep .. mname)
                            while true do
                                -- dname is the day
                                local dname, dtype = vim.loop.fs_scandir_next(months_handle)

                                if not dname then
                                    break
                                end

                                -- If it's a .norg file, also ensure it is a day entry
                                if dtype == "file" and string.match(dname, "%d%d%.norg") then
                                    -- Split the file name
                                    local file = vim.split(dname, ".", { plain = true })

                                    vim.schedule(function()
                                        -- Get the title from the metadata, else, it just defaults to the name of the file
                                        local title = get_title(
                                            name .. config.pathsep .. mname .. config.pathsep .. dname
                                        ) or file[1]

                                        -- Insert a new entry
                                        table.insert(toc_entries, {
                                            tonumber(name),
                                            tonumber(mname),
                                            tonumber(file[1]),
                                            "{:$"
                                                .. workspace_name_for_links
                                                .. config.pathsep
                                                .. module.config.public.journal_folder
                                                .. config.pathsep
                                                .. name
                                                .. config.pathsep
                                                .. mname
                                                .. config.pathsep
                                                .. file[1]
                                                .. ":}",
                                            title,
                                        })
                                    end)
                                end
                            end
                        end
                    end
                end

                -- Handles flat entries
                -- If it is a .norg file, but it's not any user generated file.
                -- The match is here to avoid handling files made by the user, like a template file, or
                -- the toc file
                if type == "file" and string.match(name, "%d+-%d+-%d+%.norg") then
                    -- Split yyyy-mm-dd to a table
                    local file = vim.split(name, ".", { plain = true })
                    local parts = vim.split(file[1], "-")

                    -- Convert the parts into numbers
                    for k, v in pairs(parts) do
                        parts[k] = tonumber(v) ---@diagnostic disable-line -- TODO: type error workaround <pysan3>
                    end

                    vim.schedule(function()
                        -- Get the title from the metadata, else, it just defaults to the name of the file
                        local title = get_title(name) or parts[3]

                        -- And insert a new entry that corresponds to the file
                        table.insert(toc_entries, {
                            parts[1],
                            parts[2],
                            parts[3],
                            "{:$"
                                .. workspace_name_for_links
                                .. config.pathsep
                                .. module.config.public.journal_folder
                                .. config.pathsep
                                .. file[1]
                                .. ":}",
                            title,
                        })
                    end)
                end
            end

            vim.schedule(function()
                -- Gets a default format for the entries
                local format = module.config.public.toc_format
                    or function(entries)
                        local months_text = {
                            "January",
                            "February",
                            "March",
                            "April",
                            "May",
                            "June",
                            "July",
                            "August",
                            "September",
                            "October",
                            "November",
                            "December",
                        }
                        -- Convert the entries into a certain format to be written
                        local output = {}
                        local current_year
                        local current_month
                        for _, entry in ipairs(entries) do
                            -- Don't print the year and month if they haven't changed
                            if not current_year or current_year < entry[1] then
                                current_year = entry[1]
                                current_month = nil
                                table.insert(output, "* " .. current_year)
                            end
                            if not current_month or current_month < entry[2] then
                                current_month = entry[2]
                                table.insert(output, "** " .. months_text[current_month])
                            end

                            -- Prints the file link
                            table.insert(output, "   " .. entry[4] .. string.format("[%s]", entry[5]))
                        end

                        return output
                    end

                module.required["core.dirman"].create_file(
                    folder_name .. config.pathsep .. index,
                    workspace or module.required["core.dirman"].get_current_workspace()[1]
                )

                -- The current buffer now must be the toc file, so we set our toc entries there
                vim.api.nvim_buf_set_lines(0, 0, -1, false, format(toc_entries))
                vim.cmd("silent w")
            end)
        end)
    end,

    --- Parses the `range` argument for `:Neorg journal agenda` into an inclusive
    --- `[from, to]` epoch-second pair, relative to `anchor_time` (defaults to now).
    --- Accepted values: `"day"`, `"week"` (Monday-Sunday), `"month"` (calendar month),
    --- or a string of digits `"<N>"` meaning "the N days up to and including `anchor_time`".
    --- Falls back to `module.config.public.agenda_default_range` when `range_arg` is nil.
    ---@param range_arg string?
    ---@param anchor_time number?
    ---@return number? from, number? to
    parse_agenda_range = function(range_arg, anchor_time)
        local range = range_arg or module.config.public.agenda_default_range
        local anchor = os.date("*t", anchor_time or os.time())
        local anchor_start =
            os.time({ year = anchor.year, month = anchor.month, day = anchor.day, hour = 0, min = 0, sec = 0 })
        local day_secs = 24 * 60 * 60

        if range == "day" then
            return anchor_start, anchor_start + day_secs - 1
        elseif range == "week" then
            local offset_from_monday = (anchor.wday + 5) % 7 -- os.date wday: 1=Sun..7=Sat
            local monday = anchor_start - offset_from_monday * day_secs
            return monday, monday + 7 * day_secs - 1
        elseif range == "month" then
            local first = os.time({ year = anchor.year, month = anchor.month, day = 1, hour = 0 })
            local last = os.time({ year = anchor.year, month = anchor.month + 1, day = 1, hour = 0 }) - 1
            return first, last
        elseif range:match("^%d+$") then
            local n = tonumber(range)
            return anchor_start - (n - 1) * day_secs, anchor_start + day_secs - 1
        end

        log.error("[journal.agenda] Invalid range '" .. range .. "'. Expected 'day', 'week', 'month', or an integer.")
        return nil
    end,

    --- Collects every journal entry whose date falls within `[from_time, to_time]`
    --- (both epoch seconds, inclusive), sorted chronologically.
    ---@param from_time number
    ---@param to_time number
    ---@return { year: number, month: number, day: number, relpath: string, abs_path: string, time: number }[]
    get_entries_in_range = function(from_time, to_time)
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local workspace_path = module.required["core.dirman"].get_workspace(workspace)
        local folder_name = module.config.public.journal_folder

        local entries = {}
        walk_journal_entries(workspace_path, folder_name, function(year, month, day, relpath)
            local ok, entry_time = pcall(os.time, { year = year, month = month, day = day, hour = 12 })
            if ok and entry_time >= from_time and entry_time <= to_time then
                table.insert(entries, {
                    year = year,
                    month = month,
                    day = day,
                    relpath = relpath,
                    abs_path = tostring(workspace_path / folder_name / relpath),
                    time = entry_time,
                })
            end
        end)

        table.sort(entries, function(a, b)
            return a.time < b.time
        end)
        return entries
    end,

    --- Reads each entry's body (title + full content, metadata block stripped) and assembles
    --- the flat line list (plus a line->source lookup table) that the agenda buffer renders.
    ---@param entries table[]
    ---@return string[] lines, table<integer, { path: string, row: integer, col: integer }> line_map
    build_agenda_lines = function(entries)
        local lines, line_map = {}, {}
        local paths = vim.tbl_map(function(e)
            return e.abs_path
        end, entries)

        local i = 0
        utils.read_files(paths, function(bufnr, _filename)
            i = i + 1
            local entry = entries[i]
            local meta = ts.get_document_metadata(bufnr)
            local title = meta and meta.title ~= vim.NIL and meta.title or nil
            local date = string.format("%04d-%02d-%02d", entry.year, entry.month, entry.day)

            local heading_fmt = module.config.public.agenda_heading_format
            local heading = heading_fmt and heading_fmt({ entry.year, entry.month, entry.day, title })
                or "* " .. (title and (date .. " - " .. title) or date)

            append_agenda_section(lines, line_map, entry.abs_path, bufnr, heading)
        end)

        return lines, line_map
    end,

    --- Collects every weekly file (see `:Neorg journal week`) whose ISO week overlaps
    --- `[from_time, to_time]` (both epoch seconds, inclusive) *and* already exists on disk,
    --- in chronological order.
    ---@param from_time number
    ---@param to_time number
    ---@return { time: number, relpath: string, abs_path: string }[]
    get_week_entries_in_range = function(from_time, to_time)
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local workspace_path = module.required["core.dirman"].get_workspace(workspace)
        local folder_name = module.config.public.journal_folder

        local entries = {}
        for _, monday in ipairs(get_touched_weeks(from_time, to_time)) do
            local relpath = week_file_relpath(monday)
            local abs_path = tostring(workspace_path / folder_name / relpath)
            if module.required["core.dirman"].file_exists(abs_path) then
                table.insert(entries, { time = monday, relpath = relpath, abs_path = abs_path })
            end
        end
        return entries
    end,

    --- Reads each weekly entry's body and assembles the flat line list (plus a line->source
    --- lookup table) the agenda buffer renders, mirroring `build_agenda_lines`.
    ---@param entries { time: number, relpath: string, abs_path: string }[]
    ---@return string[] lines, table<integer, { path: string, row: integer, col: integer }> line_map
    build_week_lines = function(entries)
        local lines, line_map = {}, {}
        local paths = vim.tbl_map(function(e)
            return e.abs_path
        end, entries)

        local i = 0
        utils.read_files(paths, function(bufnr, _filename)
            i = i + 1
            local entry = entries[i]
            local heading = string.format("* Week %s, %s", os.date("%V", entry.time), os.date("%G", entry.time))
            append_agenda_section(lines, line_map, entry.abs_path, bufnr, heading)
        end)

        return lines, line_map
    end,

    --- Opens the agenda view: a read-only aggregation of every journal entry's full content
    --- within `range_arg` (see `parse_agenda_range`), in chronological order, anchored on
    --- today. The rendered buffer supports `f`/`b` to page forward/backward by one span and
    --- `.` to jump back to today (mirroring Emacs org-agenda). Pass `mode_arg == "qflist"`
    --- to send a one-line-per-entry summary to the quickfix list instead (no paging there).
    ---@param range_arg string?
    ---@param mode_arg string?
    open_agenda = function(range_arg, mode_arg)
        local range_kind = range_arg or module.config.public.agenda_default_range

        if mode_arg == "qflist" then
            local from, to = module.public.parse_agenda_range(range_kind)
            if not from then
                return
            end

            local entries = module.public.get_entries_in_range(from, to)
            if vim.tbl_isempty(entries) then
                log.warn("[journal.agenda] No journal entries found in the selected range.")
                return
            end

            agenda_qflist(entries)
            return
        end

        render_agenda_buffer(range_kind, os.time())
    end,

    --- Moves every unfinished task (status `undone`, `pending`, `on_hold`, or `uncertain`) from
    --- the entry for `time` (default: now) into tomorrow's entry, prepending them there. Leaves
    --- `done` and `cancelled` tasks in place, `recurring` ones too (those reappear on their own
    --- schedule rather than being relocated here), and empty tasks (no text after the marker).
    --- A task with mixed-status children only moves the still-open ones -- its header is
    --- duplicated (once left behind to keep hosting the finished children, once moved to host
    --- the relocated ones) rather than dragging the whole subtree over wholesale.
    ---@param time? number
    rollover_tasks = function(time)
        time = time or os.time()
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local workspace_path = module.required["core.dirman"].get_workspace(workspace)
        local folder_name = module.config.public.journal_folder

        local today_relpath = day_file_relpath(time)
        local today_abs = tostring(workspace_path / folder_name / today_relpath)

        if not module.required["core.dirman"].file_exists(today_abs) then
            log.warn("[journal.rollover] No journal entry found for today; nothing to roll over.")
            return
        end

        local movable_statuses = { undone = true, pending = true, on_hold = true, uncertain = true }
        local function status_ok(status)
            return movable_statuses[status] == true
        end
        local function always_selected()
            return true
        end

        local bufnr, should_cleanup = acquire_buffer(today_abs)
        local roots = build_todo_forest(bufnr)

        local blocks, delete_ranges, moved_root_count = {}, {}, 0
        for _, root in ipairs(roots) do
            local mlines, dranges = split_todo_item(root, bufnr, status_ok, always_selected, false)
            if mlines then
                local content = root.node:field("content")[1]
                local header_text = content and vim.trim(ts.get_node_text(content, bufnr)) or ""
                table.insert(blocks, { header_text = header_text, lines = mlines })
                moved_root_count = moved_root_count + 1
            end
            vim.list_extend(delete_ranges, dranges)
        end

        if vim.tbl_isempty(delete_ranges) then
            log.info("[journal.rollover] No incomplete tasks to roll over.")
            if should_cleanup then
                vim.api.nvim_buf_delete(bufnr, { force = true })
            end
            return
        end

        -- Delete last-to-first so earlier deletions don't shift later ranges.
        table.sort(delete_ranges, function(a, b)
            return a.start_row > b.start_row
        end)
        for _, range in ipairs(delete_ranges) do
            vim.api.nvim_buf_set_lines(bufnr, range.start_row, range.exclusive_end, false, {})
        end

        vim.api.nvim_buf_call(bufnr, function()
            vim.cmd("silent w")
        end)
        if should_cleanup then
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end

        local tomorrow_relpath = day_file_relpath(time + 24 * 60 * 60)
        touch_day_file(tomorrow_relpath, workspace, workspace_path, folder_name)

        local tomorrow_abs = tostring(workspace_path / folder_name / tomorrow_relpath)
        local tbufnr, tshould_cleanup = acquire_buffer(tomorrow_abs)
        insert_task_blocks(tbufnr, blocks)
        vim.api.nvim_buf_call(tbufnr, function()
            vim.cmd("silent w")
        end)
        if tshould_cleanup then
            vim.api.nvim_buf_delete(tbufnr, { force = true })
        end

        log.info(string.format("[journal.rollover] Moved %d task(s) to tomorrow's entry.", moved_root_count))

        if agenda_ui then
            render_agenda_buffer(agenda_ui.range_kind, agenda_ui.anchor_time)
        end
    end,

    --- Opens the persistent, freely-editable file for the current ISO week
    --- (`<journal_folder>/<YYYY>/<MM>/W<WW>.norg`, year/month from that week's Monday),
    --- creating it first if it doesn't exist yet. No template is applied -- unlike day
    --- entries, this is a single ongoing planning/reflection file.
    open_week = function()
        local workspace = module.config.public.workspace or module.required["core.dirman"].get_current_workspace()[1]
        local folder_name = module.config.public.journal_folder
        local relpath = week_file_relpath(os.time())

        module.required["core.dirman"].create_file(folder_name .. config.pathsep .. relpath, workspace)
    end,
}

module.on_event = function(event)
    if event.split_type[1] == "core.neorgcmd" then
        if event.split_type[2] == "journal.tomorrow" then
            module.public.diary_tomorrow()
        elseif event.split_type[2] == "journal.yesterday" then
            module.public.diary_yesterday()
        elseif event.split_type[2] == "journal.custom" then
            if not event.content[1] then
                local calendar = modules.get_module("core.ui.calendar")

                if not calendar then
                    log.error("[ERROR]: `core.ui.calendar` is not loaded! Said module is required for this operation.")
                    return
                end

                calendar.select_date({
                    callback = vim.schedule_wrap(function(osdate)
                        module.public.open_diary(
                            nil,
                            string.format("%04d", osdate.year)
                                .. "-"
                                .. string.format("%02d", osdate.month)
                                .. "-"
                                .. string.format("%02d", osdate.day)
                        )
                    end),
                })
            else
                module.public.open_diary(nil, event.content[1])
            end
        elseif event.split_type[2] == "journal.today" then
            module.public.diary_today()
        elseif event.split_type[2] == "journal.template" then
            module.public.create_template()
        elseif event.split_type[2] == "journal.toc.open" then
            module.public.open_toc()
        elseif event.split_type[2] == "journal.toc.update" then
            module.public.create_toc()
        elseif event.split_type[2] == "journal.agenda" then
            module.public.open_agenda(event.content[1], event.content[2])
        elseif event.split_type[2] == "journal.rollover" then
            module.public.rollover_tasks()
        elseif event.split_type[2] == "journal.week" then
            module.public.open_week()
        end
    end
end

module.events.subscribed = {
    ["core.neorgcmd"] = {
        ["journal.yesterday"] = true,
        ["journal.tomorrow"] = true,
        ["journal.today"] = true,
        ["journal.custom"] = true,
        ["journal.template"] = true,
        ["journal.toc.update"] = true,
        ["journal.toc.open"] = true,
        ["journal.agenda"] = true,
        ["journal.rollover"] = true,
        ["journal.week"] = true,
    },
}

return module
