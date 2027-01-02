# Audio, images and video

Reasons, limits and facts about other software behind playback, decoding and the viewers. The code is in `lua/audio_io/`, `lua/audio_analysis/`, `lua/video/`, `lua/image/`, `lua/svg/` and `lua/sandboxed_process/`. Editing and saving are in [making.md](making.md), the choice of audio output in [computer.md](computer.md).

Times and sizes are from a Ryzen 9 9900X.

## Overview

- **FFmpeg runs only in sandboxed processes.** The app opens the file and passes it on. A file that crashes FFmpeg or never finishes gives an error value, and the app goes on.
- **Audio needs no C library** on PulseAudio and PipeWire: `lua/audio_io/pulse_protocol.lua` implements PulseAudio's protocol, which PipeWire supports too.
- **Audio is the clock and video follows it,** as in mpv, so a garbage collector pause can drop a frame but doesn't interrupt the audio.
- **Video is decoded on the CPU.** The GPU driver can't be loaded into our musl process, and a process that reads untrusted files shouldn't have GPU access. Decoding in the GPU process ([screens.md](screens.md)) is an open question ([questions.md](questions.md)).

## The video viewer

`lua/pdog/viewers/video.lua` shows video files and audio files. It shares zoom, the magnifier and transparency with images (`lua/pdog/zoomable_viewer.lua`).

- **FFmpeg scales frames to the displayed size** in the decoder process: scaling 1920×1080 to 1200×675 in Lua takes 44 ms a frame, and copying 1920×1080 takes 2 ms.
- **The frame shown above the timeline** is decoded by a second process, so the playing one keeps its position.
- **Subtitle files beside a video** with the same name are shown from the start, as in mpv and VLC.
- **Recycled pixel buffers** (`OpenVideo:recycle_pixels()`) are reused because the system clears new memory first, which takes 2 ms. A window or magnifier can redraw its last display list, so the viewer recycles a frame's pixels only after three more were drawn.
- **Measured,** drawn on the CPU: 1920×1080 and 3840×2160 at 30 frames per second show every frame; at 60, a few are dropped on a busy computer. The app's thread takes about 4 ms per 1080p frame.

## Audio in a folder

An audio file plays in the folder view, without a window of its own (`lua/pdog/inline_playback.lua`). The user asked for it ("we still cant play mp3s in file browser itself"); an LLM decided how it works ([questions.md](questions.md)).

- **One audio file plays at a time in the whole app** (`lua/pdog/exclusive_playback.lua`). Video isn't included. Opening the playing file in its own window moves playback there.
- **In the list layout** the play control lies over the row's thumbnail, on a plate so that it's visible on any image. It would hide most of a 24 px cover, so over an image it shows only while the pointer is over the row or the file is paused.
- **Media keys and MPRIS.** Wayland sends keys to the focused window only, and GNOME, KDE and most Hyprland and sway setups grab the media keys and forward them to whatever announces itself over MPRIS (`lua/pdog/mpris_service.lua`). A file that plays in a folder is announced like one in its own window; Next and Previous go through the folder's audio files, which stay paused or stopped if they were, and are offered only where there is such a file. Stop from the desktop leaves the file announced as stopped, at its start, so that Play begins it again; the bar's close button is what takes it away. Tried against a private `dbus-daemon`, not with a real desktop's keys and display.
- **Cover art for the desktop** is the picture inside the file, written as a PNG into `XDG_RUNTIME_DIR`, which is in memory, so that a picture from an encrypted or removable disk isn't stored on another one (`lua/pdog/mpris_cover_art.lua`). Each running pdog writes into a directory of its own there and locks it (flock(2)). Quitting removes it. A pdog that crashed or was ended by a signal, such as SIGTERM, leaves it behind until the next pdog starts, which removes it.

## Spectrum and oscilloscope

What moves with the audio that plays. The user asked for it ("i do mean live kind BUT useful kind important too"); an LLM decided what it is.

- **The samples are those the player already sent to the output** (`Player:read_recent_samples()`), so nothing extra is decoded and the display matches what is heard.
- **The display is a UI element of its own,** so a frame redraws only it. Rebuilding the whole toolbar each frame cost 4 ms instead of 1 ms.
- **In a page,** the levels come from an `AnalyserNode`. Its `AudioContext` is created when a file first plays, because browsers don't let one run before a user action. Seen moving with a folder's audio in headless Chromium; not tried in Firefox or on a phone, and no test covers it.
- **`sound.spectrum_shape`** is `smooth` or `bars`. The user said "smooth vs pars" (read as "smooth versus bars"). An LLM decided that smooth is the default, that one button switches between them, and what the curve is. Filling the curve as one column per pixel used 26 to 31 % of a core, filling it as a path 43 %.

