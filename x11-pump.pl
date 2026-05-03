#!/usr/bin/env perl
# bridges x11 to vim server : runs WM_Event remote exprs, executes semicolon cmds
use strict;
use warnings;
use X11::Protocol;

my $vim_server = shift @ARGV or die "usage: x11-pump.pl VIM_SERVER_NAME\n";

my $X       = X11::Protocol->new;
my $root    = $X->root;
my $RUNNING = 1;

sub vim_expr {
    my ($expr) = @_;
    ( my $vs = $vim_server ) =~ s/'/'"'"'/g;
    ( my $ex = $expr ) =~ s/'/'"'"'/g;
    chomp( my $out = `vim --servername '$vs' --remote-expr '$ex' 2>/dev/null` );
    $out =~ s/\r?\n.*//s;
    $out;
}

sub find_keycode {
    my ($want) = @_;
    my ( $lo, $hi ) = ( $X->{min_keycode}, $X->{max_keycode} );
    my @rows = $X->GetKeyboardMapping( $lo, $hi - $lo + 1 );
    for my $i ( 0 .. $#rows ) {
        my $row = $rows[$i] or next;
        for my $s (@$row) {
            return $lo + $i if defined $s && int($s) == int($want);
        }
    }
    return;
}

# bit x uses in KeyPress state for chords
sub detect_wm_mod_mask {
    my @mm = $X->GetModifierMapping;
    my %bit;
    for my $i ( 0 .. $#mm ) {
        my $b = 1 << $i;
        $bit{$_} = $b for grep $_, @{ $mm[$i] || [] };
    }
    for ( 0xffea, 0xfe03, 0xff7e ) {
        my $kc = find_keycode($_) // next;
        return $bit{$kc} if $bit{$kc};
    }
    0x80;
}

# grab each keycode with base mod
sub mod_masks { my $x = shift; ( $x, $x | 0x10, $x | 0x02, $x | 0x12 ) }

sub parse_xid {
    local $_ = $_[0];
    /^0x([0-9A-Fa-f]+)$/i ? hex($1) : 0 + $_;
}

sub configure_win {
    my ( $w, %o ) = @_;
    my $bad;
    local $X->{error_handler} = sub { $bad = 1 };
    $X->ConfigureWindow( $w, %o );
    !$bad;
}

sub focus_win {
    my $w = shift or return;
    local $X->{error_handler} = sub { };
    $X->ConfigureWindow( $w, stack_mode => 'Above' );
    $X->SetInputFocus( $w, 'RevertToPointerRoot', 'CurrentTime' );
}

sub grab_kc {
    my ( $kc, $mod ) = @_;
    $X->GrabKey( $kc, $_, $root, 0, 'Asynchronous', 'Asynchronous' ) for mod_masks($mod);
}

sub grab_all {
    local $X->{error_handler} = sub { };
    grab_kc( $_, $_[0] ) for $X->{min_keycode} .. $X->{max_keycode};
}

# semicolon-separated atoms from wm.vim
sub run_cmd {
    my ( $str, $mw ) = @_;
    return if !defined $str || $str eq '';
    for my $p ( split /[;\r\n]+/, $str ) {
        $p =~ s/^\s+|\s+$//g;
        next if $p eq '' || $p eq 'noop';
        if ( $p eq 'map' && defined $mw ) { $X->MapWindow($mw) }
        elsif ( $p =~ /^configure\s+(0x[0-9A-Fa-f]+|\d+)\s+(-?\d+)\s+(-?\d+)\s+(\d+)\s+(\d+)/i ) {
            configure_win( parse_xid($1), x => $2, y => $3, width => $4, height => $5 );
        }
        elsif ( $p =~ /^focus\s+(0x[0-9A-Fa-f]+|\d+)/i ) { focus_win( parse_xid($1) ) }
        elsif ( $p =~ /^spawn\s+(.+)/ && $1 ne '' ) { $ENV{DISPLAY} ||= ''; system("$1 &") }
        elsif ( $p =~ /^grab\s+(0x[0-9A-Fa-f]+|\d+)\s+(\d+)/i ) {
            my ( $ks, $mask ) = ( parse_xid($1), 0 + $2 );
            my $kc = find_keycode($ks);
            !$kc && $ENV{VIMWM_DEBUG}
              && warn sprintf "vimwm: no keycode for keysym 0x%x — grab skipped\n", $ks;
            grab_kc( $kc, $mask ) if $kc;
        }
        elsif ( $p =~ /^grab_mod_all\s+(\d+)/i ) { grab_all( 0 + $1 ) }
        elsif ( $p eq 'ungrab_all' ) { $X->UngrabKey( 'AnyKey', 'AnyModifier', $root ) }
        elsif ( $p eq 'quit' ) { $RUNNING = 0 }
    }
    $X->flush;
}

