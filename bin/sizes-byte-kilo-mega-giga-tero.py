#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# /* ex: set filetype=python ts=4 sw=4 expandtab: */

import os
import pathlib
import sys
import re
import unittest
import argparse
import logging
from decimal import Decimal, InvalidOperation, getcontext
from typing import Sequence, Union, Iterator, List, Dict, Tuple, no_type_check, Any, Optional

from pprint import pprint, pformat

os.umask (0o27)
logger = logging.getLogger(__name__)
def print_yaml(i): import yaml; print(yaml.dump(i))

getcontext().prec = 50

PREFIXES = 'kmgtpe'
# (decimal unit, binary unit) pairs, smallest first
UNITS: List[Tuple[str, Decimal, str, Decimal]] = [('B', Decimal(1), 'B', Decimal(1))] + [
    (f'{p.upper() if p != "k" else "k"}B', Decimal(1000) ** (i + 1),
     f'{p.upper()}iB',                      Decimal(1024) ** (i + 1))
    for i, p in enumerate(PREFIXES)
]

# a number, optionally followed by a unit: 1.5G, 300 MiB, 1e9, 4_096, .5tb
TOKEN_RE = re.compile(r"(?P<num>(?:\d[\d_']*(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?)\s*(?P<unit>[a-z]*)", re.I)

def unit_factor(unit: str) -> Decimal:
    '''Case-insensitive: k/kb/kB = 1000, ki/kib/KiB = 1024, ''/b/bytes = 1.'''
    u = unit.lower()
    if u in ('', 'b', 'byte', 'bytes'):
        return Decimal(1)
    if u.endswith('b'):
        u = u[:-1]
    binary = u.endswith('i')
    if binary:
        u = u[:-1]
    if len(u) != 1 or u not in PREFIXES:
        raise ValueError(f'unknown unit {unit!r}')
    return (Decimal(1024) if binary else Decimal(1000)) ** (PREFIXES.index(u) + 1)

def parse_sizes(text: str) -> Iterator[Tuple[str, Decimal]]:
    '''Yields (original token, size in bytes) for every number found in text.'''
    pos = 0
    for m in TOKEN_RE.finditer(text):
        junk = text[pos:m.start()].strip()
        if junk:
            raise ValueError(f'cannot parse {junk!r}')
        pos = m.end()
        yield m.group(0), Decimal(re.sub("[_']", '', m.group('num'))) * unit_factor(m.group('unit'))
    junk = text[pos:].strip()
    if junk:
        raise ValueError(f'cannot parse {junk!r}')

def fmt(value: Decimal, decimals: int = 4) -> str:
    '''1234 -> "1'234", 1.39698386 -> "~1.397", 1.5 -> "1.5"'''
    if value == value.to_integral_value():
        return f'{int(value):,}'.replace(',', "'")
    rounded = round(value, decimals)
    s = f'{rounded:,.{decimals}f}'.rstrip('0').rstrip('.').replace(',', "'")
    return s if rounded == value else f'~{s}'

def render(token: str, size: Decimal) -> str:
    rows = []
    for dec_name, dec_factor, bin_name, bin_factor in UNITS[1:]:
        d, b = size / dec_factor, size / bin_factor
        if d < 1 and b < 1:
            break
        rows.append((fmt(d), dec_name, fmt(b), bin_name))
    wd = max((len(r[0]) for r in rows), default=0)
    wb = max((len(r[2]) for r in rows), default=0)
    lines = [f'{token.strip()} = {fmt(size)} bytes']
    lines += [f'  {d:>{wd}} {dn:<3}   {b:>{wb}} {bn}' for d, dn, b, bn in rows]
    return '\n'.join(lines)

def process(text: str) -> int:
    try:
        sizes = list(parse_sizes(text))
    except (ValueError, InvalidOperation) as e:
        print(f'error: {e}', file=sys.stderr)
        return 1
    for token, size in sizes:
        print(render(token, size))
    return 0