## The waveform timeline

The timeline of an audio file is its waveform. The user asked for visualization ("waveform, fft or whatever etc idk", "useful kind important too"); an LLM decided what it is. It is one filled shape because of the user's "why's its waveform made of little rectangles".

- **Long files** (over 34 minutes) are sampled in short bursts instead of decoded whole (`lua/video/peak_finder.lua`). The user: "we might want to make sure we can preview even for 1gb audio file". What is lost: sound between bursts isn't seen, most clipping is missed, and a file longer than its header says is shown only that far.
- **Peaks can miss** a single clipped or very short sample even in shorter files, because the decoder process runs without LuaJIT's compiler and looks at only some samples. The timeline isn't a clipping meter.
- **Stereo peaks** are of both channels mixed as FFmpeg mixes them (their sum times √½), so loud identical channels have flat tops.
- **On a thumbnail,** an audio file without a cover is its waveform, enlarged to fill the height (`picture` in `lua/pdog/sound_peaks.lua`), so thumbnails don't compare loudness. The user: "audio waveform in the folder item preview kinda really small", "it might be very quiet but still tiny line not super useful". The coordinating agent picked the design ([questions.md](questions.md)).
- **Agreed with the coordinating agent, not built:** in a page the waveform arrives only once the whole file is measured, and a thumbnail there isn't the waveform.

## The spectrogram

Another view of an audio file's window (`lua/pdog/viewers/spectrogram.lua`). The user asked for visualization ("waveform, fft or whatever etc idk", "i do mean live kind BUT useful kind important too"); an LLM decided what it is. It is there to show what people look for in a file: where a lossy file cuts off, clipping, silence.

- **It's tiled like an image** (`lua/pdog/sound_spectrograms.lua`), so zoom, scrolling and the tile cache are shared with images.
- **The app computes the FFTs and the decoder process only decodes:** a 2048-sample spectrum takes 3 ms without LuaJIT's compiler and 32 µs with it. A short file's first picture takes under 0.2 s, an hour's overview about 2.5 s.
- **A zoomed-out column is the loudest of a few spectra,** not of all samples, so that a long file isn't decoded whole.
- **In a page** it is one image below the browser's player. A window has more: zooming into finer levels, scrolling, the frequency and time under the pointer, clipping marks from the waveform's peaks for long files, and updates when settings change.
- **Limits:** no Reload, so a file that changes while open keeps its old picture; only the audio track heard when the view opens. Not tried: more than two channels, sample rates other than 44.1 kHz, real music.

## Audio and video synchronization

**The clock is the audio that is heard,** as reported by the server: audio gaps of a few milliseconds are audible, a frame 8 ms late isn't. mpv calls this ["the most robust mode"](https://mpv.io/manual/master/#options-video-sync).

- **PipeWire's position reports are uneven,** by up to 43 ms, because it counts samples as played when it takes them. The smallest values are right, so the app keeps its own clock that follows them.
- **24 fps video on a 60 Hz screen** alternates two and three refreshes per frame. Adjusting the speed instead, like mpv's `display-resample`, isn't built.
- **Measured** with a virtual speaker, the clock is within about 20 ms of the speaker, and the shown frame within 15 ms of the clock.

## Sound output

- **PulseAudio's protocol is used** even with PipeWire: PipeWire's own allows shorter delays, which video doesn't need.
- **The server buffers 200 ms,** as mpv does, because Lua's garbage collector can pause the app; sounds of up to one second are sent whole. With 36 ms pauses, a 100 ms buffer had no gaps; 50 ms had 2 on PulseAudio and 31 on PipeWire.
- **Below 20 ms delay,** as for an instrument, would need a process of its own that creates almost no garbage. Lua must never run in another library's real-time thread.

## Video decoding

