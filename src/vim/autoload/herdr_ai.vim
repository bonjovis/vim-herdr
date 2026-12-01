" ============================================================
"  herdr_ai.vim —— Vim 选中方法发送至 AI Agent CLI 并在新 Tab 展示与追问
" ============================================================

let s:script_path = expand('~/.vim/scripts/ask_ai.py')
let s:tab_seq = 0

function! s:project_root(path) abort
  let l:dir = isdirectory(a:path) ? fnamemodify(a:path, ':p:h') : fnamemodify(a:path, ':p:h')
  if empty(l:dir)
    let l:dir = getcwd()
  endif
  let l:home = fnamemodify(expand('~'), ':p:h')
  let l:markers = ['.git', 'go.mod', 'pom.xml', 'build.gradle', 'build.gradle.kts', 'package.json', 'composer.json', '.hg', '.svn']
  let l:cur = l:dir
  while !empty(l:cur) && l:cur !=# '/' && l:cur !=# l:home
    for l:m in l:markers
      if isdirectory(l:cur . '/' . l:m) || filereadable(l:cur . '/' . l:m)
        return l:cur
      endif
    endfor
    let l:parent = fnamemodify(l:cur, ':h')
    if l:parent ==# l:cur
      break
    endif
    let l:cur = l:parent
  endwhile
  return l:dir
endfunction

function! s:resolve_current_cwd() abort
  if exists('b:herdr_ai_state') && type(b:herdr_ai_state) == type({}) && !empty(get(b:herdr_ai_state, 'cwd', ''))
    return b:herdr_ai_state.cwd
  endif
  let l:bufname = bufname('%')
  let l:full_path = expand('%:p')
  if &buftype !=# '' || empty(l:full_path) || l:bufname =~# '^\a\w*://' || l:full_path =~# '^\a\w*://'
    return s:project_root(getcwd())
  endif
  return s:project_root(l:full_path)
endfunction

function! s:extract_enclosing_function(curline) abort
  let l:total = line('$')
  if l:total <= 0
    return [1, 1, '']
  endif
  let l:func_start = 0
  let l:func_name = ''
  let l:is_py_def = 0
  let l:stop_up = max([1, a:curline - 160])

  for l:ln in range(a:curline, l:stop_up, -1)
    let l:txt = getline(l:ln)
    " Go: func (r *Recv) Name( 或 func Name(
    let l:m = matchstr(l:txt, '^\s*func\s\+\%(([^)]*)\s*\)\?\zs\w\+\ze\s*(')
    if !empty(l:m)
      let l:func_start = l:ln
      let l:func_name = l:m
      break
    endif
    " Python: def name( / async def name(
    let l:m = matchstr(l:txt, '^\s*\%(async\s\+\)\?def\s\+\zs\w\+\ze\s*(')
    if !empty(l:m)
      let l:func_start = l:ln
      let l:func_name = l:m
      let l:is_py_def = 1
      break
    endif
    " PHP / JS / TS / Vim: function name(
    let l:m = matchstr(l:txt, '^\s*\%(\%(public\|protected\|private\|static\|async\|export\|default\)\s\+\)*function!\?\s\+&\?\s*\zs[A-Za-z0-9_#:]\+\ze\s*(')
    if !empty(l:m)
      let l:func_start = l:ln
      let l:func_name = l:m
      break
    endif
    " Rust: pub fn name(
    let l:m = matchstr(l:txt, '^\s*\%(pub\%(([^)]*)\)\?\s\+\)\?\%(async\s\+\)\?fn\s\+\zs\w\+\ze\s*[<(]')
    if !empty(l:m)
      let l:func_start = l:ln
      let l:func_name = l:m
      break
    endif
    " Java / TS / PHP class method
    let l:m = matchstr(l:txt, '^\s*\%(public\|protected\|private\|static\|async\|synchronized\|final\|abstract\|\s\)\+[A-Za-z0-9_<>\[\],?.\s]\+\s\+\zs\w\+\ze\s*(')
    if !empty(l:m) && l:m !~# '^\(if\|for\|while\|switch\|catch\|return\|new\)$'
      let l:func_start = l:ln
      let l:func_name = l:m
      break
    endif
  endfor

  if l:func_start == 0
    return [max([1, a:curline - 10]), min([l:total, a:curline + 45]), '']
  endif

  let l:stop_down = min([l:total, l:func_start + 180])
  if l:is_py_def
    let l:base_ind = indent(l:func_start)
    let l:func_end = l:func_start
    for l:ln in range(l:func_start + 1, l:stop_down)
      let l:t = trim(getline(l:ln))
      if empty(l:t) || l:t =~# '^#'
        continue
      endif
      if indent(l:ln) <= l:base_ind
        break
      endif
      let l:func_end = l:ln
    endfor
    if l:func_end >= a:curline
      return [max([1, l:func_start - 2]), l:func_end, l:func_name]
    endif
  elseif getline(l:func_start) =~# '^\s*function!\?' && &filetype ==# 'vim'
    for l:ln in range(l:func_start + 1, l:stop_down)
      if getline(l:ln) =~# '^\s*endfunction\>'
        if l:ln >= a:curline
          return [l:func_start, l:ln, l:func_name]
        endif
        break
      endif
    endfor
  else
    let l:depth = 0
    let l:opened = 0
    for l:ln in range(l:func_start, l:stop_down)
      let l:clean = substitute(getline(l:ln), '\%("[^"]*"\|''[^'']*''\|//.*$\)', '', 'g')
      let l:opens = strlen(substitute(l:clean, '[^{]', '', 'g'))
      let l:closes = strlen(substitute(l:clean, '[^}]', '', 'g'))
      if l:opens > 0
        let l:opened = 1
      endif
      let l:depth += l:opens - l:closes
      if l:opened && l:depth <= 0
        if l:ln >= a:curline
          return [max([1, l:func_start - 2]), l:ln, l:func_name]
        endif
        break
      endif
    endfor
  endif

  return [max([1, a:curline - 10]), min([l:total, a:curline + 45]), '']
endfunction

function! s:collect_lsp_diagnostics(full_path, s_line, e_line) abort
  if empty(a:full_path) || !exists('*lsp#utils#path_to_uri')
    return []
  endif
  let l:out = []
  try
    let l:uri = lsp#utils#path_to_uri(a:full_path)
    let l:grouped = lsp#internal#diagnostics#state#_get_all_diagnostics_grouped_by_uri_and_server()
    let l:by_srv = get(l:grouped, l:uri, {})
    for l:srv in keys(l:by_srv)
      let l:items = get(l:by_srv[l:srv], 'params', {})
      for l:d in get(l:items, 'diagnostics', [])
        let l:ln = get(get(get(l:d, 'range', {}), 'start', {}), 'line', -1) + 1
        if l:ln >= max([1, a:s_line - 2]) && l:ln <= a:e_line + 2
          let l:sev = get({1: 'Error', 2: 'Warn', 3: 'Info', 4: 'Hint'}, get(l:d, 'severity', 1), 'Diag')
          let l:msg = substitute(get(l:d, 'message', ''), '[\r\n]\+', ' ', 'g')
          if !empty(l:msg)
            call add(l:out, printf('Line %d [%s]: %s', l:ln, l:sev, l:msg))
          endif
        endif
      endfor
    endfor
  catch
  endtry
  return l:out
endfunction

