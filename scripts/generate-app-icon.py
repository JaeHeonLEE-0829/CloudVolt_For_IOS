#!/usr/bin/env python3
"""docs/altstore/icon.png(256x256 RGBA)에서 AppIcon용 1024x1024 무알파 PNG를 생성합니다.

바이너리 파일을 저장소에 직접 올릴 수 없는 환경(Muse GitHub 연결은 UTF-8
스냅샷만 지원)을 위해, 아이콘 PNG는 빌드 직전 이 스크립트로 생성합니다.
표준 라이브러리만 사용하므로 macOS CI 러너에서도 그대로 동작합니다.
"""

import os
import struct
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "docs", "altstore", "icon.png")
DEST = os.path.join(
    ROOT,
    "Apps",
    "CloudVaultApp",
    "Assets.xcassets",
    "AppIcon.appiconset",
    "icon-1024.png",
)
BACKGROUND = (44, 98, 214)  # 원본 아이콘의 파란 배경색
SIZE = 1024


def read_png_rgba(path):
    with open(path, "rb") as handle:
        data = handle.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("PNG 파일이 아닙니다")
    pos = 8
    width = height = None
    idat = b""
    while pos < len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        kind = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, color = struct.unpack(">IIBB", chunk[:10])
            if depth != 8 or color != 6:
                raise ValueError(f"지원하지 않는 PNG 형식입니다: depth={depth} color={color}")
        elif kind == b"IDAT":
            idat += chunk
        pos += 12 + length
    raw = zlib.decompress(idat)
    stride = width * 4
    pixels = bytearray(width * height * 4)
    prev = bytearray(stride)
    offset = 0
    for y in range(height):
        filter_type = raw[offset]
        offset += 1
        row = bytearray(raw[offset : offset + stride])
        offset += stride
        for x in range(stride):
            left = row[x - 4] if x >= 4 else 0
            up = prev[x]
            up_left = prev[x - 4] if x >= 4 else 0
            if filter_type == 1:
                row[x] = (row[x] + left) & 0xFF
            elif filter_type == 2:
                row[x] = (row[x] + up) & 0xFF
            elif filter_type == 3:
                row[x] = (row[x] + (left + up) // 2) & 0xFF
            elif filter_type == 4:
                p = left + up - up_left
                pa, pb, pc = abs(p - left), abs(p - up), abs(p - up_left)
                predictor = left if pa <= pb and pa <= pc else (up if pb <= pc else up_left)
                row[x] = (row[x] + predictor) & 0xFF
        pixels[y * stride : (y + 1) * stride] = row
        prev = row
    return width, height, pixels


def write_png_rgb(path, size, pixels):
    def chunk(kind, payload):
        return (
            struct.pack(">I", len(payload))
            + kind
            + payload
            + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)
        )

    stride = size * 3
    raw = b"".join(
        b"\x00" + bytes(pixels[y * stride : (y + 1) * stride]) for y in range(size)
    )
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(png)


def main():
    width, height, pixels = read_png_rgba(SOURCE)
    # 알파가 있는 영역만 잘라 투명 여백을 제거합니다.
    min_x, min_y, max_x, max_y = width, height, -1, -1
    for y in range(height):
        for x in range(width):
            if pixels[(y * width + x) * 4 + 3] > 0:
                min_x = min(min_x, x)
                max_x = max(max_x, x)
                min_y = min(min_y, y)
                max_y = max(max_y, y)
    crop_w = max_x - min_x + 1
    crop_h = max_y - min_y + 1

    def sample(x, y):
        idx = (y * width + x) * 4
        r, g, b, a = pixels[idx : idx + 4]
        return tuple(
            (channel * a + bg * (255 - a)) // 255
            for channel, bg in zip((r, g, b), BACKGROUND)
        )

    out = bytearray(SIZE * SIZE * 3)
    for oy in range(SIZE):
        sy = min_y + (oy + 0.5) * crop_h / SIZE - 0.5
        y0 = max(min_y, min(max_y, int(sy // 1)))
        y1 = min(max_y, y0 + 1)
        fy = min(1.0, max(0.0, sy - y0))
        for ox in range(SIZE):
            sx = min_x + (ox + 0.5) * crop_w / SIZE - 0.5
            x0 = max(min_x, min(max_x, int(sx // 1)))
            x1 = min(max_x, x0 + 1)
            fx = min(1.0, max(0.0, sx - x0))
            corners = (
                sample(x0, y0),
                sample(x1, y0),
                sample(x0, y1),
                sample(x1, y1),
            )
            idx = (oy * SIZE + ox) * 3
            for channel in range(3):
                top = corners[0][channel] * (1 - fx) + corners[1][channel] * fx
                bottom = corners[2][channel] * (1 - fx) + corners[3][channel] * fx
                out[idx + channel] = round(top * (1 - fy) + bottom * fy)
    write_png_rgb(DEST, SIZE, out)
    print(f"AppIcon 생성 완료: {DEST} ({SIZE}x{SIZE})")


if __name__ == "__main__":
    sys.exit(main())
