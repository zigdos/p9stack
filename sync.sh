#!/usr/bin/env bash
# sync.sh [ZDOS]: copies what is shared with ZDOS from it (default
# ../zdos). Kept: src/zdos of other systems, p9srv/system.zig,
# remote/local.zig, p9client/socket.zig
set -e
cd "$(dirname "$0")"
from=${1:-../zdos}/apps
mkdir -p src/zdos/gdi
cp "$from"/p9srv/{wire,auth,files,session}.zig src/p9srv/
cp "$from"/remote/{app,win,dialog,worker,servers,types}.zig src/remote/
cp "$from"/p9client/{client,link}.zig src/p9client/
cp "$from"/zdos/{ui,popup,undo,freetype,harfbuzz}.zig src/zdos/
cp "$from"/zdos/gdi/*.zig src/zdos/gdi/
# Paths of other systems in the file dialog:
sed -e 's/"\\\\"/zdos.separator/g' -e "s/== '\\\\\\\\'/== zdos.separator[0]/" \
    -e "s/std.mem.indexOfScalar(u8, typed, ':') != null/zdos.absolute(typed)/" "$from/zdos/filedialog.zig" > src/zdos/filedialog.zig
{ echo 'pub fn virtualKey(code: u16) u8 {'; sed -n '/^pub fn virtualKey/,/^}/p' "$from/zdos/win32/win32.zig" | tail -n +2; } > src/zdos/win32.zig
# American spelling:
sed -i -E 's/COLOUR/COLOR/g; s/([Cc])olour/\1olor/g; s/([Cc])entred/\1entered/g; s/([Cc])entre/\1enter/g; s/([Nn])eighbour/\1eighbor/g; s/\b([Gg])rey/\1ray/g; s/\b([Tt])owards\b/\1oward/g; s/([Cc])ancelled/\1anceled/g' src/zdos/*.zig src/zdos/gdi/*.zig src/remote/*.zig
