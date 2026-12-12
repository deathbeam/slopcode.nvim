-- SPDX-License-Identifier: MIT

--- Shared test helpers (not a test script: mini.test only collects tests/**/test_*.lua).

local M = {}

local SCRIPT = [[#!/bin/sh
printf '%s\n' "$@" > "$FAKE_CURL_ARGS"
[ -n "$FAKE_CURL_STDERR" ] && printf '%s' "$FAKE_CURL_STDERR" >&2
printf '%s' "$FAKE_CURL_BODY"
prev=''
for a in "$@"; do
  if [ "$prev" = '-w' ]; then
    printf '%s' "$(printf '%s' "$a" | sed "s/%{http_code}/${FAKE_CURL_STATUS:-200}/g")"
  fi
  prev=$a
done
exit "${FAKE_CURL_EXIT:-0}"]]

--- Fake `curl` on the child's PATH, driven by FAKE_CURL_* env vars in the child.
--- @param child table mini.test child Neovim
--- @return table fake with install/set/args
function M.fake_curl(child)
    local dir = vim.fn.tempname()
    local curl_path = dir .. '/curl'
    local args_path = dir .. '/args.txt'
    return {
        install = function()
            vim.fn.mkdir(dir, 'p')
            vim.fn.writefile(vim.split(SCRIPT, '\n', { plain = true }), curl_path)
            vim.fn.setfperm(curl_path, 'rwxr-xr-x')
            child.fn.setenv('PATH', dir .. ':' .. child.fn.getenv('PATH'))
            child.fn.setenv('FAKE_CURL_ARGS', args_path)
        end,
        set = function(body, exit_code, stderr, status)
            child.fn.setenv('FAKE_CURL_BODY', body or '')
            child.fn.setenv('FAKE_CURL_EXIT', exit_code or '')
            child.fn.setenv('FAKE_CURL_STDERR', stderr or '')
            child.fn.setenv('FAKE_CURL_STATUS', status or '')
        end,
        args = function()
            return table.concat(vim.fn.readfile(args_path), '\n')
        end,
    }
end

return M
