# Editors

`aorta lsp` is a language server. In every editor that can start one, you see mistakes where they are, before you save; what Postgres, `pgapi` and `aorta` offer, while you type; and the signature and the rules of a function when you point at it.

It works in a project with an `aorta.toml`, for the major that is the project's default. `aorta lsp 15` is for another. What the code has only for other majors is marked "not in Postgres 15".

The first answer takes as long as the first `aorta check`, up to a minute, because the bindings are made. After that, a mistake inside a function shows up at once. So does a new function, in under a second. After a new type or constant Blood reads all the bindings again, which takes about 6 seconds. A mistake goes as soon as you edit its line, or write the function that was missing, and the check that follows says whether it is mended. Names come at once. It checks a copy, in `.aorta/editor`, and never changes your files.

`aorta` must be on the `PATH` of the editor. One that is started from the dock may not have yours: then write the whole path, which `which aorta` prints.

## Neovim

From 0.11 on, nothing has to be installed. In `init.lua`:

```lua
vim.filetype.add({ extension = { blood = "blood" } })
vim.lsp.config("aorta", {
  cmd = { "aorta", "lsp" },
  filetypes = { "blood" },
  root_markers = { "aorta.toml" },
})
vim.lsp.enable("aorta")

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
  "glspc.serverCommand": "aorta",
  "glspc.serverCommandArguments": ["lsp"]
}
```

We have not tried this one ourselves. The settings are those that the extension documents.

## Zed

Not yet. Zed starts only servers that come with an extension made for it, and there is none for `aorta lsp`. Blood's own, in `editors/zed` of its sources, has the colors. For the mistakes, run `aorta check` in Zed's terminal.

## Another editor

Start `aorta lsp`, without a shell, for files that end in `.blood`. It speaks the Language Server Protocol on standard input and output: diagnostics, completion, hover, signature help, definition, and the symbols of a file and of everything that can be called. The editor sends whole texts, not changes.

## Agents

A program that keeps a language server open gets the same. For single questions the commands are simpler: `aorta check --json` for mistakes, `aorta show NAME --json` for names.
