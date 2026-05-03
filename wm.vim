set nocompatible

let g:vimwm_windows = []
let g:vimwm_focused = 0
let g:vimwm_screen_w = 1200
let g:vimwm_screen_h = 800
let g:vimwm_mfact = 55
let g:vimwm_mod_mask = -1

let s:mod_bits = {'mod1': 8, 'mod4': 64, 'mod5': 128} " x modifier bits if pump didn’t override

function! s:M() abort " effective prefix mask from init/mapping_notify or VIMWM_MOD
  return g:vimwm_mod_mask >= 0 ? g:vimwm_mod_mask : get(s:mod_bits, $VIMWM_MOD, 128)
endfunction

function! s:menu_keysym() abort
  return $VIMWM_MENU_KEY ==# '' ? 0x64 : char2nr(tolower($VIMWM_MENU_KEY[0]))
endfunction

function! s:bindings() abort " [keysym, mod_mask, tag] : tags d/j/k/h/l/q
  let M = s:M()
  return [[s:menu_keysym(), M, 'd'], [0x6a, M, 'j'], [0x6b, M, 'k'],
        \ [0x68, M, 'h'], [0x6c, M, 'l'], [0x71, M, 'q']]
endfunction

function! s:wid(x) abort
  let s = trim(string(a:x))
  return s =~# '^0[xX]' ? str2nr(strpart(s, 2), 16) : float2nr(floor(str2float(s)))
endfunction

function! s:focus_fallback() abort
  if empty(g:vimwm_windows)
    let g:vimwm_focused = 0
  elseif index(g:vimwm_windows, g:vimwm_focused) < 0
    let g:vimwm_focused = g:vimwm_windows[0]
  endif
endfunction

function! s:layout() abort " master-stack tiling : returns configure/focus command string
  if empty(g:vimwm_windows)
    return ''
  endif
  let sw = g:vimwm_screen_w
  let sh = g:vimwm_screen_h
  let W = g:vimwm_windows
  let n = len(W)
  let mf = min([max([g:vimwm_mfact, 10]), 90])
  let c = []
  if n == 1
    call add(c, printf('configure 0x%x 0 0 %d %d', W[0], sw, sh))
  else
    let mw = max([1, min([sw * mf / 100, sw - 1])])
    let rw = sw - mw
    let sc = n - 1
    call add(c, printf('configure 0x%x 0 0 %d %d', W[0], mw, sh))
    for si in range(1, n - 1)
      call add(c, printf('configure 0x%x %d %d %d %d', W[si], mw, (si - 1) * sh / sc, rw, sh / sc))
    endfor
  endif
  call s:focus_fallback()
  if g:vimwm_focused
    call add(c, printf('focus 0x%x', g:vimwm_focused))
  endif
  return join(c, ';')
endfunction

function! s:fi() abort
  let k = index(g:vimwm_windows, g:vimwm_focused)
  return k < 0 ? 0 : k
endfunction

function! s:key(sym, st) abort
  for b in s:bindings()
    if b[0] == a:sym && b[1] == a:st
      let t = b[2]
      if t ==# 'd' | return 'spawn dmenu_run' | endif
      if t ==# 'q' | return 'quit' | endif
      if t ==# 'h' | let g:vimwm_mfact -= 5 | let g:vimwm_mfact = max([g:vimwm_mfact, 10]) | return s:layout() | endif
      if t ==# 'l' | let g:vimwm_mfact += 5 | let g:vimwm_mfact = min([g:vimwm_mfact, 90]) | return s:layout() | endif
      let n = len(g:vimwm_windows)
      if n < 2 | return 'noop' | endif
      let i = (s:fi() + (t ==# 'j' ? 1 : -1) + n) % n
      let g:vimwm_focused = g:vimwm_windows[i]
      return printf('focus 0x%x', g:vimwm_focused)
    endif
  endfor
  return 'noop'
endfunction

function! WM_Event(type, ...) abort " entry from x11-pump via --remote-expr
  if a:type ==# 'init'
    let g:vimwm_screen_w = +a:1
    let g:vimwm_screen_h = +a:2
    if a:0 >= 3
      let g:vimwm_mod_mask = +a:3
    endif
    return printf('grab_mod_all %d', s:M())
  elseif a:type ==# 'map'
    let w = s:wid(a:1)
    if w <= 0 | return 'map' | endif
    if index(g:vimwm_windows, w) < 0 | call add(g:vimwm_windows, w) | endif
    let g:vimwm_focused = w
    let b = s:layout()
    return b ==# '' ? 'map' : 'map;' . b
  elseif a:type ==# 'destroy'
    let w = s:wid(a:1)
    let g:vimwm_windows = filter(g:vimwm_windows, 'v:val != w')
    call s:focus_fallback()
    return s:layout()
  elseif a:type ==# 'configure'
    return s:layout()
  elseif a:type ==# 'key'
    return s:key(+a:1, +a:2)
  elseif a:type ==# 'mapping_notify'
    if a:0 >= 1
      let g:vimwm_mod_mask = +a:1
    endif
    return 'ungrab_all;' . printf('grab_mod_all %d', s:M())
  endif
  return 'noop'
endfunction
