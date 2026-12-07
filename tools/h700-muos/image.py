#!/usr/bin/env python3
# Image plumbing for tools/h700-muos/build.sh. Everything before the rootfs (protective MBR, the
# Allwinner boot chain from sector 16, p1-p4) comes from the official muOS image unchanged; only the
# GPT (header + 8 entries, sectors 1-3) is rewritten for our p5/p6 sizes, and the backup GPT moves
# to the new end of the image.
#
#   image.py split  <donor.img.gz> <head.img> <donor-p5.img>   head = sectors 0..p5_first-1
#   image.py build  <head.img> <p5.img> <p6.img> <out.img> <p5_sectors> <p6_sectors>
#   image.py check  <out.img> <donor.img.gz>                    head identical outside sectors 1-3
import gzip, struct, sys, zlib

SECTOR = 512
GPT_SECTORS = (1, 2, 3)


def gpt(head):
    hdr = head[SECTOR:2 * SECTOR]
    if hdr[:8] != b'EFI PART':
        raise SystemExit('no GPT header at sector 1')
    size = struct.unpack('<I', hdr[12:16])[0]
    elba, n, esz = struct.unpack('<QII', hdr[72:88])
    if (elba, n, esz) != (2, 8, 128):
        raise SystemExit('unexpected GPT layout: entries at %d, %d x %d' % (elba, n, esz))
    ents = [bytearray(head[2 * SECTOR + i * esz:2 * SECTOR + (i + 1) * esz]) for i in range(n)]
    return bytearray(hdr[:size]), ents


def span(ent):
    return struct.unpack('<QQ', ent[32:48])


def split(src, head_out, p5_out):
    f = gzip.open(src, 'rb')
    first = f.read(64 * SECTOR)
    _, ents = gpt(first)
    p5_first, p5_last = span(ents[4])
    f.seek(0)
    with open(head_out, 'wb') as o:
        copy(f, o, p5_first * SECTOR)
    with open(p5_out, 'wb') as o:
        copy(f, o, (p5_last - p5_first + 1) * SECTOR)
    print('head %d sectors, donor p5 %d sectors' % (p5_first, p5_last - p5_first + 1))


def copy(f, o, n):
    while n:
        b = f.read(min(n, 8 << 20))
        if not b:
            raise SystemExit('donor image ended early')
        o.write(b)
        n -= len(b)


def build(head_path, p5_path, p6_path, out, p5_sectors, p6_sectors):
    head = bytearray(open(head_path, 'rb').read())
    hdr, ents = gpt(head)
    p5_first = len(head) // SECTOR
    if span(ents[4])[0] != p5_first:
        raise SystemExit('head does not end where p5 starts')
    p5_last = p5_first + p5_sectors - 1
    p6_first, p6_last = p5_last + 1, p5_last + p6_sectors
    total = p6_last + 1 + 2 + 1 + 34  # backup entries + header, plus slack like the old builder
    struct.pack_into('<QQ', ents[4], 32, p5_first, p5_last)
    struct.pack_into('<QQ', ents[5], 32, p6_first, p6_last)
    for i in (6, 7):
        if any(ents[i][:16]):
            raise SystemExit('donor has a partition %d; this builder only knows p1-p6' % (i + 1))
    earr = b''.join(bytes(e) for e in ents)
    ecrc = zlib.crc32(earr) & 0xffffffff
    backup_entries = total - 1 - 2
    def header(cur, other, entries_lba):
        h = bytearray(hdr)
        struct.pack_into('<QQQQ', h, 24, cur, other, struct.unpack('<Q', hdr[40:48])[0], backup_entries - 1)
        struct.pack_into('<Q', h, 72, entries_lba)
        struct.pack_into('<I', h, 88, ecrc)
        struct.pack_into('<I', h, 16, 0)
        struct.pack_into('<I', h, 16, zlib.crc32(bytes(h)) & 0xffffffff)
        return bytes(h).ljust(SECTOR, b'\0')
    head[SECTOR:2 * SECTOR] = header(1, total - 1, 2)
    head[2 * SECTOR:4 * SECTOR] = earr
    with open(out, 'wb') as o:
        o.write(head)
        for path, sectors in ((p5_path, p5_sectors), (p6_path, p6_sectors)):
            data = open(path, 'rb').read()
            if len(data) > sectors * SECTOR:
                raise SystemExit('%s is larger than its %d-sector slot' % (path, sectors))
            o.write(data.ljust(sectors * SECTOR, b'\0'))
        o.write(b'\0' * ((backup_entries - (p6_last + 1)) * SECTOR))
        o.write(earr)
        o.write(header(total - 1, 1, backup_entries))
    print('image %d sectors: p5 %d-%d, p6 %d-%d' % (total, p5_first, p5_last, p6_first, p6_last))


def check(img, donor):
    f = gzip.open(donor, 'rb')
    first = f.read(64 * SECTOR)
    _, ents = gpt(first)
    p5_first = span(ents[4])[0]
    f.seek(0)
    a = open(img, 'rb')
    bad = 0
    for s in range(p5_first):
        x, y = a.read(SECTOR), f.read(SECTOR)
        if s in GPT_SECTORS:
            continue
        if x != y:
            bad += 1
    if bad:
        raise SystemExit('boot area differs from the official image in %d sectors' % bad)
    print('boot area: %d sectors identical to the official image (GPT sectors 1-3 rewritten)' % (p5_first - 3))


if __name__ == '__main__':
    cmd = sys.argv[1]
    if cmd == 'split':
        split(*sys.argv[2:5])
    elif cmd == 'build':
        build(*sys.argv[2:6], int(sys.argv[6]), int(sys.argv[7]))
    elif cmd == 'check':
        check(*sys.argv[2:4])
    else:
        raise SystemExit(__doc__)