function! s:extract_context(mode) abort
  let l:bufname = bufname('%')
  let l:full_path = expand('%:p')
  let l:is_virtual = (&buftype !=# '' || empty(l:full_path) || l:bufname =~# '^\a\w*://' || l:full_path =~# '^\a\w*://')
  let l:cwd = s:resolve_current_cwd()
  let l:rel_file = l:is_virtual ? '[No Name]' : fnamemodify(l:full_path, ':~:.')
  if !l:is_virtual && stridx(l:full_path, l:cwd . '/') == 0
    let l:rel_file = strpart(l:full_path, len(l:cwd) + 1)
  endif

  let l:symbol = expand('<cword>')
  let l:curline = line('.')
  let l:s_line = l:curline
  let l:e_line = l:curline
  let l:code = ''

  if a:mode ==# 'v'
    let l:save_reg = getreg('v')
    let l:save_type = getregtype('v')
    try
      if mode() =~# "[vV\<C-v>]"
        let l:l1 = line('v')
        let l:l2 = line('.')
        silent normal! "vy
      else
        let l:l1 = line("'<")
        let l:l2 = line("'>")
        silent normal! gv"vy
      endif
      let l:code = getreg('v')
    finally
      call setreg('v', l:save_reg, l:save_type)
    endtry
    let l:s_line = min([l:l1, l:l2])
    let l:e_line = max([l:l1, l:l2])
    let l:curline = l:s_line
    let l:m = matchstr(l:code, '\<\%(func\|function\|def\|fn\|public\|protected\|private\)\s\+\%(([^)]*)\s*\)\?\zs\w\+\ze\s*(')
    if !empty(l:m)
      let l:symbol = l:m
    endif
  elseif !l:is_virtual
    let [l:s_line, l:e_line, l:fn_name] = s:extract_enclosing_function(l:curline)
    if empty(l:symbol) && !empty(l:fn_name)
      let l:symbol = l:fn_name
    endif
    let l:code = join(getline(l:s_line, l:e_line), "\n")
  endif

  let l:diags = l:is_virtual ? [] : s:collect_lsp_diagnostics(l:full_path, l:s_line, l:e_line)

  return {
    \ 'cwd': l:cwd,
    \ 'full_file': l:is_virtual ? '' : l:full_path,
    \ 'file': l:rel_file,
    \ 'line': l:curline,
    \ 'start_line': l:s_line,
    \ 'end_line': l:e_line,
    \ 'symbol': l:symbol,
    \ 'code': l:code,
    \ 'diagnostics': l:diags,
    \ }
endfunction

function! s:replace_marker(bufnr, marker, new_lines) abort
  if !bufexists(a:bufnr)
    return
  endif
  let l:lines = getbufline(a:bufnr, 1, '$')
  let l:idx = index(l:lines, a:marker)
  let l:out = empty(a:new_lines) ? ['(无返回内容)'] : a:new_lines
  if l:idx >= 0
    let l:lnum = l:idx + 1
    call setbufline(a:bufnr, l:lnum, l:out[0])
    if len(l:out) > 1
      call appendbufline(a:bufnr, l:lnum, l:out[1:])
    endif
  else
    call appendbufline(a:bufnr, '$', l:out)
  endif
endfunction

function! s:merge_code_refs(old_refs, new_refs) abort
  let l:merged = []
  let l:seen = {}
  for l:ref in (type(a:old_refs) == type([]) ? a:old_refs : []) + (type(a:new_refs) == type([]) ? a:new_refs : [])
    if type(l:ref) != type({}) || empty(get(l:ref, 'file', ''))
      continue
    endif
    let l:lnum = max([1, str2nr(get(l:ref, 'line', 1))])
    let l:key = l:ref.file . ':' . l:lnum
    if has_key(l:seen, l:key)
      continue
    endif
    let l:seen[l:key] = 1
    call add(l:merged, {
      \ 'file': l:ref.file,
      \ 'line': l:lnum,
      \ 'desc': get(l:ref, 'desc', ''),
      \ })
  endfor
  return l:merged
endfunction

function! s:finish_job(ctx) abort
  if !a:ctx.closed || !a:ctx.exited || a:ctx.done
    return
  endif
  let a:ctx.done = 1

  try
    if filereadable(a:ctx.req_file)
      call delete(a:ctx.req_file)
    endif
  catch
  endtry

  let l:bufnr = a:ctx.bufnr
  let l:raw = join(a:ctx.stdout, "\n")
  let l:res = {}
  try
    let l:res = json_decode(l:raw)
  catch
  endtry

  if type(l:res) == type({}) && get(l:res, 'ok', v:false)
    let l:answer = get(l:res, 'answer', '')
    let l:sid = get(l:res, 'session_id', '')
    let l:options = get(l:res, 'options', [])
    if type(l:options) != type([])
      let l:options = []
    endif
    let l:code_refs = get(l:res, 'code_refs', [])
    if type(l:code_refs) != type([])
      let l:code_refs = []
    endif
    let l:snap_id = get(l:res, 'snapshot_id', '')
    let l:lines = []
    if !empty(l:snap_id)
      call add(l:lines, printf('> 🛡️ **已自动保存实施前工作区快照** `%s`（如对修改不满意，在此 Tab 按 **`u`** 即可一键无损回滚，不影响你原本的本地改动）', l:snap_id))
      call add(l:lines, '')
    endif
    call extend(l:lines, split(l:answer, "\n", 1))
    if !empty(l:code_refs)
      call add(l:lines, '')
      call add(l:lines, printf('> 📂 **涉及的代码位置（共 %d 处）**（按 `f` 弹出 FZF 预览并跳转，或光标移到任意代码行按 `Enter` 打开）：', len(l:code_refs)))
      for l:idx in range(len(l:code_refs))
        let l:ref = l:code_refs[l:idx]
        let l:desc = empty(get(l:ref, 'desc', '')) ? '' : (' — ' . l:ref.desc)
        call add(l:lines, printf('> `[C%d]` `%s:%d`%s', l:idx + 1, l:ref.file, get(l:ref, 'line', 1), l:desc))
      endfor
    endif
    if !empty(l:options)
      call add(l:lines, '')
      call add(l:lines, '> 💡 **快捷选项**（按数字键 `1`~`' . len(l:options) . '` 直接追问，按 `o` 弹窗单选/多选，或光标移到选项行按 `Enter`）：')
      for l:idx in range(len(l:options))
        call add(l:lines, printf('> `[%d]` %s', l:idx + 1, l:options[l:idx]))
      endfor
    endif
    call s:replace_marker(l:bufnr, a:ctx.marker, l:lines)
    let l:total_refs = len(l:code_refs)
    let l:kind = 'symbol'
    if bufexists(l:bufnr)
      let l:state = getbufvar(l:bufnr, 'herdr_ai_state', {})
      if type(l:state) == type({})
        let l:kind = get(l:state, 'kind', 'symbol')
        let l:state.session_id = empty(l:sid) ? get(l:state, 'session_id', '') : l:sid
        let l:rec_id = get(l:res, 'record_id', '')
        if !empty(l:rec_id)
          let l:state.record_id = l:rec_id
        endif
        let l:md_p = get(l:res, 'md_path', '')
        if !empty(l:md_p)
          let l:state.md_path = l:md_p
        endif
        if !empty(l:snap_id)
          let l:state.last_snapshot = l:snap_id
        endif
        let l:state.options = l:options
        let l:state.code_refs = get(a:ctx, 'action', '') ==# 'execute'
              \ ? s:merge_code_refs(l:code_refs, get(l:state, 'code_refs', []))
              \ : s:merge_code_refs(get(l:state, 'code_refs', []), l:code_refs)
        let l:total_refs = len(l:state.code_refs)
        let l:state.busy = 0
        call setbufvar(l:bufnr, 'herdr_ai_state', l:state)
      endif
    endif
    if get(a:ctx, 'action', '') ==# 'execute'
      silent! checktime
      if exists(':GitGutterAll')
        silent! GitGutterAll
      endif
    endif
    redraw
    let l:ref_hint = l:total_refs > 0 ? printf('按 f 选代码(%d处)，', l:total_refs) : ''
    let l:exec_hint = get(a:ctx, 'action', '') ==# 'execute'
          \ ? '🚀 实施完成（代码已热刷新）：' . l:ref_hint . '按 u 无损回滚，a 追问，q 关闭'
          \ : (l:kind ==# 'plan'
          \   ? printf('✅ 评估完成：%s按 x 直接实施，s 发 Herdr 实施，1~9/o/a 微调方案，q 关闭', l:ref_hint)
          \   : (!empty(l:options)
          \     ? printf('✅ AI (%s) 分析完成：%s按 1~%d 或 o 选快捷项，x 实施，a 追问，q 关闭', a:ctx.agent, l:ref_hint, len(l:options))
          \     : printf('✅ AI (%s) 分析完成：%s按 x 实施，a 追问，r 重诊，q 关闭', a:ctx.agent, l:ref_hint)))
    echomsg l:exec_hint
  else
    let l:err = type(l:res) == type({}) && has_key(l:res, 'error')
          \ ? l:res.error
          \ : (empty(a:ctx.stderr) ? l:raw : join(a:ctx.stderr, "\n"))
    if empty(l:err)
      let l:err = '命令执行失败，exit=' . a:ctx.status
    endif
    let l:err_lines = ['> ❌ **调用失败**：'] + map(split(l:err, "\n"), '"> " . v:val')
    call s:replace_marker(l:bufnr, a:ctx.marker, l:err_lines)
    if bufexists(l:bufnr)
      let l:state = getbufvar(l:bufnr, 'herdr_ai_state', {})
      if type(l:state) == type({})
        let l:state.busy = 0
        call setbufvar(l:bufnr, 'herdr_ai_state', l:state)
      endif
    endif
    redraw
    echohl ErrorMsg | echomsg 'AI 调用失败: ' . split(l:err, "\n")[0] | echohl None
  endif
endfunction

function! s:on_job_close(ctx) abort
  let a:ctx.closed = 1
  call s:finish_job(a:ctx)
endfunction

function! s:on_job_exit(ctx, status) abort
  let a:ctx.exited = 1
  let a:ctx.status = a:status
  call s:finish_job(a:ctx)
endfunction

function! s:launch_job(bufnr, req, marker) abort
  if !executable('python3') || !filereadable(s:script_path)
    call s:replace_marker(a:bufnr, a:marker, ['> ❌ 未找到 `python3` 或 `' . s:script_path . '`'])
    return
  endif
  let l:req_file = tempname() . '.json'
  call writefile([json_encode(a:req)], l:req_file)

  let l:ctx = {
    \ 'bufnr': a:bufnr,
    \ 'req_file': l:req_file,
    \ 'marker': a:marker,
    \ 'agent': a:req.agent,
    \ 'action': get(a:req, 'action', ''),
    \ 'stdout': [],
    \ 'stderr': [],
    \ 'closed': 0,
    \ 'exited': 0,
    \ 'done': 0,
    \ 'status': 0,
    \ }
  call job_start(['python3', s:script_path, l:req_file], {
    \ 'out_cb': {ch, msg -> add(l:ctx.stdout, msg)},
    \ 'err_cb': {ch, msg -> add(l:ctx.stderr, msg)},
    \ 'close_cb': {ch -> s:on_job_close(l:ctx)},
    \ 'exit_cb': {job, status -> s:on_job_exit(l:ctx, status)},
    \ })
endfunction

function! s:bind_ai_tab_keys() abort
  nnoremap <buffer> <silent> f :call herdr_ai#pick_code_refs()<CR>
  nnoremap <buffer> <silent> x :call herdr_ai#execute_plan()<CR>
  nnoremap <buffer> <silent> s :call herdr_ai#delegate_plan_to_herdr()<CR>
  nnoremap <buffer> <silent> u :call herdr_ai#undo_execution()<CR>
  nnoremap <buffer> <silent> a :call herdr_ai#followup()<CR>
  nnoremap <buffer> <silent> o :call herdr_ai#pick_options()<CR>
  nnoremap <buffer> <silent> r :call herdr_ai#rediagnose()<CR>
  nnoremap <buffer> <silent> <CR> :call herdr_ai#enter_action()<CR>
  for l:n in range(1, 9)
    execute printf('nnoremap <buffer> <silent> %d :call herdr_ai#choose_option(%d)<CR>', l:n, l:n)
  endfor
  nnoremap <buffer> <silent> q :if tabpagenr('$') > 1 <Bar> tabclose <Bar> else <Bar> close <Bar> endif<CR>
endfunction

function! s:open_ai_tab(ctx, agent) abort
  let g:herdr_ai_last_agent = a:agent
  let s:tab_seq += 1
  let l:kind = get(a:ctx, 'kind', 'symbol')
  let l:question = get(a:ctx, 'question', '')
  let l:title = (l:kind ==# 'qa' || l:kind ==# 'plan')
        \ ? (empty(l:question) ? (l:kind ==# 'plan' ? ('评估_' . a:ctx.symbol) : 'QA') : strcharpart(l:question, 0, 28))
        \ : (empty(a:ctx.symbol) ? 'AI' : a:ctx.symbol)
  let l:safe_title = substitute(l:title, '[^A-Za-z0-9_.-]', '_', 'g')
  if empty(substitute(l:safe_title, '_', '', 'g'))
    let l:safe_title = l:kind ==# 'plan' ? 'PLAN' : (l:kind ==# 'qa' ? 'QA' : 'AI')
  endif
  tabnew
  setlocal buftype=nofile bufhidden=wipe noswapfile
  setlocal filetype=markdown wrap linebreak conceallevel=0
  if !empty(a:ctx.cwd) && isdirectory(a:ctx.cwd)
    execute 'silent! lcd' fnameescape(a:ctx.cwd)
  endif
  silent! execute 'file AI://' . fnameescape(l:safe_title) . '-' . s:tab_seq

  let l:bufnr = bufnr('%')
  let l:marker = '<!-- HERDR_AI_LOADING_' . s:tab_seq . '_0 -->'
  let l:keys_bar = '- **快捷键**: `x` 后台实施  |  `s` 发给 Herdr 实施  |  `u` 回滚实施  |  `f` 选代码跳转  |  `1`~`9`/`o` 选建议  |  `a` 追问微调  |  `r` 重评  |  `q` 关闭'
  if l:kind ==# 'plan'
    let l:goal_disp = empty(l:question) ? '代码风险与优化方案评估' : l:question
    let l:marks_cnt = len(get(a:ctx, 'marks', []))
    let l:anchor = l:marks_cnt > 1 ? printf('多处上下文 (%d 处)', l:marks_cnt) : (a:ctx.file . ':' . a:ctx.line)
    let l:header = [
      \ '# AI 方案评估：' . l:goal_disp,
      \ '- **Agent**: `' . a:agent . '`  |  **锚点**: `' . l:anchor . '`',
      \ l:keys_bar,
      \ '',
      \ '---',
      \ '',
      \ '### 评估报告（只读阶段 · 确认方案后按 `x` 直接实施 或 `s` 投递 Herdr 窗口）',
      \ '',
      \ l:marker,
      \ ]
  elseif l:kind ==# 'qa'
    let l:header = [
      \ '# AI 项目问答：' . l:question,
      \ '- **Agent**: `' . a:agent . '`  |  **项目**: `' . a:ctx.cwd . '`',
      \ l:keys_bar,
      \ '',
      \ '---',
      \ '',
      \ '### 总结与涉及代码',
      \ '',
      \ l:marker,
      \ ]
  else
    let l:header = [
      \ '# AI 代码分析：`' . l:title . '`',
      \ '- **Agent**: `' . a:agent . '`  |  **位置**: `' . a:ctx.file . ':' . a:ctx.line . '`',
      \ l:keys_bar,
      \ '',
      \ '---',
      \ '',
      \ '### 1. 作用 / 用法 / 项目角色 / 调用层级分析',
      \ '',
      \ l:marker,
      \ ]
  endif
  call setline(1, l:header)

  let b:herdr_ai_state = {
    \ 'kind': l:kind,
    \ 'question': l:question,
    \ 'agent': a:agent,
    \ 'session_id': '',
    \ 'record_id': '',
    \ 'md_path': '',
    \ 'last_snapshot': '',
    \ 'cwd': a:ctx.cwd,
    \ 'file': a:ctx.file,
    \ 'line': a:ctx.line,
    \ 'start_line': get(a:ctx, 'start_line', a:ctx.line),
    \ 'end_line': get(a:ctx, 'end_line', a:ctx.line),
    \ 'symbol': a:ctx.symbol,
    \ 'code': get(a:ctx, 'code', ''),
    \ 'marks': get(a:ctx, 'marks', []),
    \ 'diagnostics': get(a:ctx, 'diagnostics', []),
    \ 'options': [],
    \ 'code_refs': [],
    \ 'turn': 0,
    \ 'busy': 1,
    \ }

  call s:bind_ai_tab_keys()

  " 替换占位符显示加载提示，保留精确 marker 用于回调匹配
  let l:loading_text = l:kind ==# 'plan'
        \ ? printf('> 🤖 [第一阶段·只读评估] 正在由 [%s] 检索上下游并生成方案 "%s"（绝不改动文件）...', a:agent, l:title)
        \ : (l:kind ==# 'qa'
        \   ? printf('> 🤖 正在向 [%s] 检索项目并回答 "%s"，请稍候（可先切回代码 Tab）...', a:agent, l:title)
        \   : printf('> 🤖 正在向 [%s] 询问 `%s`，请稍候（可先切回代码 Tab）...', a:agent, l:title))
  call setbufline(l:bufnr, len(l:header), l:loading_text)

  let l:req = extend(copy(a:ctx), { 'agent': a:agent })
  call s:launch_job(l:bufnr, l:req, l:loading_text)
endfunction

function! s:open_history_record(rec, ctx) abort
  let s:tab_seq += 1
  let l:title = empty(get(a:rec, 'symbol', '')) ? 'AI' : a:rec.symbol
  let l:safe_title = substitute(l:title, '[^A-Za-z0-9_.-]', '_', 'g')
  if empty(substitute(l:safe_title, '_', '', 'g'))
    let l:safe_title = 'AI'
  endif
  tabnew
  setlocal buftype=nofile bufhidden=wipe noswapfile
  setlocal filetype=markdown wrap linebreak conceallevel=0
  if !empty(a:ctx.cwd) && isdirectory(a:ctx.cwd)
    execute 'silent! lcd' fnameescape(a:ctx.cwd)
  endif
  silent! execute 'file AI://' . fnameescape(l:safe_title) . '-hist-' . s:tab_seq

  let l:md_path = get(a:rec, 'md_path', '')
  let l:lines = filereadable(l:md_path) ? readfile(l:md_path) : ['(历史诊断文件不存在: ' . l:md_path . ')']
  call setline(1, l:lines)

  let b:herdr_ai_state = {
    \ 'kind': get(a:rec, 'kind', 'symbol'),
    \ 'question': get(a:rec, 'question', ''),
    \ 'agent': get(a:rec, 'agent', 'agy'),
    \ 'session_id': get(a:rec, 'session_id', ''),
    \ 'record_id': get(a:rec, 'id', ''),
    \ 'md_path': l:md_path,
    \ 'last_snapshot': get(a:rec, 'last_snapshot', ''),
    \ 'cwd': a:ctx.cwd,
    \ 'file': get(a:rec, 'file', a:ctx.file),
    \ 'line': get(a:rec, 'line', a:ctx.line),
    \ 'symbol': l:title,
    \ 'code': get(a:ctx, 'code', ''),
    \ 'options': get(a:rec, 'options', []),
    \ 'code_refs': get(a:rec, 'code_refs', []),
    \ 'turn': get(a:rec, 'turns', 0),
    \ 'busy': 0,
    \ }

  call s:bind_ai_tab_keys()
  redraw
  let l:ref_hint = !empty(b:herdr_ai_state.code_refs) ? printf('按 f 选代码(%d处)，', len(b:herdr_ai_state.code_refs)) : ''
  echomsg printf('📂 已打开本地历史 [%s | %s]（零算力）：%s按 x 实施，s 发 Herdr，1~9/o/a 追问，q 关闭', get(a:rec, 'agent', ''), get(a:rec, 'updated_at', ''), l:ref_hint)
endfunction

function! herdr_ai#rediagnose() abort
  if !exists('b:herdr_ai_state')
    return
  endif
  let l:st = b:herdr_ai_state
  let l:ctx = {
    \ 'kind': get(l:st, 'kind', 'symbol'),
    \ 'question': get(l:st, 'question', ''),
    \ 'cwd': l:st.cwd,
    \ 'file': l:st.file,
    \ 'line': l:st.line,
    \ 'symbol': l:st.symbol,
    \ 'code': get(l:st, 'code', ''),
    \ }
  if l:ctx.kind !=# 'qa' && empty(l:ctx.code) && filereadable(l:st.cwd . '/' . l:st.file)
    let l:flines = readfile(l:st.cwd . '/' . l:st.file)
    let l:s = max([0, l:st.line - 9])
    let l:e = min([len(l:flines) - 1, l:st.line + 44])
    if l:s <= l:e
      let l:ctx.code = join(l:flines[l:s : l:e], "\n")
    endif
  endif
  call s:pick_agent(l:ctx)
endfunction

function! s:send_followup_text(question) abort
  if !exists('b:herdr_ai_state')
    echohl WarningMsg | echom '当前窗口不是 AI 分析 Tab' | echohl None
    return
  endif
  let l:state = b:herdr_ai_state
  if get(l:state, 'busy', 0)
    echohl WarningMsg | echom 'AI 正在思考上一条问题，请稍候...' | echohl None
    return
  endif
  let l:q = trim(a:question)
  if empty(l:q)
    return
  endif

  let l:state.turn += 1
  let l:state.busy = 1
  let l:state.options = []
  let b:herdr_ai_state = l:state

  let l:bufnr = bufnr('%')
  let l:preview_q = strcharpart(substitute(l:q, '\r\?\n.*', ' ...', ''), 0, 24)
  let l:loading_text = printf('> 🤖 [追问 #%d] 正在思考 "%s" ...', l:state.turn, l:preview_q)
  let l:q_lines = split(l:q, '\r\?\n', 1)
  let l:append_lines = ['', '---', '', '### 追问 #' . l:state.turn . '：' . l:q_lines[0]]
  if len(l:q_lines) > 1
    call extend(l:append_lines, l:q_lines[1:])
  endif
  call extend(l:append_lines, ['', l:loading_text])
  call appendbufline(l:bufnr, '$', l:append_lines)
  normal! G

  let l:req = {
    \ 'agent': l:state.agent,
    \ 'session_id': get(l:state, 'session_id', ''),
    \ 'record_id': get(l:state, 'record_id', ''),
    \ 'cwd': l:state.cwd,
    \ 'file': l:state.file,
    \ 'line': l:state.line,
    \ 'symbol': l:state.symbol,
    \ 'question': l:q,
    \ }
  call s:launch_job(l:bufnr, l:req, l:loading_text)
endfunction

function! herdr_ai#followup() abort
  if !exists('b:herdr_ai_state')
    echohl WarningMsg | echom '当前窗口不是 AI 分析 Tab' | echohl None
    return
  endif
  let l:state = b:herdr_ai_state
  if get(l:state, 'busy', 0)
    echohl WarningMsg | echom 'AI 正在思考上一条问题，请稍候...' | echohl None
    return
  endif
  let l:q = input('追问 (' . l:state.agent . ')> ')
  call s:send_followup_text(l:q)
endfunction

function! herdr_ai#choose_option(idx) abort
  if !exists('b:herdr_ai_state')
    return
  endif
  let l:opts = get(b:herdr_ai_state, 'options', [])
  if a:idx < 1 || a:idx > len(l:opts)
    echohl WarningMsg | echom printf('当前没有第 %d 个快捷选项（共有 %d 项）', a:idx, len(l:opts)) | echohl None
    return
  endif
  call s:send_followup_text(printf('我选择第 %d 项：%s', a:idx, l:opts[a:idx - 1]))
endfunction

function! s:options_sink(lines) abort
  if empty(a:lines)
    return
  endif
  let l:chosen = []
  let l:want_custom = 0
  for l:ln in a:lines
    let l:parts = split(l:ln, "\t")
    if empty(l:parts)
      continue
    endif
    if l:parts[0] ==# '__CUSTOM__'
      let l:want_custom = 1
      continue
    endif
    let l:txt = substitute(get(l:parts, 1, l:parts[0]), '^\[\d\+\]\s*', '', '')
    if !empty(l:txt)
      call add(l:chosen, l:txt)
    endif
  endfor
  if l:want_custom && exists('b:herdr_ai_state')
    let l:custom_q = trim(input('自定义追问 (' . b:herdr_ai_state.agent . ')> '))
    if !empty(l:custom_q)
      call add(l:chosen, l:custom_q)
    endif
  endif
  if len(l:chosen) == 1
    call s:send_followup_text(l:chosen[0])
  elseif len(l:chosen) > 1
    call s:send_followup_text("请一并解答以下几点：\n- " . join(l:chosen, "\n- "))
  endif
endfunction

function! herdr_ai#pick_options() abort
  if !exists('b:herdr_ai_state')
    return
  endif
  let l:opts = get(b:herdr_ai_state, 'options', [])
  let l:items = []
  for l:i in range(len(l:opts))
    call add(l:items, printf("%d\t[%d] %s", l:i + 1, l:i + 1, l:opts[l:i]))
  endfor
  call add(l:items, "__CUSTOM__\t[自定义输入追问...]")

  let l:spec = {
    \ 'source': l:items,
    \ 'sink*': function('s:options_sink'),
    \ 'options': [
    \   '--multi',
    \   '--delimiter', "\t",
    \   '--with-nth', '2..',
    \   '--tiebreak=index',
    \   '--prompt', '选择追问选项 (Tab 可多选)> ',
    \ ],
    \ }
  call fzf#run(fzf#wrap('herdr_ai_opts', l:spec, 0))
endfunction

function! s:open_code_ref(cwd, file, lnum) abort
  let l:target = filereadable(a:file) ? a:file : (a:cwd . '/' . a:file)
  if !filereadable(l:target)
    echohl WarningMsg | echom '文件不存在: ' . l:target | echohl None
    return
  endif
  execute 'botright split' fnameescape(l:target)
  call cursor(max([1, str2nr(a:lnum)]), 1)
  normal! zvzz
endfunction

function! s:code_ref_sink(cwd, line) abort
  let l:parts = split(a:line, "\t")
  if empty(l:parts)
    return
  endif
  let l:m = matchlist(l:parts[0], '^\(.\+\):\(\d\+\)$')
  if empty(l:m)
    return
  endif
  call s:open_code_ref(a:cwd, l:m[1], str2nr(l:m[2]))
endfunction

function! s:scan_buffer_code_refs(cwd) abort
  let l:refs = []
  let l:seen = {}
  for l:line in getline(1, '$')
    let l:fm = matchlist(l:line, '\([A-Za-z0-9_./-]\+\.[A-Za-z0-9_+-]\+\):\(\d\+\)')
    if empty(l:fm)
      continue
    endif
    let l:f = l:fm[1]
    let l:lnum = max([1, str2nr(l:fm[2])])
    let l:target = filereadable(l:f) ? l:f : (a:cwd . '/' . l:f)
    if !filereadable(l:target)
      continue
    endif
    let l:key = l:f . ':' . l:lnum
    if has_key(l:seen, l:key)
      continue
    endif
    let l:seen[l:key] = 1
    let l:desc = trim(substitute(l:line, '^.*' . escape(l:fm[0], '/\.*[]^$~') . '`\?\s*[-—–:：|]*\s*', '', ''))
    call add(l:refs, { 'file': l:f, 'line': l:lnum, 'desc': l:desc })
  endfor
  return l:refs
endfunction

function! herdr_ai#pick_code_refs() abort
  if !exists('b:herdr_ai_state')
    echohl WarningMsg | echom '当前窗口不是 AI 分析 Tab' | echohl None
    return
  endif
  let l:cwd = get(b:herdr_ai_state, 'cwd', getcwd())
  let l:refs = get(b:herdr_ai_state, 'code_refs', [])
  if empty(l:refs)
    let l:refs = s:scan_buffer_code_refs(l:cwd)
  endif
  if empty(l:refs)
    echohl WarningMsg | echom '当前回答中暂未提取到可跳转的项目代码位置' | echohl None
    return
  endif

  let l:source = []
  for l:i in range(len(l:refs))
    let l:ref = l:refs[l:i]
    let l:file = l:ref.file
    let l:lnum = max([1, str2nr(get(l:ref, 'line', 1))])
    let l:full = filereadable(l:file) ? l:file : (l:cwd . '/' . l:file)
    let l:desc = get(l:ref, 'desc', '')
    let l:desc_str = empty(l:desc) ? '' : (' — ' . l:desc)
    let l:disp = printf("\x1b[33m[C%d]\x1b[0m \x1b[36m%s\x1b[0m:\x1b[32m%d\x1b[0m%s", l:i + 1, l:file, l:lnum, l:desc_str)
    call add(l:source, printf("%s:%d\t%d\t%s", l:full, l:lnum, l:lnum, l:disp))
  endfor

  let l:spec = fzf#vim#with_preview({
    \ 'source': l:source,
    \ 'sink': {line -> s:code_ref_sink(l:cwd, line)},
    \ 'placeholder': '{1}',
    \ 'options': [
    \   '--ansi',
    \   '-d', "\t",
    \   '--with-nth', '3..',
    \   '--tiebreak=index',
    \   '--prompt', '涉及的代码位置 (Enter 打开跳转)> ',
    \   '--preview-window', '+{2}-/2',
    \ ],
    \ })
  call fzf#run(fzf#wrap('herdr_ai_refs', l:spec, 0))
endfunction

function! herdr_ai#enter_action() abort
  let l:line = getline('.')
  " 0. 光标在涉及代码位置行: > `[C1]` `path/to/file:line` ...
  let l:cm = matchlist(l:line, '^>\s*`\[C\d\+\]`\s*`\([^`]\+\):\(\d\+\)`')
  if !empty(l:cm)
    let l:cwd = exists('b:herdr_ai_state') ? get(b:herdr_ai_state, 'cwd', getcwd()) : getcwd()
    call s:open_code_ref(l:cwd, l:cm[1], str2nr(l:cm[2]))
    return
  endif
  " 1. 光标在快捷选项行: > `[1]` ...
  let l:m = matchlist(l:line, '^>\s*`\[\(\d\+\)\]`\s*\(.\+\)$')
  if !empty(l:m)
    call s:send_followup_text(printf('我选择第 %s 项：%s', l:m[1], trim(l:m[2])))
    return
  endif
  " 2. 光标在文件路径:行号上 -> 在分屏打开源码
  let l:fm = matchlist(l:line, '\([A-Za-z0-9_./-]\+\.[A-Za-z0-9_+-]\+\):\(\d\+\)')
  if !empty(l:fm)
    let l:cwd = exists('b:herdr_ai_state') ? get(b:herdr_ai_state, 'cwd', getcwd()) : getcwd()
    let l:target = filereadable(l:fm[1]) ? l:fm[1] : (l:cwd . '/' . l:fm[1])
    if filereadable(l:target)
      call s:open_code_ref(l:cwd, l:fm[1], str2nr(l:fm[2]))
      return
    endif
  endif
  " 3. 光标在 Markdown 编号选项行: 1. ...
  let l:m2 = matchlist(l:line, '^\s*\d\+[\.\)、]\s\+\(.\+\)$')
  if !empty(l:m2) && l:m2[1] !~# '^\*\*\(具体作用\|使用方法\|在整个项目里的作用\|在项目中的作用\|调用的代码层级关系\|核心总结\)\*\*'
    call s:send_followup_text(substitute(l:m2[1], '\*\*', '', 'g'))
    return
  endif
  " 4. 回退到 gf
  silent! normal! gf
endfunction

function! s:pick_agent(ctx) abort
  let l:items = [
    \ "agy\tagy — Antigravity 无头会话（默认推荐，纯净 Markdown + 追问）",
    \ "claude\tclaude — Claude Code 无头会话（纯净 Markdown + 追问）",
    \ "codex\tcodex — Codex CLI 无头会话（纯净 Markdown + 追问）",
    \ ]

  if executable('python3') && filereadable(s:script_path)
    try
      let l:self_id = exists('$HC_TERMINAL_ID') ? $HC_TERMINAL_ID : ''
      let l:raw = system(printf('python3 %s --list-windows %s %s', shellescape(s:script_path), shellescape(l:self_id), shellescape(a:ctx.cwd)))
      let l:wins = json_decode(l:raw)
      if type(l:wins) == type([])
        for l:w in l:wins
          let l:scope = get(l:w, 'scope', 'Herdr 窗口')
          call add(l:items, printf("%s\t%s: %s", l:w.id, l:scope, l:w.label))
        endfor
      endif
    catch
    endtry
  endif

  let l:spec = {
    \ 'source': l:items,
    \ 'sink': {line -> s:open_ai_tab(a:ctx, split(line, "\t")[0])},
    \ 'options': [
    \   '--delimiter', "\t",
    \   '--with-nth', '2..',
    \   '--tiebreak=index',
    \   '--prompt', '选择 AI Agent (' . a:ctx.symbol . ')> ',
    \ ],
    \ }
  call fzf#run(fzf#wrap('herdr_ai', l:spec, 0))
endfunction

function! s:query_history(cwd, file, symbol) abort
  if !executable('python3') || !filereadable(s:script_path) || empty(a:cwd)
    return []
  endif
  try
    let l:cmd = printf('python3 %s --query-history %s %s %s',
          \ shellescape(s:script_path),
          \ shellescape(a:cwd),
          \ shellescape(a:file),
          \ shellescape(a:symbol))
    let l:raw = system(l:cmd)
    let l:data = json_decode(l:raw)
    return type(l:data) == type([]) ? l:data : []
  catch
    return []
  endtry
endfunction

function! s:history_or_new_sink(ctx, rec_map, default_agent, line) abort
  let l:parts = split(a:line, "\t")
  if empty(l:parts)
    return
  endif
  let l:key = l:parts[0]
  if l:key ==# 'NEW_DEFAULT'
    call s:open_ai_tab(a:ctx, a:default_agent)
  elseif l:key ==# 'NEW_PICK'
    call s:pick_agent(a:ctx)
  elseif has_key(a:rec_map, l:key)
    call s:open_history_record(a:rec_map[l:key], a:ctx)
  endif
endfunction

function! herdr_ai#ask(mode, pick_agent) abort
  let l:ctx = s:extract_context(a:mode)
  let l:default_agent = get(g:, 'herdr_ai_last_agent', get(g:, 'herdr_ai_default_agent', 'agy'))

  if !empty(l:ctx.symbol) && l:ctx.file !=# '[No Name]'
    let l:records = s:query_history(l:ctx.cwd, l:ctx.file, l:ctx.symbol)
    if !empty(l:records)
      let l:items = []
      let l:rec_map = {}
      for l:rec in l:records
        let l:id = 'HIST:' . l:rec.id
        let l:rec_map[l:id] = l:rec
        let l:turns = get(l:rec, 'turns', 0)
        let l:turn_tag = l:turns > 0 ? printf(' | 追问:%d', l:turns) : ''
        let l:disp = printf("📄 [历史诊断 %s | %s%s] 直接查看（免算力，可继续追问）",
              \ get(l:rec, 'updated_at', ''),
              \ get(l:rec, 'agent', 'agy'),
              \ l:turn_tag)
        call add(l:items, printf("%s\t%s\t%s", l:id, get(l:rec, 'md_path', '[No Name]'), l:disp))
      endfor
      if a:pick_agent
        call add(l:items, "NEW_PICK\t[No Name]\t🤖 [重新诊断 (选模型)] 选择 agy / claude / codex / Herdr窗口 重新分析")
        call add(l:items, printf("NEW_DEFAULT\t[No Name]\t🔄 [重新诊断] 使用默认/上次 Agent (%s) 重新分析", l:default_agent))
      else
        call add(l:items, printf("NEW_DEFAULT\t[No Name]\t🔄 [重新诊断] 使用默认/上次 Agent (%s) 重新分析", l:default_agent))
        call add(l:items, "NEW_PICK\t[No Name]\t🤖 [重新诊断 (选模型)] 选择 agy / claude / codex / Herdr窗口 重新分析")
      endif

      let l:spec = fzf#vim#with_preview({
        \ 'source': l:items,
        \ 'sink': {line -> s:history_or_new_sink(l:ctx, l:rec_map, l:default_agent, line)},
        \ 'placeholder': '{2}',
        \ 'options': [
        \   '-d', "\t",
        \   '--with-nth', '3..',
        \   '--tiebreak=index',
        \   '--prompt', printf('已存在 `%s` 诊断记录> ', l:ctx.symbol),
        \ ],
        \ })
      call fzf#run(fzf#wrap('herdr_ai_hist', l:spec, 0))
      return
    endif
  endif

  if a:pick_agent
    call s:pick_agent(l:ctx)
  else
    call s:open_ai_tab(l:ctx, l:default_agent)
  endif
