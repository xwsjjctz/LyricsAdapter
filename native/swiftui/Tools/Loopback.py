"""Manual AVPlayer fixture: LYRICSADAPTER_AUDIO_DIR=/path python3 Loopback.py [--basic]."""

import base64
import itertools
import os
import re
import signal
import stat
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


ROUTES = {
    ".mp3": ("/Track%2001.mp3", "audio/mpeg"),
    ".flac": ("/Track%2002.flac", "audio/flac"),
}
BASIC = "Basic " + base64.b64encode(b"loopback:loopback").decode("ascii")


def mp3_frames(data):
    # Keep only complete, consecutive MPEG Layer III frames, never trailing tags.
    pos = frames = 0
    while pos + 4 <= len(data):
        sync, flags, fmt = data[pos:pos + 3]
        version, rate, index = (flags >> 3) & 3, (fmt >> 2) & 3, fmt >> 4
        if (sync != 255 or flags & 0xE6 != 0xE2 or version == 1 or
                rate == 3 or index in (0, 15)):
            break
        hz = (44100, 48000, 32000)[rate]
        if version == 3:
            kbps = (32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320)[index - 1]
            size = 144000 * kbps // hz
        else:
            kbps = (8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160)[index - 1]
            size = 72000 * kbps // (hz // (2 if version == 2 else 4))
        size += (fmt >> 1) & 1
        if pos + size > len(data):
            break
        pos += size
        frames += 1
    if frames >= 2:
        del data[pos:]
        return data


def audio_only(data, ext):
    while data.startswith(b"ID3"):
        if len(data) < 10 or max(data[6:10]) >= 128:
            return
        size = 0
        for digit in data[6:10]:
            size = size * 128 + digit
        footer = 10 if data[3] == 4 and data[5] & 16 else 0
        del data[:10 + size + footer]
    if ext == ".mp3":
        return mp3_frames(data)

    # FLAC: retain only mandatory STREAMINFO and the original audio frames.
    if data[:8] not in (b"fLaC\x00\x00\x00\x22", b"fLaC\x80\x00\x00\x22"):
        return
    pos = 4
    while pos + 4 <= len(data):
        last = data[pos] & 128
        pos += 4 + int.from_bytes(data[pos + 1:pos + 4], "big")
        if last:
            break
    if data[pos:pos + 2] not in (b"\xff\xf8", b"\xff\xf9"):
        return
    data[4] = 128
    del data[42:pos]
    if data[-128:-125] == b"TAG":
        del data[-128:]
    if data[-32:-24] == b"APETAGEX":
        size = int.from_bytes(data[-20:-16], "little")
        if not 32 <= size < len(data) - 42:
            return
        del data[-size:]
    return data


def load_tracks(directory):
    # Pin the directory, open only direct regular children, then serve from memory.
    tracks = {}
    flags = os.O_RDONLY | os.O_NOFOLLOW
    root = os.open(os.path.normpath(directory), flags | os.O_DIRECTORY)
    try:
        for name in sorted(os.listdir(root)):
            ext = os.path.splitext(name)[1].lower()
            if ext not in ROUTES or ROUTES[ext][0] in tracks:
                continue
            path, mime = ROUTES[ext]
            try:
                if not stat.S_ISREG(os.stat(name, dir_fd=root, follow_symlinks=False).st_mode):
                    continue
                fd = os.open(name, flags | os.O_NONBLOCK, dir_fd=root)
                with os.fdopen(fd, "rb") as source:
                    info = os.fstat(fd)
                    if not stat.S_ISREG(info.st_mode):
                        continue
                    data = bytearray(info.st_size)
                    if source.readinto(data) == len(data):
                        audio = audio_only(data, ext)
                        if audio:
                            tracks[path] = (mime, audio)
            except OSError:
                continue
    finally:
        os.close(root)
    return tracks


