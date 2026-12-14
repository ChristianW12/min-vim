local map = vim.keymap.set

-- =========================
-- General Mappings
-- =========================
-- Buffer Navigation
map("n", "L", ":bnext<CR>", { desc = "Next buffer", silent = true })
map("n", "H", ":bprevious<CR>", { desc = "Previous buffer", silent = true })
map("n", "<leader>bd", ":bd<CR>", { desc = "Close buffer", silent = true })
map("n", "<leader>bD", ":bd!<CR>", { desc = "Force close buffer", silent = true })

-- Horizontal scrolling
map("n", "+", "10zl", { desc = "Scroll right and center cursor" })
map("n", "ü", "10zh", { desc = "Scroll left and center cursor" })

-- Search
map("n", "<ESC>", ":nohl<CR>", { desc = "Remove search highlight", silent = true })

-- Copy colorscheme to clipboard
map("n", "<leader>cth", function()
    local name = vim.g.colors_name or vim.cmd("colorscheme")
    vim.fn.setreg("+", name)
    print("Theme '" .. name .. "' copied to clipboard!")
end, { desc = "Copy current colorscheme name to clipboard" })

-- =========================
-- Explorer 
-- =========================
map("n", "<leader>e", function()
    require("neo-tree.command").execute({
        toggle = true,
        source = "filesystem",
        position = "left",
        dir = vim.fn.getcwd(),
    })
end, { desc = "Toggle Explorer", silent = true })

map("n", "<leader>fe", function()
    require("neo-tree.command").execute({
        action = "focus",
        source = "filesystem",
        position = "left",
        dir = vim.fn.getcwd(),
    })
end, { desc = "Focus Explorer", silent = true })

map("n", "<leader>E", function()
    require("neo-tree.command").execute({
        source = "filesystem",
        position = "float",
        dir = vim.fn.getcwd(),
    })
end, { desc = "Floating Explorer", silent = true })

-- =========================
-- Telescope keymaps (formerly in lazy keys={})
-- =========================
map("n", "<leader>ff", "<cmd>Telescope find_files<cr>", { desc = "Find Files" })
map("n", "<leader>fg", "<cmd>Telescope live_grep<cr>", { desc = "Search Text (Grep)" })
map("n", "<leader>fb", "<cmd>Telescope buffers<cr>", { desc = "Search Open Buffers" })
map("n", "<leader>fh", "<cmd>Telescope help_tags<cr>", { desc = "Search Neovim Help" })
map("n", "<leader>fr", "<cmd>Telescope lsp_references<cr>", { desc = "Search LSP References" })
map("n", "<leader>so", "<cmd>Telescope lsp_document_symbols<cr>", { desc = "Search LSP Symbols" })

-- Find config files (cross-platform)
map("n", "<leader>fc", function()
    require("telescope.builtin").find_files({
        search_dirs = {
            vim.fn.stdpath("config"),
            vim.fs.joinpath(vim.fn.expand("~"), ".contacts.md"),
        },
    })
end, { desc = "Find Config Files" })

map("n", "<leader>TH", "<cmd>Telescope colorscheme enable_preview=true<cr>", { desc = "Colorscheme Preview" })

-- Git Telescope Pickers
map("n", "<leader>ghc", "<cmd>Telescope git_commits<cr>", { desc = "Git Commits" })

-- Open file externally (cross-platform)
map("n", "<leader>oe", function()
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")

    require("telescope.builtin").find_files({
        prompt_title = "Open File Externally",
        attach_mappings = function(prompt_bufnr, _)
            actions.select_default:replace(function()
                local selection = action_state.get_selected_entry()
                actions.close(prompt_bufnr)

                if not selection then
                    return
                end

                local file_path = selection.path or selection.filename or selection.value or selection[1]
                local full_path = vim.fs.normalize(vim.fn.fnamemodify(file_path, ":p"))

                if vim.ui.open then
                    local _, err = vim.ui.open(full_path)
                    if not err then
                        return
                    end
                end

                if vim.fn.has("win32") == 1 then
                    vim.fn.jobstart({ "cmd.exe", "/c", "start", "", full_path }, { detach = true })
                elseif vim.fn.has("mac") == 1 then
                    vim.fn.jobstart({ "open", full_path }, { detach = true })
                elseif vim.fn.executable("wslview") == 1 then
                    vim.fn.jobstart({ "wslview", full_path }, { detach = true })
                else
                    vim.fn.jobstart({ "xdg-open", full_path }, { detach = true })
                end
            end)
            return true
        end,
    })
end, { desc = "Search and Open File Externally" })