endfunction

function! herdr_ai#ask_question(mode, pick_agent, ...) abort
  let l:default_agent = get(g:, 'herdr_ai_last_agent', get(g:, 'herdr_ai_default_agent', 'agy'))
  let l:q = a:0 >= 1 ? trim(a:1) : ''
  if empty(l:q)
    let l:prompt = a:pick_agent ? '问 AI (稍后选模型)> ' : printf('问 AI (%s)> ', l:default_agent)
    let l:q = trim(input(l:prompt))
  endif
  if empty(l:q)
    return
  endif

  let l:ctx = s:extract_context(a:mode)
  if a:mode !=# 'v'
    let l:ctx.code = ''
  endif
  let l:ctx.kind = 'qa'
  let l:ctx.question = l:q
  let l:ctx.symbol = strcharpart(l:q, 0, 32)

  if a:pick_agent
    call s:pick_agent(l:ctx)
  else
    call s:open_ai_tab(l:ctx, l:default_agent)
  endif
endfunction

function! s:do_send_ref_job(target_id, full_path, s_line, e_line, agent_cwd, agent_label) abort
  let l:state = {'out': [], 'done': 0}
  call job_start([
        \ 'python3', s:script_path, '--send-ref',
        \ a:target_id, a:full_path, string(a:s_line), string(a:e_line), a:agent_cwd
        \ ], {
        \ 'in_io': 'null',
        \ 'err_io': 'null',
        \ 'out_cb': {ch, msg -> add(l:state.out, msg)},
        \ 'close_cb': {ch -> s:on_send_ref_done(l:state, a:agent_label)},
        \ })
