# P9 Stack

A file server, a client, and a mount program for the Plan 9 protocol
(9P2000.L), written in Zig. They connect ZDOS, Linux, macOS, and Windows.

- [p9srv](#p9srv)
- [p9client](#p9client)
- [p9mount](#p9mount)
- [Other clients](#other-clients)
- [Safety](#safety)
- [Download](#download)
- [Building](#building)

---

## p9srv

Shares folders with ZDOS, which shows them as drives, with p9client, and with
other 9P clients.

`p9srv [OPTION...] [NAME=]FOLDER...`

A folder is known by its name, or by the `NAME` given to it.

`-w`, `--write` clients may write; without it the folders are read only  
`-l`, `--listen ADDRESS[:PORT]` where to listen; without it 127.0.0.1:5640  
`-k`, `--key FILE` a text of 8 characters or more that clients must know too  
`--no-key` lets any computer in  
`-q`, `--quiet` prints only errors  
`-h`, `--help` the options  
`--version` the version

Shares a folder with virtual machines on this computer:  
`p9srv -w Data=/home/me/data`

Shares it with other computers:  
`p9srv -l 0.0.0.0 -k key.txt Data=/home/me/data`

---

## p9client

Shows the folders of p9srv, or of ZDOS, in a window: copies, renames, and
deletes files, and opens them with their programs. Files dragged between it
and the file manager are copied.

`p9client [9p://HOST[:PORT]/NAME/FOLDER]`

Opens a folder of another computer:  
`p9client 9p://192.168.1.20/Data`

Servers added in the window are kept with their keys in `P9CLIENT.CFG` in the
home folder. Files opened from it are copies: changes to them stay on this
computer.

On Linux it needs X11 or Xwayland, and FreeType.

---

## p9mount

Mounts the folders of p9srv, or of ZDOS, on Linux without root.

`p9mount [OPTION...] 9p://HOST[:PORT][/NAME[/FOLDER]] FOLDER`

`-k`, `--key FILE` the key of the server  
`-r`, `--read-only` no changes  
`-f`, `--foreground` stays until the folder is unmounted  
`-u`, `--unmount FOLDER` unmounts it  
`-h`, `--help` the options  
`--version` the version

Mounts a folder of another computer:  
`p9mount -k key.txt 9p://192.168.1.20/Data ~/data`

Unmounts it:  
`p9mount -u ~/data`

Without a `NAME`, every shared folder is in it. The connection is made again
when it was lost.

Files show as those of the user who mounted them. Links can't be made.

It needs `fusermount3`, of the package fuse3.

---

## Other clients

ZDOS reads the servers from `\CONF\P9.CFG`. QEMU shows its host as 10.0.2.2,
also with the server at 127.0.0.1:  
`DRIVES=10.0.2.2/Data`

Settings, File Sharing in ZDOS finds the folders and keeps the key. By hand,
the key goes into `\CONF\P9.KEY` as `HOST=KEY`.

ZDOS has both programs too: the service P9SRV, and P9CLIENT.

The kernel of Linux mounts a folder too, as root. It knows no keys:  
`mount -t 9p -o trans=tcp,port=5640,version=9p2000.L,aname=Data 127.0.0.1 /mnt`

---

## Safety

Other computers get in only with a key, unless `--no-key` is given. The key
itself is never sent, but files are: nothing is encrypted, so use p9srv in
networks you trust.

Clients can't leave the folder. Links are shown but not followed.

Files belong to the user p9srv runs as. Started by root on Linux, it reads and
writes as the owner and the group of each shared folder. Owners can't be
changed. On Windows, names it can't use, such as `a:b` or `NUL`, are refused.

---

## Download

Get the latest release from [releases](../../releases) of this repo.

---

## Building

Needs Zig 0.14.

For all systems, into build/:  
`zig build`

Only for this machine:  
`zig build native`

For one system (`linux`, `windows`, or `mac`):  
`zig build windows`

Release packages, into dist/ with SHA256SUMS:  
`zig build dist`

p9client for Windows and macOS needs the FreeType sources in
`$ZDOS_PORTS_SRC/freetype` or `-Dfreetype=FOLDER`. For Linux it needs glibc
2.28 or later, libX11, and libXext.

p9srv and p9mount for Linux are static and work on any distribution. Windows
has to be version 10 or later. The macOS app isn't signed: allow it once in
System Settings, Privacy & Security.

Copies the parts shared with ZDOS from `../zdos`:  
`./sync.sh`

Tests, on Linux with Python 3, after `zig build native`:  
`python3 tests/tests.py`  
`python3 tests/mount.py`
