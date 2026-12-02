-- Never discover the personal configuration, registries, or start packages.
vim.opt.loadplugins = false
vim.opt.swapfile = false
vim.opt.shadafile = 'NONE'
vim.opt.packpath = ''
vim.opt.runtimepath = vim.env.VIMRUNTIME
vim.g.dbs = {}
vim.cmd 'filetype plugin indent off'
