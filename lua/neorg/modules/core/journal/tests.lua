local tests = require("neorg.tests")
local Path = require("pathlib")
local pathsep = require("neorg.core").config.pathsep

describe("core.journal tests", function()
    local journal = tests
        .neorg_with("core.journal", {
            strategy = "nested",
        }).modules
        .get_module("core.journal")

    local ws_path = Path.cwd() / "journal"

    local function write_file(relpath, content)
        local path = ws_path / relpath
        vim.fn.mkdir(tostring(path:parent()), "p")
        vim.fn.writefile(vim.split(content or "", "\n"), tostring(path))
    end

    describe("get_entries_in_range", function()
        after_each(function()
            vim.fn.delete(ws_path:tostring(), "rf")
        end)

        it("finds entries laid out with the nested strategy", function()
            write_file("2026/08/01.norg", "* Day one")
            write_file("2026/08/09.norg", "* Day nine")
            write_file("2025/12/31.norg", "* Last year")

            local entries = journal.get_entries_in_range(0, os.time() + 1e10)

            local relpaths = vim.tbl_map(function(e)
                return e.relpath
            end, entries)
            table.sort(relpaths)

            assert.same({
                "2025" .. pathsep .. "12" .. pathsep .. "31.norg",
                "2026" .. pathsep .. "08" .. pathsep .. "01.norg",
                "2026" .. pathsep .. "08" .. pathsep .. "09.norg",
            }, relpaths)
        end)

        it("finds entries laid out with the flat strategy", function()
            write_file("2026-08-01.norg", "* Day one")
            write_file("2026-08-09.norg", "* Day nine")

            local entries = journal.get_entries_in_range(0, os.time() + 1e10)

            local relpaths = vim.tbl_map(function(e)
                return e.relpath
            end, entries)
            table.sort(relpaths)

            assert.same({ "2026-08-01.norg", "2026-08-09.norg" }, relpaths)
        end)

        it("ignores non-date files", function()
            write_file("template.norg", "* Template")
            write_file("toc.norg", "* Table of contents")
            write_file("2026/08/01.norg", "* Day one")

            local entries = journal.get_entries_in_range(0, os.time() + 1e10)

            assert.equal(1, #entries)
            assert.equal("2026" .. pathsep .. "08" .. pathsep .. "01.norg", entries[1].relpath)
        end)

        it("excludes entries outside the given range", function()
            write_file("2020/01/01.norg", "* Old entry")
            write_file("2026/08/01.norg", "* Recent entry")

            local from = os.time({ year = 2026, month = 1, day = 1 })
            local to = os.time({ year = 2026, month = 12, day = 31 })
            local entries = journal.get_entries_in_range(from, to)

            assert.equal(1, #entries)
            assert.equal(2026, entries[1].year)
        end)
    end)

    describe("parse_agenda_range", function()
        it("computes 'day' as just today", function()
            local from, to = journal.parse_agenda_range("day")
            assert.equal(os.date("*t", from).day, os.date("*t").day)
            assert.equal(to - from, 24 * 60 * 60 - 1)
        end)

        it("computes 'week' as a 7-day span containing today", function()
            local from, to = journal.parse_agenda_range("week")
            local now = os.time()
            assert.is_true(from <= now)
            assert.is_true(now <= to)
            assert.equal(to - from, 7 * 24 * 60 * 60 - 1)
        end)

        it("computes 'month' as the full current calendar month", function()
            local from, to = journal.parse_agenda_range("month")
            local now = os.date("*t")
            assert.equal(1, os.date("*t", from).day)
            assert.equal(now.month, os.date("*t", from).month)
            assert.equal(now.month, os.date("*t", to).month)
        end)

        it("computes '<N>' as the last N days including today", function()
            local from, to = journal.parse_agenda_range("3")
            assert.equal(to - from, 3 * 24 * 60 * 60 - 1)
        end)

        it("falls back to agenda_default_range when no range is given", function()
            local from_default, to_default = journal.parse_agenda_range(nil)
            local from_week, to_week = journal.parse_agenda_range("week")
            assert.equal(from_week, from_default)
            assert.equal(to_week, to_default)
        end)

        it("returns nil for an invalid range", function()
            local from = journal.parse_agenda_range("bogus")
            assert.is_nil(from)
        end)
    end)

    describe("build_agenda_lines", function()
        after_each(function()
            vim.fn.delete(ws_path:tostring(), "rf")
        end)

        it("produces heading + body + blank-line structure for a small fixture", function()
            write_file(
                "2026/08/01.norg",
                table.concat({
                    "@document.meta",
                    "title: First Entry",
                    "@end",
                    "",
                    "Some body text.",
                }, "\n")
            )
            write_file("2026/08/02.norg", "No metadata here.")

            local entries = journal.get_entries_in_range(0, os.time() + 1e10)
            local lines, line_map = journal.build_agenda_lines(entries)

            assert.equal("* 2026-08-01 - First Entry", lines[1])
            assert.equal("", lines[2])
            assert.equal("Some body text.", lines[3])
            assert.equal("", lines[4])

            -- second entry has no metadata, so the heading is just the date, no filename
            local second_heading_index
            for i, line in ipairs(lines) do
                if line:match("^%* 2026%-08%-02") then
                    second_heading_index = i
                    break
                end
            end
            assert.is_not_nil(second_heading_index)
            assert.equal("* 2026-08-02", lines[second_heading_index])

            assert.is_not_nil(line_map[1])
            assert.matches("2026" .. pathsep .. "08" .. pathsep .. "01%.norg$", line_map[1].path)
        end)
    end)

    describe("get_week_entries_in_range / build_week_lines", function()
        after_each(function()
            vim.fn.delete(ws_path:tostring(), "rf")
        end)

        it("only includes weekly files that already exist, at the nested year/month path", function()
            -- 2026-08-03 is a Monday; that ISO week is W32.
            write_file("2026/08/W32.norg", "Weekly plan for the week.")

            local from = os.time({ year = 2026, month = 8, day = 3 })
            local to = os.time({ year = 2026, month = 8, day = 9 })
            local entries = journal.get_week_entries_in_range(from, to)

            assert.equal(1, #entries)
            assert.matches("2026" .. pathsep .. "08" .. pathsep .. "W32%.norg$", entries[1].relpath)

            local lines, line_map = journal.build_week_lines(entries)
            assert.equal("* Week 32, 2026", lines[1])
            assert.equal("", lines[2])
            assert.equal("Weekly plan for the week.", lines[3])
            assert.is_not_nil(line_map[1])
        end)

        it("returns nothing when no weekly file exists for the range", function()
            local from = os.time({ year = 2026, month = 8, day = 3 })
            local to = os.time({ year = 2026, month = 8, day = 9 })
            assert.same({}, journal.get_week_entries_in_range(from, to))
        end)
    end)

    describe("rollover_tasks", function()
        after_each(function()
            vim.fn.delete(ws_path:tostring(), "rf")
        end)

        local today = os.time({ year = 2026, month = 8, day = 1, hour = 12 })
        local today_relpath = "2026" .. pathsep .. "08" .. pathsep .. "01.norg"
        local tomorrow_relpath = "2026" .. pathsep .. "08" .. pathsep .. "02.norg"

        it("moves undone/pending/on_hold/uncertain tasks to tomorrow, including nested children", function()
            write_file(
                today_relpath,
                table.concat({
                    "- ( ) undone task",
                    "- (x) done task",
                    "- (-) pending task",
                    "-- ( ) nested child",
                    "- (=) on hold task",
                    "- (_) cancelled task",
                    "- (+) recurring task",
                    "- (?) uncertain task",
                }, "\n")
            )

            journal.rollover_tasks(today)

            local today_text = table.concat(vim.fn.readfile(tostring(ws_path / today_relpath)), "\n")
            assert.is_nil(today_text:match("undone task"))
            assert.is_nil(today_text:match("pending task"))
            assert.is_nil(today_text:match("on hold task"))
            assert.is_nil(today_text:match("uncertain task"))
            assert.is_not_nil(today_text:match("done task"))
            assert.is_not_nil(today_text:match("cancelled task"))
            assert.is_not_nil(today_text:match("recurring task"))

            local tomorrow_text = table.concat(vim.fn.readfile(tostring(ws_path / tomorrow_relpath)), "\n")
            assert.is_not_nil(tomorrow_text:match("undone task"))
            assert.is_not_nil(tomorrow_text:match("pending task"))
            assert.is_not_nil(tomorrow_text:match("nested child"))
            assert.is_not_nil(tomorrow_text:match("on hold task"))
            assert.is_not_nil(tomorrow_text:match("uncertain task"))
        end)

        it("prepends after an existing @document.meta block without clobbering it", function()
            write_file(today_relpath, "- ( ) leftover task")
            write_file(
                tomorrow_relpath,
                table.concat({
                    "@document.meta",
                    "title: Day two",
                    "@end",
                    "",
                    "Existing content.",
                }, "\n")
            )

            journal.rollover_tasks(today)

            local text = table.concat(vim.fn.readfile(tostring(ws_path / tomorrow_relpath)), "\n")
            assert.is_not_nil(text:match("title: Day two"))
            assert.is_not_nil(text:match("leftover task"))
            assert.is_not_nil(text:match("Existing content%."))
            assert.is_true(text:find("leftover task") < text:find("Existing content"))
        end)

        it("no-ops when today has no entry", function()
            journal.rollover_tasks(today)
            assert.equal(0, vim.fn.filereadable(tostring(ws_path / tomorrow_relpath)))
        end)

        it("no-ops when today has zero incomplete tasks", function()
            write_file(today_relpath, "- (x) done task\n- (_) cancelled task")

            journal.rollover_tasks(today)

            assert.equal(0, vim.fn.filereadable(tostring(ws_path / tomorrow_relpath)))
        end)

        it("splits a task with mixed-status children, duplicating the parent on both sides", function()
            write_file(
                today_relpath,
                table.concat({
                    "- (-) AI Class",
                    "-- (x) Watch lecture",
                    "-- ( ) Read textbook",
                }, "\n")
            )

            journal.rollover_tasks(today)

            local today_text = table.concat(vim.fn.readfile(tostring(ws_path / today_relpath)), "\n")
            assert.is_not_nil(today_text:match("AI Class"))
            assert.is_not_nil(today_text:match("Watch lecture"))
            assert.is_nil(today_text:match("Read textbook"))

            local tomorrow_text = table.concat(vim.fn.readfile(tostring(ws_path / tomorrow_relpath)), "\n")
            assert.is_not_nil(tomorrow_text:match("AI Class"))
            assert.is_nil(tomorrow_text:match("Watch lecture"))
            assert.is_not_nil(tomorrow_text:match("Read textbook"))
        end)

        it("merges into an already-existing same-named parent instead of duplicating it", function()
            write_file(today_relpath, table.concat({ "- (-) AI Class", "-- ( ) Watch other lecture 2" }, "\n"))
            journal.rollover_tasks(today)

            -- A second, separate rollover moving another child of the same-named parent.
            write_file(today_relpath, table.concat({ "- (-) AI Class", "-- ( ) Watch other lecture 3" }, "\n"))
            journal.rollover_tasks(today)

            local tomorrow_lines = vim.fn.readfile(tostring(ws_path / tomorrow_relpath))
            local ai_class_count = 0
            for _, line in ipairs(tomorrow_lines) do
                if vim.trim(line) == "- (-) AI Class" then
                    ai_class_count = ai_class_count + 1
                end
            end
            assert.equal(1, ai_class_count)

            local tomorrow_text = table.concat(tomorrow_lines, "\n")
            assert.is_not_nil(tomorrow_text:match("Watch other lecture 2"))
            assert.is_not_nil(tomorrow_text:match("Watch other lecture 3"))
        end)

        it("leaves empty tasks (no text after the marker) in place", function()
            write_file(today_relpath, "- ( ) real task\n- ( )\n- ( ) ")

            journal.rollover_tasks(today)

            local today_lines = vim.fn.readfile(tostring(ws_path / today_relpath))
            local empty_count = 0
            for _, line in ipairs(today_lines) do
                if vim.trim(line) == "- ( )" then
                    empty_count = empty_count + 1
                end
            end
            assert.equal(2, empty_count)

            local tomorrow_text = table.concat(vim.fn.readfile(tostring(ws_path / tomorrow_relpath)), "\n")
            assert.is_not_nil(tomorrow_text:match("real task"))
            local tomorrow_empty_count = 0
            for _, line in ipairs(vim.split(tomorrow_text, "\n")) do
                if vim.trim(line) == "- ( )" then
                    tomorrow_empty_count = tomorrow_empty_count + 1
                end
            end
            assert.equal(0, tomorrow_empty_count)
        end)
    end)

    describe("open_week", function()
        -- Mirrors the module's own Monday-normalized `week_file_relpath`, so this stays
        -- correct regardless of which day of the week the test runs on.
        local function expected_week_relpath()
            local now = os.time()
            local a = os.date("*t", now)
            local day_start = os.time({ year = a.year, month = a.month, day = a.day, hour = 0, min = 0, sec = 0 })
            local offset_from_monday = (a.wday + 5) % 7
            local monday = day_start - offset_from_monday * 24 * 60 * 60 + 12 * 60 * 60
            return os.date("%Y" .. pathsep .. "%m" .. pathsep .. "W%V.norg", monday)
        end

        local relpath = expected_week_relpath()

        after_each(function()
            vim.fn.delete(ws_path:tostring(), "rf")
        end)

        it("creates a fresh file at the expected ISO-week path", function()
            journal.open_week()
            assert.equal(1, vim.fn.filereadable(tostring(ws_path / relpath)))
        end)

        it("reopening an existing week file doesn't clobber its content", function()
            local path = ws_path / relpath
            vim.fn.mkdir(tostring(path:parent()), "p")
            vim.fn.writefile({ "Some existing weekly notes." }, tostring(path))

            journal.open_week()

            assert.same({ "Some existing weekly notes." }, vim.fn.readfile(tostring(path)))
        end)
    end)
end)
