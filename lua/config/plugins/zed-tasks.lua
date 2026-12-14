-- Zed Tasks: run tasks from `.zed/tasks.json` (and Zed's global tasks.json) inside Neovim.
--
-- Commands:
--   :ZedTasks        Pick and run a task (also works with a range / from visual mode)
--   :ZedTaskLast     Re-run the last task exactly as it was resolved
--   :ZedTaskLast!    Re-run the last task, but re-evaluate variables for the current buffer
--   :ZedTasksEdit    Open (or create) the project's .zed/tasks.json
--
-- Task terminals open in a new tab page by default (see M.config.position).
--
-- Keymaps (see bottom of file): <leader>xr (n/x), <leader>xl, <leader>xL, <leader>xe

local M = {}

M.config = {
    position = "tab", -- "tab" | "bottom" | "right" | "float"
    size = { bottom = 15, right = 80, float = { width = 0.8, height = 0.8 } },
    include_global = true, -- also read Zed's global tasks.json
    start_insert = false, -- enter terminal mode when the task window gets focus
    notify_on_exit = true,
}

local uv = vim.uv or vim.loop
local is_windows = vim.fn.has("win32") == 1

---@type table<string, { buf: integer, job: integer?, running: boolean }>
local terminals = {} -- key: task label
local task_win = nil ---@type integer?
local last = nil ---@type { spec: table, task: table, source: table }?

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function notify(msg, level)
    vim.notify(msg, level or vim.log.levels.INFO, { title = "Zed Tasks" })
end

local function normalize(path)
    return path and vim.fs.normalize(path) or nil
end

local function file_exists(path)
    local stat = path and uv.fs_stat(path)
    return stat ~= nil and stat.type == "file"
end

local function read_file(path)
    local fd = io.open(path, "rb")
    if not fd then return nil end
    local content = fd:read("*a")
    fd:close()
    return content
end

--------------------------------------------------------------------------------
-- JSONC parsing (comments + trailing commas, string-aware)
--------------------------------------------------------------------------------

--- Removes `//` and `/* */` comments as well as trailing commas outside of strings.
---@param text string
---@return string
function M.strip_jsonc(text)
    text = text:gsub("^\239\187\191", "") -- UTF-8 BOM

    -- Pass 1: strip comments
    local out, i, n = {}, 1, #text
    local in_string = false
    while i <= n do
        local c = text:sub(i, i)
        if in_string then
            out[#out + 1] = c
            if c == "\\" then
                out[#out + 1] = text:sub(i + 1, i + 1)
                i = i + 1
            elseif c == '"' then
                in_string = false
            end
            i = i + 1
        else
            local two = text:sub(i, i + 1)
            if c == '"' then
                in_string = true
                out[#out + 1] = c
                i = i + 1
            elseif two == "//" then
                local nl = text:find("\n", i + 2, true)
                i = nl or (n + 1) -- keep the newline itself
            elseif two == "/*" then
                local close = text:find("*/", i + 2, true)
                if not close then error("unterminated block comment") end
                -- keep newlines so decode errors still roughly match the file
                local _, newlines = text:sub(i, close + 1):gsub("\n", "")
                out[#out + 1] = string.rep("\n", newlines)
                i = close + 2
            else
                out[#out + 1] = c
                i = i + 1
            end
        end
    end
    text = table.concat(out)

    -- Pass 2: strip trailing commas
    out, i, n, in_string = {}, 1, #text, false
    while i <= n do
        local c = text:sub(i, i)
        if in_string then
            out[#out + 1] = c
            if c == "\\" then
                out[#out + 1] = text:sub(i + 1, i + 1)
                i = i + 1
            elseif c == '"' then
                in_string = false
            end
        elseif c == '"' then
            in_string = true
            out[#out + 1] = c
        elseif c == "," then
            local next_char = text:match("^%s*(.)", i + 1)
            if next_char ~= "]" and next_char ~= "}" then
                out[#out + 1] = c
            end
        else
            out[#out + 1] = c
        end
        i = i + 1
    end
    return table.concat(out)
end

---@param path string
---@return table[]? tasks
function M.load_tasks_file(path)
    local content = read_file(path)
    if not content then return nil end
    if content:match("^%s*$") then return {} end 

    local ok, result = pcall(function()
        return vim.json.decode(M.strip_jsonc(content), { luanil = { object = true, array = true } })
    end)
    if not ok then
        notify(("Could not parse %s:\n%s"):format(path, tostring(result)), vim.log.levels.ERROR)
        return nil
    end
    if type(result) ~= "table" then
        notify(("%s: expected a JSON array of tasks"):format(path), vim.log.levels.ERROR)
        return nil
    end
    if result.label then result = { result } end -- single task object

    local tasks = {}
    for idx, task in ipairs(result) do
        if type(task) == "table" and type(task.label) == "string" and type(task.command) == "string" then
            tasks[#tasks + 1] = task
        else
            notify(("%s: task #%d is missing 'label' or 'command' and was skipped"):format(path, idx),
                vim.log.levels.WARN)
        end
    end
    return tasks
end

--------------------------------------------------------------------------------
-- Discovery
--------------------------------------------------------------------------------

--- Finds the nearest `.zed/tasks.json` upwards from `start`.
---@return string? tasks_file, string? root
function M.find_local_tasks(start)
    if not start or start == "" then return nil end
    local dirs = { normalize(start) }
    for parent in vim.fs.parents(dirs[1]) do
        dirs[#dirs + 1] = parent
    end
    for _, dir in ipairs(dirs) do
        local candidate = vim.fs.joinpath(dir, ".zed", "tasks.json")
        if file_exists(candidate) then return candidate, dir end
    end
end

function M.global_tasks_path()
    if is_windows then
        local appdata = vim.env.APPDATA
        return appdata and normalize(vim.fs.joinpath(appdata, "Zed", "tasks.json")) or nil
    end
    local xdg = vim.env.XDG_CONFIG_HOME
    local base = (xdg and xdg ~= "") and xdg or vim.fs.joinpath(vim.env.HOME or "~", ".config")
    return normalize(vim.fs.joinpath(base, "zed", "tasks.json"))
end

--------------------------------------------------------------------------------
-- Context & variable substitution
--------------------------------------------------------------------------------

--- Returns the buffer that represents "the current file" (skips terminals, pickers, ...).
local function context_buf()
    local buf = vim.api.nvim_get_current_buf()
    if vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= "" then return buf end
    -- e.g. called from a task terminal: use the most recently used file buffer
    local best, best_used = nil, -1
    for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
        if info.name ~= "" and vim.bo[info.bufnr].buftype == "" and info.lastused > best_used then
            best, best_used = info.bufnr, info.lastused
        end
    end
    return best or buf
end

local function get_visual_selection(opts)
    local ok, lines = pcall(function()
        if opts.visual then
            local mode = vim.fn.mode()
            return vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode })
        end
        -- range command (:'<,'>ZedTasks): use the last visual selection marks
        return vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"), { type = vim.fn.visualmode() })
    end)
    if ok and type(lines) == "table" and #lines > 0 then return table.concat(lines, "\n") end
end

--- Collects the values for all supported $ZED_* variables.
---@param opts { visual?: boolean, range?: boolean }?
---@return table<string, string>
function M.collect_context(opts)
    opts = opts or {}
    local buf = context_buf()
    local name = vim.api.nvim_buf_get_name(buf)
    local is_file = vim.bo[buf].buftype == "" and name ~= ""
    local cwd = normalize(vim.fn.getcwd())

    local vars = {}
    local start_dir = cwd
    if is_file then
        local file = normalize(vim.fn.fnamemodify(name, ":p"))
        vars.ZED_FILE = file
        vars.ZED_FILENAME = vim.fs.basename(file)
        vars.ZED_STEM = vim.fn.fnamemodify(file, ":t:r")
        vars.ZED_DIRNAME = vim.fs.dirname(file)
        start_dir = vars.ZED_DIRNAME
    end

    local tasks_file, root = M.find_local_tasks(start_dir)
    if not tasks_file and start_dir ~= cwd then tasks_file, root = M.find_local_tasks(cwd) end
    if not root then
        root = (is_file and vim.fs.root(buf, { ".git" })) or cwd
    end
    vars.ZED_WORKTREE_ROOT = normalize(root)

    if vars.ZED_FILE then
        local rel = vim.fs.relpath and vim.fs.relpath(vars.ZED_WORKTREE_ROOT, vars.ZED_FILE)
        if rel then vars.ZED_RELATIVE_FILE = rel end
    end

    -- Cursor position of the window showing the context buffer
    local win = vim.fn.bufwinid(buf)
    local cursor = win ~= -1 and vim.api.nvim_win_get_cursor(win) or vim.api.nvim_buf_get_mark(buf, '"')
    if cursor[1] == 0 then cursor = { 1, 0 } end
    vars.ZED_ROW = tostring(cursor[1])
    vars.ZED_COLUMN = tostring(cursor[2] + 1)

    if opts.visual or opts.range then
        vars.ZED_SELECTED_TEXT = get_visual_selection(opts)
    end

    return vars, tasks_file
end

--- Replaces $VAR, ${VAR} and ${VAR:default} for ZED_* variables.
--- Non-ZED variables (e.g. $HOME) are left alone for the shell.
---@return string? result, string? missing_var
function M.substitute(str, vars)
    if type(str) ~= "string" then return str end
    local missing

    local function lookup(var, default)
        local value = vars[var]
        if value == nil then
            if default ~= nil then return default end
            missing = missing or var
            return ""
        end
        return value
    end

    str = str:gsub("%${(ZED_[%w_]+):([^}]*)}", lookup)
    str = str:gsub("%${(ZED_[%w_]+)}", function(var) return lookup(var) end)
    str = str:gsub("%$(ZED_[%w_]+)", function(var) return lookup(var) end)

    if missing then return nil, missing end
    return str
end

--------------------------------------------------------------------------------
-- Shell handling & quoting
--------------------------------------------------------------------------------

local function shell_kind(program)
    local exe = vim.fs.basename(program or vim.o.shell):lower():gsub("%.exe$", "")
    if exe == "cmd" then return "cmd" end
    if exe == "pwsh" or exe == "powershell" then return "pwsh" end
    return "posix"
end

--- Quotes a single argument for the given shell kind.
function M.quote(arg, kind)
    if arg == "" then return kind == "pwsh" and "''" or '""' end
    if arg:match("^[%w%-%._/:=@,+%%\\]+$") then return arg end
    if kind == "pwsh" then
        return "'" .. arg:gsub("'", "''") .. "'"
    elseif kind == "cmd" then
        return '"' .. arg:gsub('"', '""') .. '"'
    end
    return "'" .. arg:gsub("'", [['\'']]) .. "'"
end

--- Builds the job command (string or list) for `jobstart`.
local function build_job_command(spec)
    local shell = spec.shell
    local program, extra_args
    if type(shell) == "table" then
        if shell.program then
            program = shell.program
        elseif shell.with_arguments then
            program = shell.with_arguments.program
            extra_args = shell.with_arguments.args or {}
        end
    end

    local kind = shell_kind(program)
    local parts = { spec.command }
    for _, arg in ipairs(spec.args) do
        parts[#parts + 1] = M.quote(arg, kind)
    end
    local cmdline = table.concat(parts, " ")

    if not program then
        return cmdline, cmdline -- string -> Neovim uses 'shell' / 'shellcmdflag'
    end

    local argv = { program }
    if extra_args then
        vim.list_extend(argv, extra_args)
    else
        local flag = ({ cmd = "/C", pwsh = "-Command", posix = "-c" })[kind]
        argv[#argv + 1] = flag
        if kind == "pwsh" then table.insert(argv, 2, "-NoProfile") end
    end
    argv[#argv + 1] = cmdline
    return argv, cmdline
end

--------------------------------------------------------------------------------
-- Task resolution
--------------------------------------------------------------------------------

--- Turns a raw Zed task into a runnable spec with all variables substituted.
---@return table? spec, string? err
function M.resolve(task, vars)
    local function sub(value, field)
        local result, missing = M.substitute(value, vars)
        if not result then
            error(("variable $%s (in '%s') is not available"):format(missing, field), 0)
        end
        return result
    end

    local ok, spec = pcall(function()
        local s = {
            label = task.label,
            command = sub(task.command, "command"),
            args = {},
            env = {},
            reveal = task.reveal or "always",
            hide = task.hide or "never",
            use_new_terminal = task.use_new_terminal == true,
            allow_concurrent_runs = task.allow_concurrent_runs == true,
            shell = task.shell,
        }
        for _, arg in ipairs(task.args or {}) do
            s.args[#s.args + 1] = sub(tostring(arg), "args")
        end

        -- Zed also exposes the variables as environment variables
        for k, v in pairs(vars) do
            s.env[k] = v
        end
        for k, v in pairs(task.env or {}) do
            s.env[k] = sub(tostring(v), "env." .. k)
        end

        local cwd = task.cwd and sub(task.cwd, "cwd") or vars.ZED_WORKTREE_ROOT
        if cwd and cwd ~= "" then
            cwd = vim.fn.expand(cwd)
            if not (cwd:match("^/") or cwd:match("^%a:[/\\]") or cwd:match("^\\\\")) then
                cwd = vim.fs.joinpath(vars.ZED_WORKTREE_ROOT, cwd)
            end
            s.cwd = normalize(cwd)
        end
        s.cmd, s.cmdline = build_job_command(s)
        return s
    end)

    if not ok then return nil, spec end
    if spec.cwd and vim.fn.isdirectory(spec.cwd) == 0 then
        return nil, ("cwd does not exist: %s"):format(spec.cwd)
    end
    return spec
end

--------------------------------------------------------------------------------
-- Terminal runner
--------------------------------------------------------------------------------

local function open_window(buf)
    local pos = M.config.position
    if pos == "tab" then
        -- every task gets its own tab page (opened right after the current one)
        vim.cmd("tab sbuffer " .. buf)
        local win = vim.api.nvim_get_current_win()
        vim.wo[win].number = false
        vim.wo[win].relativenumber = false
        vim.wo[win].signcolumn = "no"
        return win
    end

    if task_win and vim.api.nvim_win_is_valid(task_win) then
        vim.api.nvim_win_set_buf(task_win, buf)
        return task_win
    end

    if pos == "float" then
        local w = math.floor(vim.o.columns * M.config.size.float.width)
        local h = math.floor(vim.o.lines * M.config.size.float.height)
        task_win = vim.api.nvim_open_win(buf, true, {
            relative = "editor",
            width = w,
            height = h,
            col = math.floor((vim.o.columns - w) / 2),
            row = math.floor((vim.o.lines - h) / 2) - 1,
            border = "rounded",
            title = " Zed Task ",
            title_pos = "center",
        })
    else
        vim.cmd(pos == "right" and "botright vsplit" or "botright split")
        task_win = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_buf(task_win, buf)
        if pos == "right" then
            vim.api.nvim_win_set_width(task_win, M.config.size.right)
        else
            vim.api.nvim_win_set_height(task_win, M.config.size.bottom)
        end
    end
    vim.wo[task_win].number = false
    vim.wo[task_win].relativenumber = false
    vim.wo[task_win].signcolumn = "no"
    return task_win
end

local function close_windows_of(buf)
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        if #vim.api.nvim_list_wins() > 1 then
            pcall(vim.api.nvim_win_close, win, false)
        end
    end
end

local function reveal(buf, focus)
    local prev = vim.api.nvim_get_current_win()
    local win = vim.fn.win_findbuf(buf)[1] or open_window(buf)
    if focus then
        vim.api.nvim_set_current_win(win)
        if M.config.start_insert then vim.cmd.startinsert() end
    elseif vim.api.nvim_win_is_valid(prev) then
        vim.api.nvim_set_current_win(prev)
    end
    return win
end

local function start_job(spec, buf)
    local opts = {
        term = true,
        cwd = spec.cwd,
        env = spec.env,
        on_exit = function(job_id, code)
            local entry = terminals[spec.label]
            if entry and entry.job == job_id then entry.running = false end
            vim.schedule(function()
                if M.config.notify_on_exit then
                    notify(("'%s' finished with exit code %d"):format(spec.label, code),
                        code == 0 and vim.log.levels.INFO or vim.log.levels.WARN)
                end
                if not vim.api.nvim_buf_is_valid(buf) then return end
                if spec.hide == "always" or (spec.hide == "on_success" and code == 0) then
                    close_windows_of(buf)
                end
            end)
        end,
    }

    local job
    vim.api.nvim_buf_call(buf, function()
        if vim.fn.has("nvim-0.11") == 1 then
            job = vim.fn.jobstart(spec.cmd, opts)
        else
            opts.term = nil
            job = vim.fn.termopen(spec.cmd, opts)
        end
    end)
    return job
end

--- Runs an already resolved task spec.
function M.run_spec(spec)
    local existing = terminals[spec.label]
    if existing and not vim.api.nvim_buf_is_valid(existing.buf) then
        existing, terminals[spec.label] = nil, nil
    end

    if existing and existing.running and not spec.allow_concurrent_runs then
        notify(("'%s' is still running (allow_concurrent_runs = false)"):format(spec.label),
            vim.log.levels.WARN)
        reveal(existing.buf, true)
        return
    end

    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "hide"

    local focus = spec.reveal == "always"
    local prev_win = vim.api.nvim_get_current_win()
    local win
    if spec.reveal ~= "never" then
        -- re-use the window/tab of the previous run of this task (in any tab page),
        -- unless the task asks for a new terminal
        local old_win = existing and not spec.use_new_terminal and vim.fn.win_findbuf(existing.buf)[1]
        if old_win then
            vim.api.nvim_win_set_buf(old_win, buf)
            win = old_win
        else
            win = open_window(buf)
        end
    end

    local job = start_job(spec, buf)
    if not job or job <= 0 then
        notify(("Failed to start '%s': %s"):format(spec.label, spec.cmdline), vim.log.levels.ERROR)
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
        return
    end

    pcall(vim.api.nvim_buf_set_name, buf, ("zed-task://%d/%s"):format(job, spec.label))
    vim.b[buf].zed_task = spec.label

    -- Replace the previous terminal of this task unless a new one is requested
    if existing and not spec.use_new_terminal and not existing.running then
        pcall(vim.api.nvim_buf_delete, existing.buf, { force = true })
    end
    terminals[spec.label] = { buf = buf, job = job, running = true }

    if win and vim.api.nvim_win_is_valid(win) then
        -- keep following the output
        vim.api.nvim_win_call(win, function() vim.cmd("normal! G") end)
        if focus then
            vim.api.nvim_set_current_win(win)
            if M.config.start_insert then vim.cmd.startinsert() end
        elseif vim.api.nvim_win_is_valid(prev_win) then
            vim.api.nvim_set_current_win(prev_win)
        end
    end
    return buf, job
end

--------------------------------------------------------------------------------
-- Task listing & picker
--------------------------------------------------------------------------------

--- Returns all tasks (local first, then global) together with the context vars.
function M.list(opts)
    local vars, local_file = M.collect_context(opts)
    local items, failed = {}, false

    if local_file then
        local tasks = M.load_tasks_file(local_file)
        failed = tasks == nil
        for _, task in ipairs(tasks or {}) do
            items[#items + 1] = { task = task, source = "local", file = local_file }
        end
    end
    if M.config.include_global then
        local global_file = M.global_tasks_path()
        if global_file and file_exists(global_file) then
            for _, task in ipairs(M.load_tasks_file(global_file) or {}) do
                items[#items + 1] = { task = task, source = "global", file = global_file }
            end
        end
    end
    return items, vars, local_file, failed
end

local function run_item(item, vars)
    local spec, err = M.resolve(item.task, vars)
    if not spec then
        notify(("Cannot run '%s': %s"):format(item.task.label, err), vim.log.levels.ERROR)
        return
    end
    last = { spec = spec, task = item.task, source = item }
    M.run_spec(spec)
end

local function preview_lines(item, vars)
    local spec, err = M.resolve(item.task, vars)
    local lines = {
        "Label:   " .. item.task.label,
        "Source:  " .. item.source .. "  (" .. item.file .. ")",
        "",
    }
    if not spec then
        vim.list_extend(lines, { "⚠ " .. tostring(err), "", "Raw command: " .. item.task.command })
        return lines
    end
    vim.list_extend(lines, {
        "Command: " .. spec.cmdline,
        "Cwd:     " .. (spec.cwd or "-"),
        ("Reveal:  %s   Hide: %s"):format(spec.reveal, spec.hide),
        ("New terminal: %s   Concurrent runs: %s"):format(
            tostring(spec.use_new_terminal), tostring(spec.allow_concurrent_runs)),
    })
    if item.task.env and next(item.task.env) then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "Env:"
        local keys = vim.tbl_keys(item.task.env)
        table.sort(keys)
        for _, k in ipairs(keys) do
            lines[#lines + 1] = ("  %s=%s"):format(k, spec.env[k])
        end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Raw task:"
    vim.list_extend(lines, vim.split(vim.inspect(item.task), "\n"))
    return lines
end

local function telescope_pick(items, vars)
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local previewers = require("telescope.previewers")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")

    pickers.new({}, {
        prompt_title = "Zed Tasks",
        finder = finders.new_table({
            results = items,
            entry_maker = function(item)
                local display = item.task.label .. (item.source == "global" and "  (global)" or "")
                return { value = item, display = display, ordinal = item.task.label .. " " .. item.task.command }
            end,
        }),
        sorter = conf.generic_sorter({}),
        previewer = previewers.new_buffer_previewer({
            title = "Task",
            define_preview = function(self, entry)
                vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, preview_lines(entry.value, vars))
            end,
        }),
        attach_mappings = function(prompt_bufnr)
            actions.select_default:replace(function()
                local entry = action_state.get_selected_entry()
                actions.close(prompt_bufnr)
                if entry then run_item(entry.value, vars) end
            end)
            return true
        end,
    }):find()
end

--- Opens the task picker.
---@param opts { visual?: boolean, range?: boolean, ui?: "telescope"|"select" }?
function M.pick(opts)
    opts = opts or {}
    local items, vars, local_file, failed = M.list(opts)
    if #items == 0 then
        if failed then
            return -- parse error was already reported
        elseif local_file then
            notify("No tasks defined in " .. local_file, vim.log.levels.WARN)
        else
            notify("No .zed/tasks.json found (searched upwards from the current file and cwd)",
                vim.log.levels.WARN)
        end
        return
    end

    if opts.visual then
        -- leave visual mode so the picker starts cleanly
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    end

    local has_telescope = pcall(require, "telescope")
    if opts.ui ~= "select" and has_telescope then
        telescope_pick(items, vars)
        return
    end

    vim.ui.select(items, {
        prompt = "Zed Tasks",
        format_item = function(item)
            return item.task.label .. (item.source == "global" and " (global)" or "")
        end,
    }, function(item)
        if item then run_item(item, vars) end
    end)
end

--- Re-runs the last task. With `reevaluate`, variables are resolved again for the current buffer.
function M.run_last(reevaluate)
    if not last then
        notify("No task has been run yet", vim.log.levels.WARN)
        return
    end
    if reevaluate then
        local vars = M.collect_context()
        run_item(last.source, vars)
    else
        M.run_spec(last.spec)
    end
end

--- Runs a task by its label (useful for custom keymaps).
function M.run(label, opts)
    local items, vars = M.list(opts)
    for _, item in ipairs(items) do
        if item.task.label == label then return run_item(item, vars) end
    end
    notify(("Task '%s' not found"):format(label), vim.log.levels.WARN)
end

local template = [[
// Zed tasks – https://zed.dev/docs/tasks
[
  {
    "label": "Run current file",
    "command": "echo",
    "args": ["$ZED_FILE"],
    // "cwd": "$ZED_WORKTREE_ROOT",
    // "env": { "FOO": "bar" },
    // "reveal": "always",   // "always" | "no_focus" | "never"
    // "hide": "never",      // "never" | "always" | "on_success"
    "use_new_terminal": false,
    "allow_concurrent_runs": false,
  },
]
]]

--- Opens the local .zed/tasks.json (offers to create one in the project root).
function M.edit()
    local vars, local_file = M.collect_context()
    if local_file then
        vim.cmd.edit(vim.fn.fnameescape(local_file))
        return
    end
    local target = vim.fs.joinpath(vars.ZED_WORKTREE_ROOT, ".zed", "tasks.json")
    vim.ui.select({ "Yes", "No" }, { prompt = "Create " .. target .. "?" }, function(choice)
        if choice ~= "Yes" then return end
        vim.fn.mkdir(vim.fs.dirname(target), "p")
        local fd = assert(io.open(target, "w"))
        fd:write(template)
        fd:close()
        vim.cmd.edit(vim.fn.fnameescape(target))
    end)
end

--------------------------------------------------------------------------------
-- Setup: commands & keymaps
--------------------------------------------------------------------------------

function M.setup(opts)
    M.config = vim.tbl_deep_extend("force", M.config, opts or {})

    vim.api.nvim_create_user_command("ZedTasks", function(cmd)
        M.pick({ range = cmd.range > 0 })
    end, { range = true, desc = "Pick and run a task from .zed/tasks.json" })

    vim.api.nvim_create_user_command("ZedTaskLast", function(cmd)
        M.run_last(cmd.bang)
    end, { bang = true, desc = "Re-run the last Zed task (! = re-evaluate variables)" })

    vim.api.nvim_create_user_command("ZedTasksEdit", M.edit, { desc = "Open .zed/tasks.json" })

    vim.keymap.set("n", "<leader>xr", function() M.pick() end, { desc = "Run Zed task" })
    vim.keymap.set("x", "<leader>xr", function() M.pick({ visual = true }) end,
        { desc = "Run Zed task (with selection)" })
    vim.keymap.set("n", "<leader>xl", function() M.run_last(false) end, { desc = "Re-run last Zed task" })
    vim.keymap.set("n", "<leader>xL", function() M.run_last(true) end,
        { desc = "Re-run last Zed task (re-evaluate)" })
    vim.keymap.set("n", "<leader>xe", M.edit, { desc = "Edit .zed/tasks.json" })

    local ok, wk = pcall(require, "which-key")
    if ok then wk.add({ { "<leader>x", group = "Tasks (Zed)" } }) end
end

M.setup()

return M