endfunction

function! s:on_send_ref_done(state, agent_label) abort
  if a:state.done
    return
  endif
  let a:state.done = 1
  try
    let l:res = json_decode(join(a:state.out, "\n"))
    let l:ref = get(l:res, 'ref', '')
    if get(l:res, 'pasted', v:false)
      echomsg printf('🚀 已发送 %s 到 %s 输入框', l:ref, a:agent_label)
    else
      echomsg printf('📋 已复制 %s 到剪贴板（可直接在 Agent 窗口粘贴）', l:ref)
    endif
  catch
  endtry
endfunction

function! s:on_list_agents_for_send(state, full_path, s_line, e_line, force_pick) abort
  if a:state.done
    return
  endif
  let a:state.done = 1
  let l:wins = []
  try
    let l:wins = json_decode(join(a:state.out, "\n"))
  catch
  endtry
  if type(l:wins) != type([]) || empty(l:wins)
    let l:loc = a:e_line > a:s_line ? printf('@%s:%d-%d', a:full_path, a:s_line, a:e_line) : printf('@%s:%d', a:full_path, a:s_line)
    call setreg('"', l:loc . ' ', 'v')
    echohl WarningMsg | echom '未检测到运行中的 Herdr Agent 窗口，已复制位置: ' . l:loc | echohl None
    return
  endif

  " 非强制选择时：若最高优先级（同分屏 Tab / 同工作区 / 同项目目录）恰好只有 1 个 Agent，直接发送
  if !a:force_pick
    let l:best_prio = get(l:wins[0], 'priority', 9)
    if l:best_prio <= 3
      let l:top_matches = filter(copy(l:wins), 'get(v:val, "priority", 9) == l:best_prio')
      if len(l:top_matches) == 1
        let l:w = l:top_matches[0]
        call s:do_send_ref_job(l:w.id, a:full_path, a:s_line, a:e_line, get(l:w, 'cwd', ''), l:w.label)
        return
      endif
    elseif len(l:wins) == 1
      let l:w = l:wins[0]
      call s:do_send_ref_job(l:w.id, a:full_path, a:s_line, a:e_line, get(l:w, 'cwd', ''), l:w.label)
      return
    endif
  endif

  let l:items = []
  let l:win_map = {}
  for l:w in l:wins
    let l:win_map[l:w.id] = l:w
    call add(l:items, printf("%s\t%s: %s", l:w.id, get(l:w, 'scope', 'Agent'), l:w.label))
  endfor
  let l:loc_tag = a:e_line > a:s_line ? printf('%s:%d-%d', fnamemodify(a:full_path, ':t'), a:s_line, a:e_line) : printf('%s:%d', fnamemodify(a:full_path, ':t'), a:s_line)
  let l:spec = {
    \ 'source': l:items,
    \ 'sink': {line -> s:do_send_ref_job(split(line, "\t")[0], a:full_path, a:s_line, a:e_line, get(get(l:win_map, split(line, "\t")[0], {}), 'cwd', ''), get(get(l:win_map, split(line, "\t")[0], {}), 'label', 'Agent'))},
    \ 'options': [
    \   '--delimiter', "\t",
    \   '--with-nth', '2..',
    \   '--tiebreak=index',
    \   '--prompt', printf('发送 @%s 到哪个 Agent 输入框> ', l:loc_tag),
    \ ],
    \ }
  call fzf#run(fzf#wrap('herdr_send_ref', l:spec, 0))
