# Archives

The user: files can contain files, "tar, tar.gz, zip, rar, 7z, asar, zstd, jar, exe", and "an archive is a way of viewing a file, not a separate
type" ([settled.md](settled.md)); on unpacking, "and drag out of archives!". The rest was concluded by an LLM.

An archive opens as a folder in the ordinary folder view, and its content can be opened, copied and dragged out. "Extract Here" puts it beside
the archive. An address inside an archive is `{ path, within }`, with `within` listing nested archives, so nothing is opened that wasn't asked
for.

- **Read-only for now.** The formats can write ZIP, tar and asar, but that is switched off (`pdog/local_opener.lua`) because undo would need the
  trash, which only holds files on disk.
- A partly extracted result never looks finished: folders are written as `NAME.part` and renamed at the end. On failure or Stop it is removed;
  what a damaged archive still holds can be copied out entry by entry.
- A ZIP with only DOS times gets the time of extraction, because their time zone is unknown.

## Protection against malicious archives

Archives come from strangers, and nothing is written outside the target folder. Entries with `..`, absolute names or zero bytes are dropped and
reported; links leading outside, devices and sockets aren't created; only the executable bit of the permissions is kept; overlapping ZIP entries
(zip bombs), more content than declared, and more than 2^20 entries fail; extraction is refused if the declared sizes exceed the free space, and
never writes more than that.

C code never reads an archive in the app's process: ZIP, tar, gzip and asar are read by our own Lua, the rest by libarchive in a sandboxed
process per archive.

## Supported archive formats

| Format | Read by | Reading one entry |
|---|---|---|
| ZIP (also jar, apk, vsix, docx, epub), asar | our code | reads only that entry |
| Ren'Py (rpa, versions 2.0 and 3.0) | our code (`lua/game_engine_files/`) | reads only that entry |
| tar | our code | listing reads all headers; entry read directly |
| tar.gz | our code | gzip has no index, so everything before it is decompressed |
| 7z, RAR, tar.xz, tar.zst, tar.bz2, single xz, zstd and bzip2 files | the system's `libarchive.so.13` (also found in `LD_LIBRARY_PATH`) | 7z and RAR: only its solid block; others as tar.gz |
| cab, iso, dmg, deb, rpm, lzh and others | not read | |

libarchive isn't shipped, so without it (the default on NixOS) those formats don't open. An installed `7z` or `unrar` could be another
implementation.

## In the web page

A device opens archives in what is shared with it as folders. The computer reads them, with the opener that the app has (`pdog.local_opener`),
which for a device takes only paths below the shared folder, and opens no folders by their path and no other computer. A file in an archive can be
downloaded, and a device that can change things can copy files and folders out of an archive into the shared folder. Links in an archive aren't
created by such a copy.

## Giving archive entries to other programs

Other programs take files by path, which entries don't have, so an entry is extracted into the cache folder when a program asks for it, and
removed after a week (at startup).

- Wayland has no transfer of files that don't exist yet (X11's XDS had no successor), but the target waits for the drag's data, so extracting at
  that moment works.
- Windows has delayed rendering of `CF_HDROP` for this. Whether `lua/windows` asks that late wasn't tried.
- Flatpak programs can't read the cache folder; that needs the file transfer portal, which no drag uses yet.

## Compress…

Makes one archive of the selection: ZIP, tar.gz, or tar.zst (only if the system's libarchive can write Zstandard). It writes in one pass, under a
hidden `.part-` name until complete. No 7z, as nothing here writes it.

## Archive features that aren't built

- Changing an archive, passwords, multi-part RAR.
- Showing a single compressed file (`notes.txt.gz`) as that file.
- In the web page: Extract Here, and Compress.