- **A jump decodes from the previous key frame,** as mpv's `--hr-seek` does, which took about 0.2 s (at most 0.85 s) at 1080p. So dragging shows key frames first.
- **Subtitle text must be UTF-8 or declare its encoding,** because guessing could show wrong letters.
- **A DVD `.sub` file** doesn't contain the frame size, which is in its `.idx` file; opening the two together isn't supported.
- **Not supported:** closed captions in the video stream (CEA-608), display with more than 8 bits per color, our own HDR tone mapping (FFmpeg's conversion is used), and raw formats recognized only by file extension (G.722, SBC), as FFmpeg doesn't get the name.

### Interlaced video

- **One output frame per frame in the file** (the first field, other lines interpolated), so frame numbers and times work as in other video. So 50 fields per second are shown as 25 frames.
- **The filter is FFmpeg's bwdif.** We don't export FFmpeg's filter functions, because calling them on an unconnected filter reads invalid memory; `comb_remove` in `data/c/ffmpeg/source/comb.c` is only the calculation and keeps no state.
- **Limits:** a frame wrongly marked as interlaced loses sharpness where it moves, an unmarked one keeps its combing, telecined video isn't restored, and packed raw formats such as UYVY aren't deinterlaced.

## Images

Each open file has its own decoder process, so a malicious image can't affect another.

**Done by us because FFmpeg doesn't** (rotation, color conversion and downscaling in the app, because Lua is slow in the sandbox, where the compiler is off):

- It only reports orientation (EXIF, `irot`, `imir`).
- It decodes the tiles of HEIC and large AVIF separately, and for them ignores the container's colors and crop (`lua/image/heif_properties.lua`).
- It only passes on ICC profiles. `lua/image/colors.lua` applies those with a matrix and curves, and gray. Profiles with lookup tables and CMYK aren't applied, and the window says so.
- It mixes in the colors of transparent pixels when downscaling.

**Facts:**

- **Damaged images** are decoded strictly first, then again without checks with a warning. FFmpeg says valid parts can be reported as broken. TIFF is never strict, as FFmpeg then rejects valid files. Only an animation's first frame is checked.
- **FFmpeg doesn't report an animation's repeat count.**
- **Only JPEG can be decoded at a reduced size.** An 8000×8000 PNG takes 1 s and 275 MB; a 20,000×20,000 one 2.5 s and 1.3 GB. Starting a process takes about 25 ms.
- **Maximum size:** FFmpeg assumes 8 bytes per pixel while the format is unknown and allows 2^31 bytes, about 16,000×16,000 (`av_image_check_size2`). Our patch uses 4 bytes for JPEG and PNG, about 23,000×23,000. It isn't safe for other formats: `libavcodec/pnmdec.c` computes `width * height * 6` in 32 bits.

**Not supported:**

| | Now | What it would take |
|---|---|---|
| HEIC with transparent overlaid images | shown opaque, with a warning | compositing in `lua/image/sandboxed_image_decoder.lua` |
| Gain maps, depth maps, the second eye and bursts in HEIC | ignored | an interface to request them, and HDR output for gain maps |
| JPEG XL | an error | libjxl (5.9 MB with the encoder) and its dependencies |
| TGA | not recognized, as it has no signature | passing on the file extension |
| PSD | the only file tried, made by ImageMagick, fails in FFmpeg | tests with files from Photoshop; FFmpeg only reads the merged image |
| TIFF with several pages | first page only | libtiff or our own page list |

### SVG

`lua/svg/` is our own renderer, in Lua, in a sandboxed process.

- **Not shown:** scripts, animations, images at other addresses, fonts inside the file, `feTurbulence`, lighting and other rare filters. `.svgz` isn't decompressed.
- **In a page,** an SVG up to 500 KB is drawn by the browser in an `<img>`, which runs no scripts and loads nothing from outside.

## Files with a flattened image inside

Krita (`.kra`, `.krz`) and OpenRaster (`.ora`) files are zips that hold the layers and the whole image as a PNG, written by the program that saved the file. That PNG is shown; layers aren't drawn (`lua/image/flattened.lua` describes each format).

- **Recognized by the `mimetype` entry,** which both formats require to be first and stored.
- **A `.krz` has no full-size image by design,** so its small preview is shown, with a note.
- GIMP's `.xcf` has no flattened image, so showing it would need a layer renderer.

## Mipmap tiles

Large images are shown from 512×512 tiles at several mipmap levels, so only the visible part is loaded (`lua/image/mipmap_tiles.lua`, `lua/image/tiled_image.lua`).

- **Each pixel of a level is the mean of the pixels it covers.** FFmpeg's bicubic filter, used for other sizes, overshoots at edges and needs pixels from neighboring tiles. Approximate in two cases: JPEG's own downscaling by up to 8, and the last tile of a row or column in other formats.
- **Pages ask for one pixel per device pixel,** counting pixel densities above 2 as 2. Asking for 3/4 would transfer about 40 % less when a photo is opened and be slightly soft; the user hasn't chosen.
- **Page tiles are encoded in the app,** not in the sandboxed process: our FFmpeg has no encoders, and without the compiler a JPEG tile takes 2.2 s instead of 27 ms.

## Thumbnails

`lua/image/thumbnails.lua` follows freedesktop.org's Thumbnail Managing Standard, but in the app's own cache folder. Sharing them with other file managers is an open question ([questions.md](questions.md)). None are stored for files on encrypted or removable storage unless the thumbnails are on the same disk, so that content doesn't leak off it. Detecting fscrypt folders is untested.

## Sandboxed decoder processes

FFmpeg is C code that reads untrusted input. By Chromium's [rule of 2](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/security/rule-of-2.md), it therefore must not run with high privilege: the checks in `lua/bind` make sure we call it correctly but can't prevent bugs inside it. This describes Linux; Windows uses an AppContainer ([windows.md](windows.md)).

- **A new LuaJIT process, not a fork,** which would have a copy of the app's memory. It gets the file and a socket, and enters the sandbox before reading the first byte.
- **One process has one file,** so a malicious file can't reach another.
- **FFmpeg gets only the `fd:` protocol,** which takes a descriptor number and no name, so references to other files or addresses don't resolve.
- **Shared memory is read with `pread`, not mapped,** so truncating it only causes an error. It costs an extra copy, 0.3 ms at 1920×1080 (writing it takes 0.6 to 0.7 ms). If the compositor ever gets the memory directly, its size has to be sealed first (`F_SEAL_SHRINK`).
- **Time limits count CPU time,** so a slow disk isn't an error.
- **FFmpeg can't decode straight into the shared memory,** because it calls `get_buffer2` from its own threads, and Lua runs in one.
- Starting and sandboxing a process takes 27 ms.

### Sandbox limits

`lua/linux/seccomp_filter.lua` uses `seccomp` and Landlock, which need no privileges. The process can use the files opened for it, the shared memory, the socket, memory, threads, clocks and random numbers; nothing else. Without `seccomp`, as in some containers, opening a file fails; it's never read unprotected. Nobody has tried to break out.

- **Landlock** needs Linux 5.13 or later; without it, `seccomp` alone is used.
- **On x86_64 the kernel always allows `uretprobe` and `uprobe`** (`seccomp_uprobe_exception` in `kernel/seccomp.c`), which end the process.
- **LuaJIT's compiler is off,** so no memory has to become executable. Loading FFmpeg takes 700 ms that way, so it's switched off only after loading (23 ms).
- **The SVG process keeps the compiler** (`allows_jit`), which the user agreed to. A LuaJIT bug there allows running new machine code, not just what's already loaded; the reachable system calls are the same, and no C library reads the file. Drawing is about 6 times faster at 256 pixels and 30 times at 1024. On Windows the compiler stays off.
- `lua/pdog_tests/locked/calls.lua` checks that system calls that aren't listed, and executable memory, are refused.

Someone who takes over a process could still look for kernel bugs through the allowed calls, show something other than the file, and use CPU time. They couldn't send the content anywhere.

## The FFmpeg builds

| x86_64 | Reads | Size |
|---|---|---|
| `ffmpeg_small`, included with the app | images and audio; recognizes video | 5.8 MB |
| `ffmpeg` | everything FFmpeg can decode itself | 23.9 MB |

- **The full build is too large to include,** so `bin/luajit lua/built_from_source/ffmpeg_build.lua` builds it on the user's computer. It must match a known checksum; if Alpine changes its compiler, the checksum has to be updated. A copy is still committed in `native/` as a fallback, and the download function is unused because nothing is published. ARM and Windows only have the full build, in `native/`.
- **Both include `libdav1d`,** as FFmpeg's own AV1 decoder needs a GPU.
- **Not included:** encoders, filters except bwdif, devices, network and FFmpeg's programs. Code that isn't there can't have security holes.
- **Our changes** are `data/c/ffmpeg/source/ffmpeg.patch` and `comb.c`. The LGPL requires publishing them.
- **Licenses:** built without `--enable-gpl` and `--enable-nonfree` it is LGPL 2.1 or later ([FFmpeg's checklist](https://ffmpeg.org/legal.html)); dav1d is BSD. x264 and x265 would make FFmpeg GPL, and whether that reaches our Lua code or an app that starts it is a legal question. Encoders are discussed in [converting.md](converting.md).

## Test results for decoding

- **Damaged files:** random variants of video, images and HEIC found one FFmpeg crash, on a reserved color matrix number (H.273), now treated as unspecified (`data/tests/film/odd.mov`), and one file with times that no number can hold (`when.ivf`). One decoder process in about 30,000 exited with status 1 while opening a video; the cause is unknown.
- **HEIC with tiles** agrees with libheif within 4 of 255 for 13 of 15 files; one has transparent overlays, and in one the bitstream and container disagree on the black level, where we follow the container as the standard says.
- **FFmpeg 9.1 bugs with overlaid images in HEIC:** negative positions are read as unsigned, which we correct; the background color uses the lower 8 of 16 bits, which we can't detect.
- **Not tested:** a real speaker over hours, video and raw images straight from cameras, the sandbox on aarch64 (the emulator has no `seccomp`), and how converted HDR looks.
