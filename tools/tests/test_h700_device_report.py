import os
from pathlib import Path
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
BIN = REPO / 'skeleton/SYSTEM/h700/bin'


class DeviceReport(unittest.TestCase):
    def test_board_labels(self):
        picker = (REPO / 'tools/h700-strip/boardpick.sh').read_text()
        loop = picker[picker.index('set --\nn=0; sel=0'):picker.index('log "screen type $i:')]
        table = [line.split(maxsplit=10) for line in
                 (REPO / 'workspace/h700/boards.txt').read_text().splitlines()
                 if line.strip() and not line.startswith('#')]
        script = ('BOARD="$1"; label() { sh "$BOARD" label "$1"; }; cur=rg35xx-h\n'
                  + loop + '\nprintf "%s\\n" "$@"')
        labels = subprocess.check_output(['sh', '-c', script, 'sh', str(BIN / 'board')],
                                         env={**os.environ, 'BOARDS_TXT': str(REPO / 'workspace/h700/boards.txt')},
                                         text=True).splitlines()
        expected = []
        for board, *_, name in table:
            expected.extend([board, name if board in ('rg35xx-plus', 'rg35xx-h')
                             else name + ' (untested)'])
        self.assertEqual(labels, expected)

    def test_report(self):
        for board, backend in [('rg35xx-plus', 'de'), ('rg35xx-h', 'fbdev')]:
            with self.subTest(board=board), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                def put(path, data):
                    path = root / path
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(data)
                put('card/.system/version.txt', b'MinUI Zero (test)\nabcdef01\n')
                put('opt/minui-zero/boards/chosen', board.encode())
                put('opt/muos/device/config/board/name', board.encode())
                put('proc/device-tree/soc@0/lcd0@0/lcd_x', bytes.fromhex('00000280'))
                put('run/zero-present-first', f'present={backend}\n'.encode())
                put('sys/class/disp/disp/attr/sys', b'fps:60 irq: 0 skip:0')
                put('card/wifi.txt', b'PRIVATE')
                put('sys/class/input/event0/device/name', b'PRIVATE')
                put('card/ZERO-DEVICE-REPORT.txt', b'previous boot')
                subprocess.run(['sh', str(BIN / 'device-report')], check=True, env={
                    **os.environ, 'REPORT_TEST_ROOT': tmp, 'SDCARD_PATH': str(root / 'card')})
                report = (root / 'card/ZERO-DEVICE-REPORT.txt').read_text()
                for field in ('chosen=' + board, 'board_config=' + board, 'present=' + backend,
                              'commit=abcdef01', 'dt_lcd_x=00000280', 'irq_changed_1s=no',
                              'suspend_modes=unavailable'):
                    self.assertIn(field + '\n', report)
                self.assertNotIn('PRIVATE', report)
                self.assertNotIn('previous boot', report)
