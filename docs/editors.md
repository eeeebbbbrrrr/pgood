# Editors

`pgood lsp` is a language server. In every editor that can start one, you see mistakes where they are, before you save; what Postgres, `pgapi` and `pgood` offer, while you type; and the signature and the rules of a function when you point at it.

It works in a project with a `pgood.toml`, for the major that is the project's default. `pgood lsp 15` is for another. What the code has only for other majors is marked "not in Postgres 15".

The first answer takes as long as the first `pgood check`, up to a minute, because the bindings are made. After that, a mistake inside a function shows up at once. A new function takes about 3 seconds. After a new function, checks take about 2 seconds, until a new type or constant, for which Blood reads all the bindings again in about 10. A mistake goes as soon as you edit its line, or write the function that was missing, and the check that follows says whether it is mended. Names come at once. It checks a copy, in `.pgood/editor`, and never changes your files.

`pgood` must be on the `PATH` of the editor. One that is started from the dock may not have yours: then write the whole path, which `which pgood` prints.

## Neovim

From 0.11 on, nothing has to be installed. In `init.lua`:

```lua
vim.filetype.add({ extension = { blood = "blood" } })
vim.lsp.config("pgood", {
  cmd = { "pgood", "lsp" },
  filetypes = { "blood" },
  root_markers = { "pgood.toml" },
})
vim.lsp.enable("pgood")

-- Names while you type.
vim.api.nvim_create_autocmd("LspAttach", {
  callback = function(e)
    vim.lsp.completion.enable(true, e.data.client_id, e.buf, { autotrigger = true })
  end,
})
```

`K` shows a function's signature and rules, `Ctrl-]` goes to its definition. This was tried with 0.13.

## VS Code

VS Code needs an extension to start a server. [Generic LSP Client](https://marketplace.visualstudio.com/items?itemName=llllvvuu.llllvvuu-glspc) starts any. The name of the language and the colors come from Blood's own extension, in `editors/textmate` of Blood's sources. Then, in `settings.json`:

```json
{
  "glspc.languageId": "blood",
  "glspc.serverCommand": "pgood",
  "glspc.serverCommandArguments": ["lsp"]
}
```

We have not tried this one ourselves. The settings are those that the extension documents.

## Zed

Not yet. Zed starts only servers that come with an extension made for it, and there is none for `pgood lsp`. Blood's own, in `editors/zed` of its sources, has the colors. For the mistakes, run `pgood check` in Zed's terminal.

## Another editor

Start `pgood lsp`, without a shell, for files that end in `.blood`. It speaks the Language Server Protocol on standard input and output: diagnostics, completion, hover, signature help, definition, and the symbols of a file and of everything that can be called. The editor sends whole texts, not changes.

## Agents

A program that keeps a language server open gets the same. For single questions the commands are simpler: `pgood check --json` for mistakes, `pgood show NAME --json` for names.