sub wm { run_cmd( vim_expr( shift ), @_ ) }

$X->ChangeWindowAttributes(
    $root,
    event_mask => $X->pack_event_mask(
        qw( SubstructureRedirect SubstructureNotify StructureNotify PropertyChange KeyPress MappingNotify )
    )
);

my ( $sw, $sh ) = ( 800, 600 );
if ( my %g = eval { $X->GetGeometry($root) } ) {
    $sw = $g{width}  if defined $g{width};
    $sh = $g{height} if defined $g{height};
}
if ( ref $X->{screens} eq 'ARRAY' && ( my $sc = $X->{screens}[0] ) ) {
    $sw = $sc->{width_in_pixels}  if $sc->{width_in_pixels};
    $sh = $sc->{height_in_pixels} if $sc->{height_in_pixels};
}

my $WM_MASK = detect_wm_mod_mask();
my $init = vim_expr("WM_Event('init',$sw,$sh,$WM_MASK)");
die "vimwm: WM_Event('init') empty — vim server '$vim_server' + wm.vim?\n"
  if !defined $init || $init eq '';
run_cmd( $init, undef );

printf "vimwm: display=%s server=%s wm_mask=0x%x debug=%s\n",
  $ENV{DISPLAY} // '', $vim_server, $WM_MASK, ( $ENV{VIMWM_DEBUG} ? 'on' : 'off' );

my $wid = sub { $_[0] & 0xFFFFFFFF };

$X->event_handler(
    sub {
        my %e   = @_;
        my $evt = $e{name} // '';
        if ( $evt eq 'MapRequest' ) {
            wm "WM_Event('map'," . $wid->( $e{window} ) . ")", $e{window};
        }
        elsif ( $evt eq 'ConfigureRequest' ) {
            my $w = $wid->( $e{window} );
            wm sprintf "WM_Event('configure',$w,%d,%d,%d,%d)",
              $e{x} // 0, $e{y} // 0, $e{width} // 800, $e{height} // 600;
        }
        elsif ( $evt eq 'DestroyNotify' ) {
            wm "WM_Event('destroy'," . $wid->( $e{window} ) . ")";
        }
        elsif ( $evt eq 'KeyPress' ) {
            my $raw = ( $e{state} // 0 ) & ~( 0x10 | 0x02 );
            my $st  = ( $raw & $WM_MASK ) ? $WM_MASK | ( $raw & 0x01 ) : $raw;
            my $row = ( $X->GetKeyboardMapping( $e{detail}, 1 ) )[0];
            my $sym = ( $row && @$row ) ? int( $row->[0] ) : 0;
            if ($sym) {
                warn sprintf "vimwm: KeyPress keysym=0x%x state=0x%x (raw=0x%x)\n", $sym, $st, $raw
                  if $ENV{VIMWM_DEBUG};
                wm sprintf "WM_Event('key',0x%x,%d)", $sym, $st;
            }
        }
        elsif ( $evt eq 'MappingNotify' ) {
            $WM_MASK = detect_wm_mod_mask();
            wm "WM_Event('mapping_notify',$WM_MASK)";
        }
    }
);

while ($RUNNING) { eval { $X->handle_input; 1 } or do { warn $@ if $@; last } }
