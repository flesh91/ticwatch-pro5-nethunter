"""
Narrow-screen target list for wifite (TicWatch Pro 5: ~33 terminal columns).

wifite prints its target table as one ~70-column row per network, which wraps into
unreadable fragments on a watch. When the terminal is narrower than WIDE_COLS, each
network is printed as two short lines instead:

      1 Kyivstar181
         ch6  WPA2-P  9db  wps:no  cl:2

Wider terminals keep the original table. Nothing in the wifite package is modified:
the /usr/local/sbin/wifite wrapper calls patch() before wifite.main(). If wifite's
internals change, patch() leaves the original behaviour in place.
"""
import os
import shutil

WIDE_COLS = 60


def _cols():
    try:
        return shutil.get_terminal_size((80, 24)).columns
    except Exception:
        return 80


def _enc(t, Color):
    enc = getattr(t, 'primary_encryption', '') or ''
    auth = getattr(t, 'primary_authentication', '') or ''
    colour = {'WPA3': '{P}', 'WPA2': '{O}', 'WPA': '{O}', 'WEP': '{G}', 'OWE': '{B}'}.get(enc, '{W}')
    suffix = {'PSK': '-P', 'SAE': '-S', 'MGT': '-E'}.get(auth, '') if enc in ('WPA', 'WPA2', 'WPA3') else ''
    return Color.s(colour + enc + suffix)


def _wps(t, Color, WPSState):
    w = getattr(t, 'wps', None)
    if w == WPSState.UNLOCKED:
        return Color.s('{G}wps:yes')
    if w == WPSState.LOCKED:
        return Color.s('{R}wps:lock')
    if w == WPSState.NONE:
        return Color.s('{O}wps:no')
    return Color.s('{O}wps:n/a')


def _line(t, idx, cols, Color, WPSState):
    essid = t.essid if t.essid_known else '(%s)' % t.bssid
    room = max(8, cols - 6)
    if len(essid) > room:
        essid = essid[:room - 1] + '~'
    name = Color.s(('{C}' if t.essid_known else '{O}') + essid)
    if getattr(t, 'decloaked', False):
        name += Color.s('{P}*')
    p = int(t.power)
    pcol = 'G' if p > 50 else ('O' if p > 35 else 'R')
    ch_col = '{C}' if int(t.channel) > 14 else '{G}'
    parts = [
        Color.s('%sch%s' % (ch_col, t.channel)),
        _enc(t, Color),
        Color.s('{%s}%sdb' % (pcol, p)),
        _wps(t, Color, WPSState),
    ]
    if len(getattr(t, 'clients', [])) > 0:
        parts.append(Color.s('{G}cl:%d' % len(t.clients)))
    first = Color.s('{G}%3d ' % idx) + name
    second = '     ' + '  '.join(parts) + Color.s('{W}')
    return first, second


def patch():
    try:
        from wifite.util.scanner import Scanner
        from wifite.util.color import Color
        from wifite.config import Configuration
        from wifite.model.target import WPSState
    except Exception:
        return

    original = Scanner.print_targets

    def print_targets(self):
        cols = _cols()
        if cols >= WIDE_COLS or not getattr(self, 'targets', None):
            return original(self)
        try:
            if Configuration.verbose <= 1:
                self.clr_scr()
            self.previous_target_count = len(self.targets)
            Color.p('\r{W}{D}')
            Color.pl('  NUM ESSID{W}')
            Color.pl('{D}' + '-' * min(cols - 1, 34) + '{W}')
            for idx, t in enumerate(self.targets, start=1):
                a, b = _line(t, idx, cols, Color, WPSState)
                Color.clear_entire_line()
                Color.pl(a)
                Color.clear_entire_line()
                Color.pl(b)
        except Exception:
            return original(self)

    Scanner.print_targets = print_targets