endfunction

function! s:do_send_multi_job(target_id, items, suffix, agent_cwd, agent_label) abort
  let l:req_file = tempname() . '.json'
  call writefile([json_encode({
        \ 'target_id': a:target_id,
        \ 'items': a:items,
        \ 'agent_cwd': a:agent_cwd,
        \ 'suffix': a:suffix,
        \ })], l:req_file)
  let l:state = {'out': [], 'done': 0}
  call job_start(['python3', s:script_path, '--send-multi', l:req_file], {
        \ 'in_io': 'null',
        \ 'err_io': 'null',
        \ 'out_cb': {ch, msg -> add(l:state.out, msg)},
        \ 'close_cb': {ch -> s:on_send_ref_done(l:state, a:agent_label)},
        \ })
endfunction

function! s:on_list_agents_for_multi(state, items, suffix, tag_label, force_pick) abort
  if a:state.done
    return
  endif
  let a:state.done = 1
  let l:wins = []
  try
    let l:wins = json_decode(join(a:state.out, "\n"))
  catch
  endtry
  if type(l:wins) != type([]) || empty(l:wins)
    let l:toks = []
    for l:it in a:items
      let l:f = get(l:it, 'full_file', get(l:it, 'file', ''))
      let l:s = get(l:it, 'start_line', get(l:it, 'line', 1))
      let l:e = get(l:it, 'end_line', l:s)
      call add(l:toks, l:e > l:s ? printf('@%s:%d-%d', l:f, l:s, l:e) : printf('@%s:%d', l:f, l:s))
    endfor
    let l:raw_str = trim(join(l:toks, ' ') . ' ' . a:suffix)
    call setreg('"', l:raw_str . ' ', 'v')
    echohl WarningMsg | echom '未检测到运行中的 Herdr Agent 窗口，已复制到寄存器: ' . l:raw_str | echohl None
    return
  endif

  if !a:force_pick
    let l:best_prio = get(l:wins[0], 'priority', 9)
    if l:best_prio <= 3
      let l:top_matches = filter(copy(l:wins), 'get(v:val, "priority", 9) == l:best_prio')
      if len(l:top_matches) == 1
        let l:w = l:top_matches[0]
        call s:do_send_multi_job(l:w.id, a:items, a:suffix, get(l:w, 'cwd', ''), l:w.label)
        return
      endif
    elseif len(l:wins) == 1
      let l:w = l:wins[0]
      call s:do_send_multi_job(l:w.id, a:items, a:suffix, get(l:w, 'cwd', ''), l:w.label)
      return
    endif
  endif

  let l:menu = []
  let l:win_map = {}
  for l:w in l:wins
    let l:win_map[l:w.id] = l:w
    call add(l:menu, printf("%s\t%s: %s", l:w.id, get(l:w, 'scope', 'Agent'), l:w.label))
  endfor
  let l:spec = {
    \ 'source': l:menu,
    \ 'sink': {line -> s:do_send_multi_job(split(line, "\t")[0], a:items, a:suffix, get(get(l:win_map, split(line, "\t")[0], {}), 'cwd', ''), get(get(l:win_map, split(line, "\t")[0], {}), 'label', 'Agent'))},
    \ 'options': [
    \   '--delimiter', "\t",
    \   '--with-nth', '2..',
    \   '--tiebreak=index',
    \   '--prompt', printf('发送 %s 到哪个 Agent 输入框> ', a:tag_label),
    \ ],
    \ }
  call fzf#run(fzf#wrap('herdr_send_multi', l:spec, 0))