def byte_range(value, size):
    match = re.fullmatch(r"bytes=([0-9]{0,20})-([0-9]{0,20})", value, re.I)
    if not match:
        return
    left, right = match.groups()
    if not left:
        if right and int(right):
            return max(0, size - int(right)), size
    else:
        start = int(left)
        stop = min(size, int(right) + 1) if right else size
        if start < stop:
            return start, stop


class Handler(BaseHTTPRequestHandler):
    timeout = 15
    requests = itertools.count(1)

    def handle(self):
        try:
            super().handle()
        except OSError:  # AVPlayer can cancel a read while seeking.
            pass

    def log_message(self, *args):
        pass  # Never print the raw request line or headers.

    def send_error(self, code, message=None, explain=None):
        self.reply(code)

    def reply(self, code, body=b"", mime=None, **headers):
        ranged = "Range" in getattr(self, "headers", {})
        print(f"requests={next(self.requests)} range={int(ranged)}", file=sys.stderr, flush=True)
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        if mime:
            self.send_header("Content-Type", mime)
        for key, value in headers.items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)

    def authorized(self):
        if not self.server.basic or self.headers.get("Authorization") == BASIC:
            return True
        self.reply(401, **{"WWW-Authenticate": 'Basic realm="loopback"'})
        return False

    def do_GET(self):
        if not self.authorized():
            return
        if self.path not in self.server.tracks:
            return self.reply(404)
        mime, data = self.server.tracks[self.path]
        headers = {"Accept-Ranges": "bytes"}
        ranges = self.headers.get_all("Range")
        if not ranges:
            return self.reply(200, data, mime, **headers)
        size = len(data)
        span = byte_range(",".join(ranges), size)
        if not span:
            headers["Content-Range"] = f"bytes */{size}"
            return self.reply(416, **headers)
        start, stop = span
        headers["Content-Range"] = f"bytes {start}-{stop - 1}/{size}"
        self.reply(206, memoryview(data)[start:stop], mime, **headers)

    do_HEAD = do_GET

    def do_PROPFIND(self):
        if not self.authorized():
            return
        if self.path != "/":
            return self.reply(404)
        if self.headers.get("Depth") != "1":
            return self.reply(403)
        length = self.headers.get("Content-Length", "0")
        if not re.fullmatch(r"[0-9]{1,5}", length):
            return self.reply(413)
        self.rfile.read(int(length))  # Discard the bounded request body; do not parse XML.
        props = {"/": "<D:resourcetype><D:collection/></D:resourcetype>"}
        for path, (mime, data) in self.server.tracks.items():
            props[path] = (f"<D:resourcetype/><D:getcontenttype>{mime}</D:getcontenttype>"
                           f"<D:getcontentlength>{len(data)}</D:getcontentlength>")
        xml = '<D:multistatus xmlns:D="DAV:">'
        for path, prop in props.items():
            alias = path[1:].replace("%20", " ") or "Loopback"
            xml += (f"<D:response><D:href>{path}</D:href><D:propstat><D:prop>"
                    f"<D:displayname>{alias}</D:displayname>{prop}</D:prop>"
                    "<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
        self.reply(207, (xml + "</D:multistatus>").encode(), "application/xml; charset=utf-8")


def main():
    if sys.argv[1:] not in ([], ["--basic"]):
        sys.exit("Usage: python3 Loopback.py [--basic]")
    directory = os.environ.get("LYRICSADAPTER_AUDIO_DIR")
    if not directory:
        sys.exit("Set LYRICSADAPTER_AUDIO_DIR explicitly.")
    tracks = load_tracks(directory)
    if not tracks:
        sys.exit("No readable MP3 or FLAC tracks.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.tracks = tracks
        server.basic = "--basic" in sys.argv
        print(f"http://127.0.0.1:{server.server_port}", *sorted(tracks), sep="\n", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError):
        sys.exit("Cannot read the audio directory or start the loopback server.")
