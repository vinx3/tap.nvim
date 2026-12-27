if vim.g.loaded_tap then
  return
end
vim.g.loaded_tap = true

vim.api.nvim_create_user_command("Tap", function(args)
  require("tap").command(args.args, args.range > 0 and { args.line1, args.line2 } or nil)
end, {
  nargs = "?",
  range = true,
  complete = function(arglead, cmdline)
    return require("tap").complete(arglead, cmdline)
  end,
  desc = "Play or write a Vim puzzle",
})