endfunction

function! herdr_ai#mark_context(mode) abort
  let l:ctx = s:extract_context(a:mode)
  if empty(get(l:ctx, 'full_file', '')) || l:ctx.file ==# '[No Name]'
    echohl WarningMsg | echom '当前窗口不是已保存的代码文件，无法标记上下文' | echohl None
    return
  endif
  if !exists('g:herdr_ai_marks') || type(g:herdr_ai_marks) != type([])
    let g:herdr_ai_marks = []
  endif
  " 相同文件且行号区间完全一致时更新而不重复追加
  call filter(g:herdr_ai_marks, '!(v:val.full_file ==# l:ctx.full_file && v:val.start_line == l:ctx.start_line && v:val.end_line == l:ctx.end_line)')
  call add(g:herdr_ai_marks, l:ctx)
  let l:rng = l:ctx.end_line > l:ctx.start_line ? printf('%s:%d-%d', l:ctx.file, l:ctx.start_line, l:ctx.end_line) : printf('%s:%d', l:ctx.file, l:ctx.start_line)
  echomsg printf('📌 已加入评估暂存篮 [共 %d 处]：%s（<Space>ap 评估方案 | <Space>as 批量发给 Agent | <Space>ab 查看/清空）', len(g:herdr_ai_marks), l:rng)
endfunction

function! herdr_ai#clear_marks() abort
  let g:herdr_ai_marks = []
  echomsg '🗑️ 已清空评估暂存篮'
endfunction

function! s:marks_sink(line) abort
  let l:parts = split(a:line, "\t")
  if empty(l:parts)
    return
  endif
  if l:parts[0] ==# '__CLEAR__'
    call herdr_ai#clear_marks()
    return
  endif
  let l:m = matchlist(l:parts[0], '^\(.\+\):\(\d\+\)$')
  if !empty(l:m) && filereadable(l:m[1])
    execute 'edit' fnameescape(l:m[1])
    call cursor(str2nr(l:m[2]), 1)
    normal! zvzz
  endif
endfunction

function! herdr_ai#manage_marks() abort
  let l:marks = get(g:, 'herdr_ai_marks', [])
  if empty(l:marks)
    echohl WarningMsg | echom '评估暂存篮当前为空（可在代码处按 <Space>am 标记关键函数或选中代码）' | echohl None
    return
  endif
  let l:src = [printf("__CLEAR__\t1\t\x1b[31m[🗑️ 清空全部暂存标记（共 %d 处）]\x1b[0m", len(l:marks))]
  for l:i in range(len(l:marks))
    let l:mk = l:marks[l:i]
    let l:rng = l:mk.end_line > l:mk.start_line ? printf('%d-%d', l:mk.start_line, l:mk.end_line) : string(l:mk.start_line)
    let l:sym = empty(get(l:mk, 'symbol', '')) ? '' : (' (' . l:mk.symbol . ')')
    let l:disp = printf("\x1b[33m[M%d]\x1b[0m \x1b[36m%s\x1b[0m:\x1b[32m%s\x1b[0m%s", l:i + 1, l:mk.file, l:rng, l:sym)
    call add(l:src, printf("%s:%d\t%d\t%s", l:mk.full_file, l:mk.start_line, l:mk.start_line, l:disp))
  endfor
  let l:spec = fzf#vim#with_preview({
    \ 'source': l:src,
    \ 'sink': function('s:marks_sink'),
    \ 'placeholder': '{1}',
    \ 'options': [
    \   '--ansi',
    \   '-d', "\t",
    \   '--with-nth', '3..',
    \   '--tiebreak=index',
    \   '--prompt', '评估暂存篮 (Enter 跳转或清空)> ',
    \   '--preview-window', '+{2}-/2',
    \ ],
    \ })
  call fzf#run(fzf#wrap('herdr_ai_marks', l:spec, 0))
endfunction