-- =========================
-- Mail Contacts (Telescope Custom Picker) NOTE: currently not in use since im not using aerc as an email client
-- =========================
map("n", "<leader>mc", function()
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")

    local contacts_file = vim.fn.expand("~/.contacts.md")
    local contacts = {}
    local file = io.open(contacts_file, "r")
    if not file then
        print("Contacts file not found: " .. contacts_file)
        return
    end
    for line in file:lines() do
        if line:match("%S") then
            table.insert(contacts, line)
        end
    end
    file:close()

    pickers.new({}, {
        prompt_title = "Mail Contacts",
        finder = finders.new_table({ results = contacts }),
        sorter = conf.generic_sorter({}),
        attach_mappings = function(prompt_bufnr, _)
            actions.select_default:replace(function()
                actions.close(prompt_bufnr)
                local selection = action_state.get_selected_entry()
                if selection then
                    vim.api.nvim_put({ selection.value }, "c", false, true)
                end
            end)
            return true
        end,
    }):find()
end, { desc = "Insert Mail Contacts" })

-- =========================
-- Git workflow keymaps
-- =========================
map("n", "<leader>gs", "<cmd>Git<cr>", { desc = "Git Status" })
map("n", "<leader>gc", "<cmd>Git commit<cr>", { desc = "Git Commit" })
map("n", "<leader>gac", "<cmd>Git commit --amend<cr>", { desc = "Git Commit Amend" })
map("n", "<leader>gP", "<cmd>Git push<cr>", { desc = "Git Push" })
map("n", "<leader>gp", "<cmd>Git pull<cr>", { desc = "Git Pull" })
map("n", "<leader>gm", function()
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    require("telescope.builtin").git_branches({
        attach_mappings = function(prompt_bufnr, _)
            actions.select_default:replace(function()
                actions.close(prompt_bufnr)
                local selection = action_state.get_selected_entry()
                if selection then
                    vim.cmd("Git merge " .. selection.value)
                end
            end)
            return true
        end,
    })
end, { desc = "Git Merge (select branch)" })

-- =========================
-- LazyGit Keymaps
-- =========================
map("n", "<leader>lg", "<cmd>LazyGit<cr>", { desc = "LazyGit" })
map("n", "<leader>lf", "<cmd>LazyGitCurrentFile<cr>", { desc = "LazyGit Current File" })

-- =========================
-- Diffview Keymaps
-- =========================
map("n", "<leader>gv", function()
    local lib = package.loaded["diffview.lib"]
    if lib and lib.get_current_view() then
        vim.cmd("DiffviewClose")
    else
        vim.cmd("DiffviewOpen")
    end
end, { desc = "Toggle Diffview (Working Tree)" })
map("n", "<leader>ghh", "<cmd>DiffviewFileHistory %<cr>", { desc = "Diffview File History (Current File)" })
map("n", "<leader>ghH", "<cmd>DiffviewFileHistory<cr>", { desc = "Diffview Branch/Repo History" })

-- =========================
-- Todo-Comments Keymaps
-- =========================
map("n", "<leader>st", "<cmd>TodoTelescope<cr>", { desc = "Todos: all keywords" })
map("n", "<leader>sT", "<cmd>TodoTelescope keywords=TODO,NOTE<cr>", { desc = "Todos: only TODO/NOTE" })