class SizesByteKiloMegaGigaTeroTest(unittest.TestCase):
    def __init__(self, *args, **kwargs) -> None:
        super(SizesByteKiloMegaGigaTeroTest, self).__init__(*args, **kwargs)
    def tearDown(self) -> None: pass
    def setUp(self) -> None: pass

    @classmethod
    def setUpClass(cls) -> None: pass

    @classmethod
    def tearDownClass(cls) -> None: pass

    def test_unit_factor(self) -> None:
        self.assertEqual(unit_factor(''), 1)
        self.assertEqual(unit_factor('bytes'), 1)
        self.assertEqual(unit_factor('k'), 1000)
        self.assertEqual(unit_factor('KB'), 1000)
        self.assertEqual(unit_factor('KiB'), 1024)
        self.assertEqual(unit_factor('gi'), 1024 ** 3)
        self.assertEqual(unit_factor('TB'), 1000 ** 4)
        self.assertRaises(ValueError, unit_factor, 'xb')
        self.assertRaises(ValueError, unit_factor, 'kgb')

    def test_parse_sizes(self) -> None:
        self.assertEqual([s for _, s in parse_sizes('1.5GiB 300 MB 4_096 1e3 .5k')],
                         [Decimal(1.5) * 1024 ** 3, 300 * 1000 ** 2, 4096, 1000, 500])
        self.assertRaises(ValueError, list, parse_sizes('12 foo'))
        self.assertRaises(ValueError, list, parse_sizes('abc'))
        self.assertEqual([s for _, s in parse_sizes("1'500'000 2_048KiB")], [1500000, 2048 * 1024])

    def test_fmt(self) -> None:
        self.assertEqual(fmt(Decimal(1234567)), "1'234'567")
        self.assertEqual(fmt(Decimal('1.5')), '1.5')
        self.assertEqual(fmt(Decimal(1500000000) / 1024 ** 3), '~1.397')

    def test_render(self) -> None:
        out = render('1GiB', Decimal(1024 ** 3))
        self.assertIn("1'073'741'824 bytes", out)
        self.assertIn('1 GiB', out)
        self.assertNotIn('TB', out)

def logging_conf(
        level='INFO', # DEBUG
        use='stdout', # "stdout syslog" "stdout syslog file"
        filepath=None,
        ) -> None:
    import logging.config
    script_directory, script_name = os.path.split(__file__)
    # logging.getLogger('sh.command').setLevel(logging.WARN)
    if filepath is None:
        filepath = pathlib.Path(os.path.expanduser('~/.tmp/log')) / f'{os.path.splitext(script_name)[0]}.log'
    logging.config.dictConfig({'version':1,'disable_existing_loggers':False,
       'formatters':{
           'standard':{'format':'%(asctime)s %(levelname)-5s %(filename)s-%(funcName)s(): %(message)s'},
           'syslogf': {'format':'%(filename)s[%(process)d]: %(levelname)-5s %(funcName)s(): %(message)s'},
           #'graylogf':{"format":"%(asctime)s %(levelname)-5s %(filename)s-%(funcName)s(): %(message)s"},
           },
       'handlers':{
           'stdout':   {'level':level,'formatter': 'standard','class':'logging.StreamHandler',         'stream': 'ext://sys.stdout'},
           'file':     {'level':level,'formatter': 'standard','class':'logging.FileHandler',           'filename': filepath}, #
           'syslog':   {'level':level,'formatter': 'syslogf', 'class':'logging.handlers.SysLogHandler','address': '/dev/log', 'facility': 'user'}, # (localhost, 514), local5, ...
           #'graylog': {'level':level,'formatter': 'graylogf','class':'pygelf.GelfTcpHandler',         'host': 'log.mydomain.local', 'port': 12201, 'include_extra_fields': True, 'debug': True, '_ide_script_name':script_name},
       }, 'loggers':{'':{'handlers': use.split(),'level': level,'propagate':True}}})
    try: logging.getLogger('sh.command').setLevel(logging.WARN)
    except: pass

def interactive() -> int:
    print('Enter sizes (e.g. 1.5GiB, 300 MB, 4096, 1e9). Empty line, q or Ctrl-D to quit.')
    try:
        import readline  # noqa: F401  line editing + history for input()
    except ImportError:
        pass
    while True:
        try:
            line = input('size> ').strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return 0
        if line in ('', 'q', 'quit', 'exit'):
            return 0
        process(line)

def go(args: List[str]) -> int:
    if 'VIMF6' in os.environ and False: args = ['1.5GiB', '300MB']
    parser = argparse.ArgumentParser(
        description='Show a size in B, kB/KiB, MB/MiB, GB/GiB, TB/TiB, ... '
                    'Units are case-insensitive: k/kB = 1000, Ki/KiB = 1024, no unit = bytes. '
                    'Without arguments, reads sizes from stdin (interactive prompt if stdin is a tty).')
    parser.add_argument('SIZE', type=str, nargs='*', help='size, e.g. 1.5GiB, "300 MB", 4096, 1e9')
    ar = parser.parse_args(args)
    if ar.SIZE:
        return process(' '.join(ar.SIZE))
    if sys.stdin.isatty():
        return interactive()
    rc = 0
    for line in sys.stdin:
        rc |= process(line)
    return rc

if __name__ == '__main__':
    logging_conf()
    if 'VIMF6' in os.environ and False:
        unittest.main()
    else:
        try:
            r = go(sys.argv[1:])
        except BaseException as e:
            logger.exception('oups for %s', sys.argv)
            sys.exit(1)
        sys.exit(r)
