local api = vim.api
local fn = vim.fn
local cmd = vim.cmd

-- Configuration with defaults
vim.g.notesium_bin = vim.g.notesium_bin or 'notesium'
vim.g.notesium_mappings = vim.g.notesium_mappings or 1
vim.g.notesium_weekstart = vim.g.notesium_weekstart or 'monday'
vim.g.notesium_window = vim.g.notesium_window or { width = 0.85, height = 0.85 }
vim.g.notesium_window_small = vim.g.notesium_window_small or { width = 0.5, height = 0.5 }

-- Check binary exists
if fn.executable(vim.g.notesium_bin) == 0 then
  vim.api.nvim_err_writeln("notesium_bin not found: " .. vim.g.notesium_bin)
  return
end

-- Get NOTESIUM_DIR
local function get_notesium_dir()
  local output = vim.fn.systemlist(vim.g.notesium_bin .. ' home')
  if vim.v.shell_error ~= 0 or #output == 0 then
    vim.api.nvim_err_writeln("Failed to get NOTESIUM_DIR - " .. table.concat(output, "\n"))
    return ''
  end
  return output[1]
end

vim.env.NOTESIUM_DIR = get_notesium_dir()

-- Finder implementation
local finder_ctx = {}

local function finder_on_exit(job_id, exit_code, _signal)
  local buf = finder_ctx.buf
  local cb = finder_ctx.callback
  finder_ctx = {}

  local output = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_delete(buf, { force = true })
  end
  if exit_code == 130 or output == "" then return end
  if exit_code ~= 0 then
    vim.api.nvim_err_writeln(string.format("Finder error (%d): %s", exit_code, output))
    return
  end

  local parts = vim.split(output, ":")
  if #parts < 3 then
    vim.api.nvim_err_writeln("Invalid finder output: " .. output)
    return
  end
  local text = table.concat(vim.list_slice(parts, 3), ":"):gsub("^%s*(.-)%s*$", "%1")
  cb(parts[1], parts[2], text)
end

local function finder(config)
  vim.env.NOTESIUM_FINDER_THEME = vim.o.background
  local cmdline = string.format("%s finder %s -- %s", vim.g.notesium_bin,
    config.options or "", config.input or "")

  if vim.fn.has("nvim") == 1 then
    local cols, lines = vim.o.columns, vim.o.lines
    local width = math.floor(cols * (config.window and config.window.width or 1))
    local height = math.floor(lines * (config.window and config.window.height or 1))

    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_option(buf, 'filetype', 'fzf')
    local win = api.nvim_open_win(buf, true, {
      relative = "editor",
      style = "minimal",
      row = (lines - height) / 2,
      col = (cols - width) / 2,
      width = width,
      height = height,
    })

    finder_ctx = { buf = buf, callback = config.callback }
    fn.termopen(cmdline, { on_exit = finder_on_exit })
    api.nvim_set_current_win(win)
    vim.cmd("startinsert")
  else
    local output = fn.system(cmdline)
    vim.cmd("redraw!")
    if output == "" or vim.v.shell_error ~= 0 then return end

    local parts = vim.split(output, ":")
    if #parts < 3 then
      vim.api.nvim_err_writeln("Invalid finder output: " .. output)
      return
    end
    local text = parts[3]:gsub("^%s*(.-)%s*$", "%1")
    config.callback(parts[1], parts[2], text)
  end
end

-- Finder callbacks
local function callback_editfile(filename, linenumber, _)
  local filepath = fn.fnamemodify(vim.env.NOTESIUM_DIR, ":p") .. filename
  vim.cmd("edit " .. fn.fnameescape(filepath))
  vim.cmd(string.format("%snormal! zz", linenumber))
end

local function callback_insertlink(filename, _, text)
  local link = string.format("[%s](%s)", text, filename)
  local mode = fn.mode()
  fn.feedkeys((mode == 'i' and '' or 'a') .. link, 'n')
end

