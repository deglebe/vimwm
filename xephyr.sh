#!/bin/sh
# run vimwm inside xephyr cleanly
set -eu

die() {
	echo "xephyr.sh: $*" >&2
	exit 1
}
fail() {
	echo "xephyr.sh: $2" >&2
	tail -"${3:-30}" "$1" 2> /dev/null >&2 || true
	exit                                        1
}

# vim/signals can leave the tty half-cooked, so need to fix /dev/tty after children die
CLEANUP_DONE=0
cleanup() {
	[ "$CLEANUP_DONE" = 1 ] && return
	CLEANUP_DONE=1
	trap - EXIT INT TERM HUP
	kill "$WM_PID" "$VIM_PID" "$XEPHYR_PID" 2> /dev/null || true
	# vim keeps sleep as a stray child unless we kill via ppid
	command -v pkill > /dev/null 2>&1 && pkill -P $$ 2> /dev/null || true
	wait 2> /dev/null || true
	stty sane < /dev/tty 2> /dev/null || stty sane 2> /dev/null || true
}

DISPLAY_NUM="${DISPLAY_NUM:-:1}"
VIM_SERVER="${VIM_SERVER:-VIMWM}"
export VIMWM_MOD="${VIMWM_MOD:-mod5}" VIMWM_MENU_KEY="${VIMWM_MENU_KEY:-}" VIMWM_DEBUG="${VIMWM_DEBUG:-}"
[ -z "${VIMWM_MOD_QUIET:-}" ] && echo "vimwm: VIMWM_MOD=$VIMWM_MOD (mod5=AltGr). mod1=Alt mod4=Super" >&2

vim --version 2> /dev/null | grep -q '+clientserver' || die "vim needs +clientserver"

n="${DISPLAY_NUM#:}"
X="${TMPDIR:-/tmp}/vimwm-xephyr-$n.log"
V="${TMPDIR:-/tmp}/vimwm-vim-$n.log"
export VIMWM_VIM_LOG="$V"

XEPHYR_PID="" VIM_PID="" WM_PID=""
trap cleanup EXIT HUP TERM
# exit trap must run once
trap 'cleanup; exit 130' INT

# poll until /tmp/.X11-unix/X<n> exists
wait_x() {
	_s="/tmp/.X11-unix/X${1#:}" _i=0
	while [ "$_i" -lt "${2:-150}" ]; do
		[ -S "$_s" ] || {
			sleep 0.1
			_i=$((_i + 1))
			continue
		}
		if command -v xdpyinfo > /dev/null 2>&1; then
			DISPLAY="$1" xdpyinfo > /dev/null 2>&1 && return 0
		else
			sleep 0.25 && return 0
		fi
		sleep 0.1
		_i=$((_i + 1))
	done
	return 1
}

# vim registers --servername async after connecting to DISPLAY
wait_vim() {
	_i=0
	while [ "$_i" -lt "${1:-80}" ]; do
		DISPLAY="$DISPLAY_NUM" vim --serverlist 2> /dev/null | grep -Fx "$VIM_SERVER" > /dev/null && return 0
		sleep 0.1
		_i=$((_i + 1))
	done
	return 1
}

Xephyr "$DISPLAY_NUM" -screen 1200x800 >> "$X" 2>&1 &
XEPHYR_PID=$!
sleep 0.2
kill -0 "$XEPHYR_PID" 2> /dev/null || fail "$X" "Xephyr died"
wait_x "$DISPLAY_NUM" || fail "$X" "$DISPLAY_NUM not ready"

# stdin stays open so vim blocks and stays alive as a --remote-expr server
sleep infinity | DISPLAY="$DISPLAY_NUM" vim --not-a-term -u ./wm.vim --servername "$VIM_SERVER" >> "$V" 2>&1 &
VIM_PID=$!
wait_vim || fail "$V" "vim never registered --servername '$VIM_SERVER'" 40

DISPLAY="$DISPLAY_NUM" perl ./x11-pump.pl "$VIM_SERVER" &
WM_PID=$!
wait "$WM_PID"
