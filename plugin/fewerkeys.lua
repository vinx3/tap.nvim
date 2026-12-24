if vim.g.loaded_fewerkeys then
  return
end
vim.g.loaded_fewerkeys = true

vim.api.nvim_create_user_command("FewerKeys", function(args)
  require("fewerkeys").command(args.args, args.range > 0 and { args.line1, args.line2 } or nil)
end, {
  nargs = "?",
  range = true,
  complete = function(arglead, cmdline)
    return require("fewerkeys").complete(arglead, cmdline)
  end,
  desc = "Play or write a Vim puzzle",
})