-- Deletion helpers
local function delete_note()
  local filepath = fn.expand('%:p')
  local filename = fn.fnamemodify(filepath, ':t')
  local bufnr = fn.bufnr(filepath)

  local function check_file()
    if fn.filereadable(filepath) == 0 then
      error("The file does not exist:\n" .. filepath)
    end
    if not filename:match('^[0-9a-f]+%.md$') then
      error("The file does not match the filename format: " .. filename)
    end
  end

  local function check_buffer()
    if bufnr == -1 then
      error("The file is not associated with an active buffer: " .. filepath)
    end
    if fn.getbufvar(bufnr, '&modified') ~= 0 then
      error("The file has unsaved changes.")
    end
    local buflines = fn.getbufline(bufnr, 1, '$')
    local filelines = fn.readfile(filepath)
    if #buflines == 1 and buflines[1] == '' then buflines = {} end
    if #filelines == 0 then filelines = {} end
    if not vim.deep_equal(buflines, filelines) then
      error("The file on disk differs from the loaded buffer.")
    end
  end

  local function check_path()
    local expected = fn.simplify(fn.resolve(fn.fnamemodify(vim.env.NOTESIUM_DIR .. '/' .. filename, ':p')))
    local current = fn.simplify(fn.resolve(filepath))
    if current ~= expected then
      error(string.format("The file is not located in the expected path:\nExpected: %s\nCurrent:  %s", expected, current))
    end
  end

  local function check_links()
    local cmd = string.format("%s links %s --incoming", vim.g.notesium_bin, fn.shellescape(filename))
    local output = fn.systemlist(cmd)
    if vim.v.shell_error ~= 0 or #output > 0 then
      error((vim.v.shell_error ~= 0 and "Failed to check for IncomingLinks" or "Note has IncomingLinks") .. ":\n" .. table.concat(output, "\n"))
    end
  end

  local ok, err = pcall(function()
    check_file()
    check_buffer()
    check_path()
    check_links()
  end)

  if not ok then
    vim.api.nvim_err_writeln(err)
    return
  end

  -- Confirm
  local info = fn.getbufline(bufnr, 1)[1] .. "\n" .. filepath
  if fn.confirm("Delete note?\n" .. info, "&Yes\n&No", 2) ~= 1 then
    print("User aborted")
    return
  end

  if fn.delete(filepath) ~= 0 then
    vim.api.nvim_err_writeln("Failed to delete file: " .. filepath)
    return
  end
  vim.cmd("bdelete! " .. bufnr)
  print("Deleted: " .. filepath)
end

-- Command registration helpers
local function args_to_input_args(args)
  return table.concat(vim.tbl_map(fn.shellescape, vim.split(args, "%s+")), " ")
end

-- Commands
vim.api.nvim_create_user_command("NotesiumNew", function()
  vim.cmd("edit " .. fn.system(vim.g.notesium_bin .. " new"))
end, {})

vim.api.nvim_create_user_command("NotesiumDeleteNote", delete_note, {})

vim.api.nvim_create_user_command("NotesiumInsertLink", function(opts)
  finder({
    input = "list " .. args_to_input_args(opts.args),
    options = "--prompt=NotesiumInsertLink",
    callback = callback_insertlink,
    window = (vim.o.columns > 89) and vim.g.notesium_window_small or vim.g.notesium_window
  })
end, { nargs = "*" })

vim.api.nvim_create_user_command("NotesiumList", function(opts)
  finder({
    input = "list " .. args_to_input_args(opts.args),
    options = "--prompt=NotesiumList" .. (vim.o.columns > 89 and " --preview" or ""),
    callback = callback_editfile,
    window = vim.g.notesium_window
  })
end, { nargs = "*" })

-- [Weekly, Daily, Lines, Links, Web commands can follow similarly...]

-- Mappings
if vim.g.notesium_mappings == 1 then
  vim.api.nvim_create_autocmd({ "BufRead", "BufNewFile" }, {
    pattern = vim.env.NOTESIUM_DIR .. "/*.md",
    callback = function()
      vim.keymap.set("i", "[[", "<Esc>:NotesiumInsertLink --sort=mtime<CR>", { buffer = true })
    end,
  })

  local map = function(lhs, rhs)
    vim.keymap.set("n", lhs, rhs, { noremap = true, silent = true })
  end

  map("<Leader>nn", ":NotesiumNew<CR>")
  map("<Leader>nd", ":NotesiumDaily<CR>")
  map("<Leader>nw", ":NotesiumWeekly<CR>")
  map("<Leader>nl", ":NotesiumList --prefix=label --sort=alpha --color<CR>")
  map("<Leader>nm", ":NotesiumList --prefix=mtime --sort=mtime --color<CR>")
  map("<Leader>nc", ":NotesiumList --prefix=ctime --sort=ctime --color --date=2006/Week%V<CR>")
  map("<Leader>nk", ":NotesiumLinks! --color<CR>")
  map("<Leader>ns", ":NotesiumLines --prefix=title --color<CR>")
  map("<Leader>nW", ":NotesiumWeb<CR>")
end
