-- Minimal vim.pack configuration (for Neovim builds that provide vim.pack).
-- Repository: https://github.com/aogallo/nvim-sybase
-- Use after the implementation PR is merged. On Neovim 0.10, use the manual
-- runtimepath or another manager configuration from README.md instead.
vim.pack.add {
    'https://github.com/tpope/vim-dadbod',
    'https://github.com/aogallo/nvim-sybase',
}

require('sybase').setup {
    client = 'isql',
    width = '32000',
    source_mode = 'catalog',
    timeout_ms = 30000,
}

-- Windows example with correctly escaped backslashes:
-- require('sybase').setup { client = 'c:\\sql65\\BINN\\ISQL.EXE' }