function! herdr_ai#plan(mode, pick_agent, ...) abort
  let l:default_agent = get(g:, 'herdr_ai_last_agent', get(g:, 'herdr_ai_default_agent', 'agy'))
  let l:marks = copy(get(g:, 'herdr_ai_marks', []))
  let l:ctx = s:extract_context(a:mode)

  if a:0 >= 1 && !empty(trim(a:1))
    let l:q = trim(a:1)
  else
    let l:m_hint = !empty(l:marks) ? printf(' [已含暂存篮 %d 处]', len(l:marks)) : ''
    let l:prompt = printf('评估诉求%s (回车=全面评估风险与优化方案，Ctrl-C 取消)> ', l:m_hint)
    try
      let l:q = trim(input(l:prompt))
    catch /^Vim:Interrupt$/
      echo ''
      return
    endtry
  endif

  if !empty(l:marks)
    if !empty(get(l:ctx, 'full_file', '')) && l:ctx.file !=# '[No Name]'
      let l:already = 0
      for l:mk in l:marks
        if l:mk.full_file ==# l:ctx.full_file && l:ctx.line >= l:mk.start_line && l:ctx.line <= l:mk.end_line
          let l:already = 1
          break
        endif
      endfor
      if !l:already
        call add(l:marks, copy(l:ctx))
      endif
    endif
    let g:herdr_ai_marks = []
    let l:ctx.marks = l:marks
  endif

  let l:ctx.kind = 'plan'
  let l:ctx.question = l:q
  if !empty(l:q)
    let l:ctx.symbol = strcharpart(l:q, 0, 32)
  elseif empty(l:ctx.symbol)
    let l:ctx.symbol = '代码评估'
  endif

  if a:pick_agent
    call s:pick_agent(l:ctx)
  else
    call s:open_ai_tab(l:ctx, l:default_agent)
  endif
endfunction

function! herdr_ai#execute_plan() abort
  if !exists('b:herdr_ai_state')
    echohl WarningMsg | echom '当前窗口不是 AI 评估/分析 Tab' | echohl None
    return
  endif
  let l:state = b:herdr_ai_state
  if get(l:state, 'busy', 0)
    echohl WarningMsg | echom 'AI 正在运行中，请稍候...' | echohl None
    return
  endif
  try
    let l:note = trim(input(printf('确认由 [%s] 实施修改 (可输入方案号/补充要求，直接回车=按推荐方案实施，Ctrl-C 取消)> ', l:state.agent)))
  catch /^Vim:Interrupt$/
    echo ''
    return
  endtry

  " 实施前先把已修改的普通代码 buffer 自动保存，确保快照与磁盘一致
  silent! wall

  let l:state.turn += 1
  let l:state.busy = 1
  let l:state.options = []
  let b:herdr_ai_state = l:state

  let l:bufnr = bufnr('%')
  let l:note_disp = empty(l:note) ? '按评估推荐方案执行' : l:note
  let l:loading_text = printf('> 🛠️ [第二阶段·实施 #%d] 正在备份工作区快照并由 [%s] 实施代码修改（%s）...', l:state.turn, l:state.agent, strcharpart(l:note_disp, 0, 30))
  let l:append_lines = ['', '---', '', '### 🚀 方案实施 #' . l:state.turn . '（' . l:note_disp . '）', '', l:loading_text]
  call appendbufline(l:bufnr, '$', l:append_lines)
  normal! G

  let l:req = {
    \ 'action': 'execute',
    \ 'agent': l:state.agent,
    \ 'session_id': get(l:state, 'session_id', ''),
    \ 'record_id': get(l:state, 'record_id', ''),
    \ 'cwd': l:state.cwd,
    \ 'file': l:state.file,
    \ 'line': l:state.line,
    \ 'symbol': l:state.symbol,
    \ 'question': l:note,
    \ }
  call s:launch_job(l:bufnr, l:req, l:loading_text)
endfunction

function! herdr_ai#delegate_plan_to_herdr() abort
  if !exists('b:herdr_ai_state')
    echohl WarningMsg | echom '当前窗口不是 AI 评估/分析 Tab' | echohl None
    return
  endif
  let l:state = b:herdr_ai_state
  let l:md_path = get(l:state, 'md_path', '')
  if empty(l:md_path) && !empty(get(l:state, 'record_id', ''))
    try
      let l:raw = system(printf('python3 %s --get-record %s %s', shellescape(s:script_path), shellescape(l:state.cwd), shellescape(l:state.record_id)))
      let l:d = json_decode(l:raw)
      if type(l:d) == type({}) && get(l:d, 'ok', v:false)
        let l:md_path = get(get(l:d, 'record', {}), 'md_path', '')
        let b:herdr_ai_state.md_path = l:md_path
      endif
    catch
    endtry
  endif
  if empty(l:md_path) || !filereadable(l:md_path)
    echohl WarningMsg | echom '评估方案尚未生成完毕或历史文件不存在' | echohl None
    return
  endif

  let l:items = [{'full_file': l:md_path, 'start_line': 1, 'end_line': 1}]
  let l:suffix = '请严格按照这份评估方案实施代码修改，完成后运行相关检查并汇总改动'
  let l:self_id = exists('$HC_TERMINAL_ID') ? $HC_TERMINAL_ID : ''
  let l:jstate = {'out': [], 'done': 0}
  call job_start(['python3', s:script_path, '--list-windows', l:self_id, l:state.cwd], {
    \ 'in_io': 'null',
    \ 'err_io': 'null',
    \ 'out_cb': {ch, msg -> add(l:jstate.out, msg)},
    \ 'close_cb': {ch -> s:on_list_agents_for_multi(l:jstate, l:items, l:suffix, '评估方案', 0)},
    \ })
endfunction

function! s:on_undo_exec_done(bufnr, jstate) abort
  if a:jstate.done
    return
  endif
  let a:jstate.done = 1
  let l:res = {}
  try
    let l:res = json_decode(join(a:jstate.out, "\n"))
  catch
  endtry
  if type(l:res) == type({}) && get(l:res, 'ok', v:false)
    let l:rev = get(l:res, 'reverted', [])
    let l:snap = get(l:res, 'snap_id', '')
    if bufexists(a:bufnr)
      call appendbufline(a:bufnr, '$', [
            \ '',
            \ printf('> ⏪ **已无损回滚快照 `%s`**：恢复了 %d 个文件（你实施前原有的本地修改已完整保留）。', l:snap, len(l:rev)),
            \ ])
      let l:st = getbufvar(a:bufnr, 'herdr_ai_state', {})
      if type(l:st) == type({})
        let l:st.last_snapshot = ''
        call setbufvar(a:bufnr, 'herdr_ai_state', l:st)
      endif
    endif
    silent! checktime
    if exists(':GitGutterAll')
      silent! GitGutterAll
    endif
    echomsg printf('⏪ 已无损回滚快照 %s（恢复 %d 个文件）', l:snap, len(l:rev))
  else
    let l:err = type(l:res) == type({}) ? get(l:res, 'error', '回滚失败') : '回滚失败'
    echohl WarningMsg | echom '无法回滚: ' . l:err | echohl None
  endif
endfunction

function! herdr_ai#undo_execution() abort
  if !exists('b:herdr_ai_state')
    return
  endif
  let l:state = b:herdr_ai_state
  if get(l:state, 'busy', 0)
    echohl WarningMsg | echom 'AI 正在运行中，请稍候...' | echohl None
    return
  endif
  let l:rec_id = get(l:state, 'record_id', '')
  let l:snap_id = get(l:state, 'last_snapshot', '')
  if empty(l:rec_id) && empty(l:snap_id)
    echohl WarningMsg | echom '当前评估记录尚未执行过代码实施，没有可回滚的快照' | echohl None
    return
  endif
  let l:ans = input('确认回滚上一轮 AI 实施的代码改动（保留实施前你自己的本地修改）？[y/N] ')
  if l:ans !~? '^y'
    echo '已取消回滚'
    return
  endif
  let l:bufnr = bufnr('%')
  let l:jstate = {'out': [], 'done': 0}
  call job_start(['python3', s:script_path, '--restore-snapshot', l:state.cwd, l:rec_id, l:snap_id], {
    \ 'in_io': 'null',
    \ 'err_io': 'null',
    \ 'out_cb': {ch, msg -> add(l:jstate.out, msg)},
    \ 'close_cb': {ch -> s:on_undo_exec_done(l:bufnr, l:jstate)},
    \ })
endfunction

function! herdr_ai#send_to_agent(mode, force_pick) abort
  let l:marks = get(g:, 'herdr_ai_marks', [])
  if a:mode !=# 'v' && !empty(l:marks)
    let l:items = copy(l:marks)
    let g:herdr_ai_marks = []
    let l:cwd = s:resolve_current_cwd()
    let l:self_id = exists('$HC_TERMINAL_ID') ? $HC_TERMINAL_ID : ''
    let l:jstate = {'out': [], 'done': 0}
    let l:tag = printf('暂存篮 %d 处代码', len(l:items))
    call job_start(['python3', s:script_path, '--list-windows', l:self_id, l:cwd], {
      \ 'in_io': 'null',
      \ 'err_io': 'null',
      \ 'out_cb': {ch, msg -> add(l:jstate.out, msg)},
      \ 'close_cb': {ch -> s:on_list_agents_for_multi(l:jstate, l:items, '', l:tag, a:force_pick)},
      \ })
    return
  endif

  let l:full_path = expand('%:p')
  if empty(l:full_path) || &buftype !=# ''
    echohl WarningMsg | echom '当前窗口不是普通代码文件，无法发送代码位置' | echohl None
    return
  endif
  if a:mode ==# 'v'
    if mode() =~# "[vV\<C-v>]"
      let l:l1 = line('v')
      let l:l2 = line('.')
      silent execute "normal! \<Esc>"
    else
      let l:l1 = line("'<")
      let l:l2 = line("'>")
    endif
    let l:s_line = min([l:l1, l:l2])
    let l:e_line = max([l:l1, l:l2])
  else
    let l:s_line = line('.')
    let l:e_line = l:s_line
  endif

  let l:cwd = s:resolve_current_cwd()
  let l:self_id = exists('$HC_TERMINAL_ID') ? $HC_TERMINAL_ID : ''
  let l:state = {'out': [], 'done': 0}
  call job_start(['python3', s:script_path, '--list-windows', l:self_id, l:cwd], {
    \ 'in_io': 'null',
    \ 'err_io': 'null',
    \ 'out_cb': {ch, msg -> add(l:state.out, msg)},
    \ 'close_cb': {ch -> s:on_list_agents_for_send(l:state, l:full_path, l:s_line, l:e_line, a:force_pick)},
    \ })
