#!/usr/bin/env python3
"""Дістає окремі файли з OTA-архіву через HTTP Range, не завантажуючи весь архів.

    python3 -I build/ota-extract.py <url> <каталог> [файл ...]

Без переліку файлів лише друкує зміст архіву й метадані (META-INF/com/android/metadata).
CRC кожного витягнутого файла перевіряє zipfile; для кожного друкується розмір і SHA-256.
"""
import hashlib
import io
import os
import sys
import urllib.request
import zipfile

BLOCK = 1024 * 1024
UA = "ota-extract"


class HttpFile(io.RawIOBase):
    """Файл лише для читання поверх HTTP Range з кешем блоків."""

    def __init__(self, url):
        self.url = url
        self.pos = 0
        self.fetched = 0
        self.cache = {}
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=30) as r:
            self.size = int(r.headers["Content-Length"])

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.pos

    def seek(self, off, whence=0):
        self.pos = off if whence == 0 else (self.pos + off if whence == 1 else self.size + off)
        return self.pos

    def _block(self, b):
        if b not in self.cache:
            start = b * BLOCK
            end = min(start + BLOCK, self.size) - 1
            req = urllib.request.Request(
                self.url, headers={"Range": "bytes=%d-%d" % (start, end), "User-Agent": UA})
            with urllib.request.urlopen(req, timeout=120) as r:
                data = r.read()
            self.fetched += len(data)
            if len(self.cache) > 8:
                self.cache.pop(next(iter(self.cache)))
            self.cache[b] = data
        return self.cache[b]

    def readinto(self, buf):
        n = min(len(buf), self.size - self.pos)
        done = 0
        while done < n:
            b, o = divmod(self.pos + done, BLOCK)
            chunk = self._block(b)[o:o + (n - done)]
            buf[done:done + len(chunk)] = chunk
            done += len(chunk)
        self.pos += done
        return done


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    url, outdir, wanted = sys.argv[1], sys.argv[2], sys.argv[3:]
    f = HttpFile(url)
    z = zipfile.ZipFile(io.BufferedReader(f, buffer_size=1 << 16))
    print("архів: %.1f МБ, файлів: %d" % (f.size / 1e6, len(z.infolist())))
    try:
        meta = z.read("META-INF/com/android/metadata").decode("utf-8", "replace")
        for line in meta.splitlines():
            if line.startswith(("post-build=", "ota-type=", "pre-device=", "post-security-patch-level=")):
                print("  " + line.strip())
    except KeyError:
        print("  (метаданих немає)")
    if not wanted:
        for i in sorted(z.infolist(), key=lambda i: -i.file_size):
            print("  %12d  %s" % (i.file_size, i.filename))
        return
    os.makedirs(outdir, exist_ok=True)
    for name in wanted:
        info = z.getinfo(name)
        dst = os.path.join(outdir, os.path.basename(name))
        h = hashlib.sha256()
        with z.open(info) as src, open(dst, "wb") as out:
            while True:
                chunk = src.read(1 << 20)
                if not chunk:
                    break
                h.update(chunk)
                out.write(chunk)
        print("%s: %d байт, sha256 %s" % (dst, info.file_size, h.hexdigest()))
    print("завантажено з мережі: %.1f МБ" % (f.fetched / 1e6))


if __name__ == "__main__":
    main()