-- =========================
-- Undotree Keymaps
-- =========================
map("n", "<leader>u", function()
    vim.cmd("UndotreeToggle")
    vim.notify("Undotree: Toggled", vim.log.levels.INFO)
end, { desc = "Undo Tree Toggle" })
map("n", "<leader>uf", "<cmd>UndotreeFocus<CR>", { desc = "Undo Tree Focus" })

-- =========================
-- Obsidian Keymaps (Global triggers)
-- =========================
map("n", "<leader>os", "<cmd>ObsidianSearch<cr>", { desc = "Obsidian: Search text" })
map("n", "<leader>oq", "<cmd>ObsidianQuickSwitch<cr>", { desc = "Obsidian: Quick switch note" })
map("n", "<leader>on", "<cmd>ObsidianNew<cr>", { desc = "Obsidian: New note" })
map("v", "<leader>ol", "<cmd>ObsidianLink<cr>", { desc = "Obsidian: Create link (selection)" })
map("v", "<leader>on", "<cmd>ObsidianNewFromLink<cr>", { desc = "Obsidian: Create note from link" })
map("n", "<leader>od", "<cmd>ObsidianToday<cr>", { desc = "Obsidian: Today (daily note)" })
map("n", "<leader>ot", "<cmd>ObsidianTags<cr>", { desc = "Obsidian: Search tags" })
map("n", "<leader>ob", "<cmd>ObsidianBacklinks<cr>", { desc = "Obsidian: Show backlinks" })
map("n", "<leader>oo", "<cmd>ObsidianOpen<cr>", { desc = "Obsidian: Open vault" })

-- =========================
-- Terminal Mappings
-- =========================
vim.api.nvim_create_autocmd("FileType", {
    pattern = "lazygit",
    callback = function(args)
        pcall(vim.keymap.del, "t", "<Esc>", { buffer = args.buf })
    end,
})

vim.api.nvim_create_autocmd("TermOpen", {
    pattern = "*",
    callback = function(args)
        vim.opt_local.number = false
        vim.opt_local.relativenumber = false
        local buf = args.buf
        local name = vim.api.nvim_buf_get_name(buf)
        local is_lazygit = vim.bo[buf].filetype == "lazygit" or name:lower():match("lazygit") ~= nil

        if not is_lazygit then
            map("t", "<Esc>", "<C-\\><C-n>", {
                buffer = buf,
                desc = "Exit terminal mode",
                silent = true,
            })
        end
    end,
})

-- =========================
-- Enterprise Angular + Java Commands
-- =========================
vim.api.nvim_create_user_command("NgServe", function()
    vim.cmd("split | terminal ng serve")
end, { desc = "Angular: Start dev server" })

vim.api.nvim_create_user_command("NgGenerateComponent", function(opts)
    vim.cmd("split | terminal ng generate component " .. opts.args)
end, { desc = "Angular: Generate component", nargs = 1 })

vim.api.nvim_create_user_command("MavenTest", function()
    vim.cmd("split | terminal mvn test")
end, { desc = "Java: Run Maven tests" })

vim.api.nvim_create_user_command("MavenPackage", function()
    vim.cmd("split | terminal mvn clean package")
end, { desc = "Java: Build Maven package" })

vim.api.nvim_create_user_command("GradleBuild", function()
    vim.cmd("split | terminal gradle build")
end, { desc = "Java: Run Gradle build" })

vim.api.nvim_create_user_command("GradleTest", function()
    vim.cmd("split | terminal gradle test")
end, { desc = "Java: Run Gradle tests" })

-- PowerShell start script (cross-platform: relevant only on Windows)
local function project_root_from_git()
    local current_file = vim.api.nvim_buf_get_name(0)
    local start_path = current_file ~= "" and vim.fs.dirname(current_file) or vim.fn.getcwd()
    local git_dir = vim.fs.find(".git", { path = start_path, upward = true })[1]
    if git_dir then
        return vim.fs.dirname(git_dir)
    end
    return vim.fn.getcwd()
end