endfunction

function! s:build_ai_menu_entries(mode) abort
  let l:marks_cnt = len(get(g:, 'herdr_ai_marks', []))
  let l:m_tag = l:marks_cnt > 0 ? printf(' (已攒 %d 处)', l:marks_cnt) : ''
  let l:entries = []

  if exists('b:herdr_ai_state') && a:mode !=# 'v'
    call extend(l:entries, [
      \ {'key': 'x', 'label': '[x] 后台直接实施当前方案        (或单按 x)', 'fn': {-> herdr_ai#execute_plan()}},
      \ {'key': 'w', 'label': '[w] 投递方案给 Herdr 窗口实施   (或单按 s)', 'fn': {-> herdr_ai#delegate_plan_to_herdr()}},
      \ {'key': 'u', 'label': '[u] 无损回滚上一轮 AI 实施      (或单按 u)', 'fn': {-> herdr_ai#undo_execution()}},
      \ {'key': 'f', 'label': '[f] 预览并跳转涉及的代码位置    (或单按 f)', 'fn': {-> herdr_ai#pick_code_refs()}},
      \ {'key': 'r', 'label': '[r] 继续自由追问 / 补充约束     (或单按 a)', 'fn': {-> herdr_ai#followup()}},
      \ {'key': 'd', 'label': '[d] 重新评估 / 重新诊断         (或单按 r)', 'fn': {-> herdr_ai#rediagnose()}},
      \ {'key': '',  'label': '────────────────────────────────────────────', 'fn': v:null},
      \ {'key': 'q', 'label': '[q] 新建项目自由提问            <Space>aq', 'fn': {-> herdr_ai#ask_question('n', 0)}},
      \ {'key': 'o', 'label': '[o] 新建项目自由提问（选模型）  <Space>ao', 'fn': {-> herdr_ai#ask_question('n', 1)}},
      \ {'key': 'h', 'label': '[h] 浏览本地评估与诊断历史      <Space>ah', 'fn': {-> herdr_ai#browse_history()}},
      \ ])
    return l:entries
  endif

  let l:m = a:mode
  call extend(l:entries, [
    \ {'key': 'p', 'label': '[p] 方案评估（默认模型）' . l:m_tag,            'fn': {-> herdr_ai#plan(l:m, 0)}},
    \ {'key': 'e', 'label': '[e] 方案评估（选模型）' . l:m_tag,              'fn': {-> herdr_ai#plan(l:m, 1)}},
    \ {'key': 'm', 'label': '[m] 加入待评估暂存篮' . l:m_tag,                'fn': {-> herdr_ai#mark_context(l:m)}},
    \ {'key': 'b', 'label': '[b] 查看 / 清空暂存篮' . l:m_tag,               'fn': {-> s:exit_vis_then({-> herdr_ai#manage_marks()})}},
    \ {'key': 's', 'label': '[s] 发送代码到旁边 Agent' . l:m_tag,            'fn': {-> herdr_ai#send_to_agent(l:m, 0)}},
    \ {'key': 't', 'label': '[t] 选终端窗口发送代码',                        'fn': {-> herdr_ai#send_to_agent(l:m, 1)}},
    \ {'key': 'q', 'label': '[q] 自由提问当前项目',                          'fn': {-> herdr_ai#ask_question(l:m, 0)}},
    \ {'key': 'o', 'label': '[o] 自由提问（选模型）',                        'fn': {-> herdr_ai#ask_question(l:m, 1)}},
    \ {'key': 'a', 'label': '[a] 分析当前方法（默认模型）',                  'fn': {-> s:exit_vis_for_ask(l:m, 0)}},
    \ {'key': 'i', 'label': '[i] 分析当前方法（选模型）',                    'fn': {-> s:exit_vis_for_ask(l:m, 1)}},
    \ {'key': 'h', 'label': '[h] 浏览本地评估与诊断历史',                    'fn': {-> s:exit_vis_then({-> herdr_ai#browse_history()})}},
    \ ])
  return l:entries
endfunction

function! s:exit_vis_then(Fn) abort
  if mode() =~# "[vV\<C-v>]"
    silent execute "normal! \<Esc>"
  endif
  call a:Fn()
endfunction

function! s:exit_vis_for_ask(mode, pick) abort
  if a:mode ==# 'v' && mode() =~# "[vV\<C-v>]"
    silent execute "normal! \<Esc>"
  endif
  call herdr_ai#ask(a:mode, a:pick)
endfunction

function! s:ai_menu_filter(entries, back_fn, winid, key) abort
  if a:key ==# "\<LeftMouse>"
    let l:pos = getmousepos()
    let l:p = popup_getpos(a:winid)
    let l:vis_row = l:pos.screenrow - l:p.core_line + 1
    let l:row = get(l:p, 'firstline', 1) - 1 + l:vis_row
    if l:pos.screencol >= l:p.col && l:pos.screencol < l:p.col + l:p.width
          \ && l:vis_row >= 1 && l:vis_row <= l:p.core_height
          \ && l:row >= 1 && l:row <= len(a:entries)
      if !empty(get(a:entries[l:row - 1], 'key', ''))
        call popup_close(a:winid, l:row)
      endif
    else
      call popup_close(a:winid, -1)
    endif
    return 1
  elseif a:key ==# "\<Esc>" || a:key ==# "\<C-c>" || a:key ==# ' '
    call popup_close(a:winid, -1)
    return 1
  elseif (a:key ==# "\<BS>" || a:key ==# "\<C-h>" || a:key ==# "\<Left>") && type(a:back_fn) == v:t_func
    call popup_close(a:winid, -2)
    return 1
  endif

  " 直接按对应字母快捷键立即执行
  for l:idx in range(len(a:entries))
    let l:hk = get(a:entries[l:idx], 'key', '')
    if !empty(l:hk) && a:key ==# l:hk
      call popup_close(a:winid, l:idx + 1)
      return 1
    endif
  endfor

  return popup_filter_menu(a:winid, a:key)
endfunction

function! s:ai_menu_cb(entries, back_fn, id, result) abort
  if a:result == -2 && type(a:back_fn) == v:t_func
    call a:back_fn()
    return
  endif
  if a:result < 1 || a:result > len(a:entries)
    return
  endif
  let l:item = a:entries[a:result - 1]
  let l:Fn = get(l:item, 'fn', v:null)
  if type(l:Fn) == v:t_func
    call timer_start(0, {-> l:Fn()})
  endif
endfunction

function! herdr_ai#open_menu(mode, ...) abort
  let l:Back_fn = a:0 >= 1 ? a:1 : v:null
  let l:entries = s:build_ai_menu_entries(a:mode)
  let l:labels = map(copy(l:entries), 'v:val.label')
  let l:back_tip = type(l:Back_fn) == v:t_func ? ' | Backspace 返回上级' : ''
  let l:title = a:mode ==# 'v'
        \ ? ' 🤖 AI 菜单 [选中模式]（按字母 或 j/k+Enter' . l:back_tip . '） '
        \ : ' 🤖 AI 菜单 [<Space>a]（按字母 或 j/k+Enter' . l:back_tip . '） '
  call popup_menu(l:labels, {
    \ 'title': l:title,
    \ 'line': 'cursor+1',
    \ 'col': 'cursor',
    \ 'pos': 'topleft',
    \ 'border': [],
    \ 'padding': [0, 2, 0, 2],
    \ 'highlight': 'Pmenu',
    \ 'filter': function('s:ai_menu_filter', [l:entries, l:Back_fn]),
    \ 'callback': function('s:ai_menu_cb', [l:entries, l:Back_fn]),
    \ })
endfunction

function! herdr_ai#browse_history() abort
  let l:cwd = s:resolve_current_cwd()
  let l:records = s:query_history(l:cwd, '', '')
  if empty(l:records)
    echohl WarningMsg | echom '当前项目 (.vim-ai) 暂无已保存的 AI 诊断记录' | echohl None
    return
  endif

  let l:items = []
  let l:rec_map = {}
  for l:rec in l:records
    let l:id = 'HIST:' . l:rec.id
    let l:rec_map[l:id] = l:rec
    let l:turns = get(l:rec, 'turns', 0)
    let l:turn_tag = l:turns > 0 ? printf(' | 追问:%d', l:turns) : ''
    let l:disp = printf("\x1b[36m%s:%d\x1b[0m :: \x1b[33m%s\x1b[0m  [%s | %s%s]",
          \ get(l:rec, 'file', ''),
          \ get(l:rec, 'line', 1),
          \ get(l:rec, 'symbol', ''),
          \ get(l:rec, 'agent', ''),
          \ get(l:rec, 'updated_at', ''),
          \ l:turn_tag)
    call add(l:items, printf("%s\t%s\t%s", l:id, get(l:rec, 'md_path', '[No Name]'), l:disp))
  endfor

  let l:ctx = { 'cwd': l:cwd, 'file': '', 'line': 1, 'symbol': '', 'code': '' }
  let l:spec = fzf#vim#with_preview({
    \ 'source': l:items,
    \ 'sink': {line -> s:open_history_record(l:rec_map[split(line, "\t")[0]], l:ctx)},
    \ 'placeholder': '{2}',
    \ 'options': [
    \   '--ansi',
    \   '-d', "\t",
    \   '--with-nth', '3..',
    \   '--tiebreak=index',
    \   '--prompt', '项目 AI 诊断历史 (.vim-ai)> ',
    \ ],
    \ })
  call fzf#run(fzf#wrap('herdr_ai_all_hist', l:spec, 0))
endfunction
