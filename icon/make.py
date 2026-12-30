#!/usr/bin/env python3
# Needs rsvg-convert and Pillow
import io
import os
import struct
import subprocess

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))


def folder(line, dots):
    """A folder on a line of the network"""
    out = ('<defs><linearGradient id="s" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#3AA0E8"/>'
           '<stop offset="1" stop-color="#3B3FB8"/></linearGradient></defs>'
           '<rect width="24" height="24" fill="url(#s)"/>')
    out += '<path d="M5.4 5.2H10L11.6 6.9H18.6V13.8H5.4Z" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="1.2" stroke-linejoin="round"/>'
    out += f'<path d="M12 14.4V18.6M4.6 18.6H19.4" fill="none" stroke="#FFD25E" stroke-width="{line}" stroke-linecap="round"/>'
    if dots:
        for x in (5.2, 12, 18.8):
            out += f'<circle cx="{x}" cy="18.6" r="{dots}" fill="#FFD25E"/>'
    return out


def svg(drawing):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256" viewBox="0 0 24 24">'
            f'<clipPath id="c"><rect x="0.6" y="0.6" width="22.8" height="22.8" rx="4.2"/></clipPath><g clip-path="url(#c)">{drawing}</g></svg>\n')


LARGE = svg(folder(1.1, 1.5))


def png(size):
    text = LARGE if size > 32 else svg(folder(1.5, 1.9)) if size > 20 else svg(folder(2, 0))
    return subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size)], input=text.encode(), capture_output=True, check=True).stdout


def rgba(size):
    return Image.open(io.BytesIO(png(size))).convert("RGBA")


def dib(size):
    mask = bytes((size + 31) // 32 * 4 * size)
    return struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, size * size * 4, 0, 0, 0, 0) + rgba(size).transpose(Image.Transpose.FLIP_TOP_BOTTOM).tobytes("raw", "BGRA") + mask


def ico(sizes):
    images = [(s, png(s) if s == 256 else dib(s)) for s in sizes]
    head, at = struct.pack("<HHH", 0, 1, len(images)), 6 + 16 * len(images)
    for s, d in images:
        head += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(d), at)
        at += len(d)
    return head + b"".join(d for _, d in images)


def icns():
    kinds = {"icp4": 16, "icp5": 32, "ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024}
    body = b""
    for kind, size in kinds.items():
        d = png(size)
        body += kind.encode() + struct.pack(">I", len(d) + 8) + d
    return b"icns" + struct.pack(">I", len(body) + 8) + body


for name, data in (("svg", LARGE.encode()), ("png", png(256)), ("icns", icns()), ("ico", ico([16, 24, 32, 48, 64, 128, 256])), ("bgra", rgba(64).tobytes("raw", "BGRA"))):
    with open(os.path.join(HERE, "p9client." + name), "wb") as f:
        f.write(data)
