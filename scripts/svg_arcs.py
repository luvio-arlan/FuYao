#!/usr/bin/env python3
"""把 SVG 路径里压缩过的圆弧参数拆开写。macOS 自带的 SVG 渲染器不认紧挨着的弧标志，会把图形画残。
用法：scripts/svg_arcs.py 文件.svg …（就地改写）"""
import re, sys

NUM = re.compile(r"[-+]?(?:\d+\.\d+|\.\d+|\d+)(?:e[-+]?\d+)?")


def spread(m):
    t, i, out = m.group(2), 0, []
    while True:
        a = []
        for k in range(7):
            while i < len(t) and t[i] in " ,\n":
                i += 1
            if i >= len(t):
                break
            if k in (3, 4):
                a.append(t[i])
                i += 1
            else:
                x = NUM.match(t, i)
                a.append(x.group())
                i = x.end()
        if not a:
            return m.group(1) + " ".join(out)
        assert len(a) == 7, t
        out += a


for f in sys.argv[1:]:
    s = open(f).read()
    open(f, "w").write(re.sub(r' d="([^"]+)"', lambda d: ' d="' + re.sub(r"([aA])([^a-zA-Z]+)", spread, d.group(1)) + '"', s))
