# Converting between formats

"Convert…" works for one open image. Converting many and resizing are built but nothing in the app calls them. The user's words: "jpeg png
etc... idk? some of it might be format conversion which we might want? ezgif, ffmpeg, magick, handbrake, batch conversion (automation)", and
"converting: would be neat to ahve". Automation "probably would need a 'dsl' via interpreter pattern or something" and isn't designed.
Everything below that isn't quoted was concluded by an LLM.

## How converting works

- **Converting is saving a copy in a chosen format,** not an operation of its own. A thing is already a value apart from its file (an
  `ImageComposition`, a `VideoComposition`, [making.md](making.md)), so the copy includes unsaved edits, and trimming, turning or choosing tracks
  are edits done before, not options here. Width and height are options of the copy, because the original stays unchanged. No converter type
  and no registry of format pairs.
- **One action, `convert`,** for any kind of value that has a saver, with the target as plain data (format and quality), so that it can be
  stored and later called by automation.
- **Quality is stated by the result** (exact, a size limit, a similarity), never an encoder's number as the only choice. A typed number is the
  format's usual scale ("60").
- A copy goes beside the original, numbered if the name is taken; nothing is overwritten, and the original stays. A file gets its name only
  when complete. Undo moves the copies to the trash, and does nothing if one has changed.
- **What the format can't hold is said before and after,** as a loss, not a failure. Everything else is kept, including metadata, color profile
  and orientation.
- Where the streams fit the target container (MOV to MP4, a video's audio to M4A), they should be copied without re-encoding. (Not built.)
- Nothing is a name template. The user: "keep in mind i'm not a fan of string formatting in general, as an underlying most general form". A
  result's name is a function built from parts.

These are problems other tools are often reported to have, which the design avoids: silent loss (transparency turning black, dropped tracks,
dates and metadata), silent overwriting or a prompt per file, partial files that look finished, encoder-specific quality numbers, and several
entry points (Save, Save As, Export).

## Converting many files into a folder

Agreed with the user: converting 200 photos to WebP and turning a folder of documents into a website use the same code, with different functions
passed in. The result is an ordinary `folders.Folder` whose files are converted when they're read, so writing it is copying a folder.

- `files.converted_file` makes a file from a function that converts its content. `folders.folder_from_files` makes a folder from a list of paths
  with files. All paths are known before anything is converted, because names and navigation can depend on the whole list.
- `folders.copy_folder_concurrently` copies several files at once. Its caller decides whether a file that can't be read or converted stops
  everything (a website) or is skipped and reported (photos). If something can't be written, the copying always stops.
- What a conversion loses is a data loss of the copy, through `File.list_conversion_data_losses`.
- `image.image_file_conversion` converts images in the same processes as below. `fifo_worker_pool` distributes the work to them.
- The library has no part for websites. A website is a program of its own that decides which files there are, their titles, where links lead and what
  a page looks like, and passes the files to `create_folder_from_files`. For documents it can use `documents.link_destination_resolution` (also to
  remove links and images whose file is missing), `net.urls.find_link_destination_after_move`, `documents.heading_names`,
  `documents.document_title_and_excerpt`, the `HtmlSerializer` for the content, and `pages.dom_tree` with `pages.html.serialize` for what is around it.
  `feeds.atom_feed_serializer` writes a feed, with identifiers from `web.name_based_uuid` if the entries have no URL that stays the same.
  The program of the public website is in the repository `pandoras-glass-website`.

Videos are left out for now: a converted file has to fit in memory. Nothing in the app calls any of this yet.

## Converting many images at once

How a person starts it is open. A window made by hand for it was removed: "oh god no", "WHY THE HELL DO WE HAVE CUSTOM UI AT ALL". It took one
format for everything: "what if they want to convert images to webp and audio to ogg". What should replace it is in [backlog.md](backlog.md),
"Controls from a signature" and "Converting is an interface".

Decided by the assistant, for what is built below any window:

- A folder's images directly, those in subfolders only on request (otherwise counted). Links to folders aren't followed (cycles), hidden files
  are left out.
- If writing to a folder fails (full disk), the rest of it isn't tried.
- Encoding is Lua, so each conversion runs in a process of its own at low priority. The number at once is limited by cores and by a quarter of
  free memory (about 30 bytes per pixel per image). Windows converts in the app's process, one at a time (not tried).

## Resizing images

The user: "what about width, height etc? exact values? minimum values? etc etc??" Assistants decided the rest; the data is in
`image/resizing.lua`. An image whose proportions don't allow the requested dimensions isn't converted unless cut, border (white) or stretch was
chosen. Resizing is our own code because FFmpeg's scaling lets the hidden colors of transparent pixels show at edges. "Convert…" neither asks
for dimensions nor applies them.

## Conversion features that aren't built or tried

- Savers behind `media.saving` (ImageMagick, FFmpeg) exist but the app doesn't use them, and weren't tried recently. PNG and
  JPEG writers aren't behind that interface.
- Kinds other than images. Intended order: images; audio (and a video's audio); video containers, then encoding; video to animated image; tables,
  data, texts and documents.
- Showing the real size of a result before saving; quality by measured similarity; applying dimensions from "Convert…".
- WebP, AVIF and GIF writing was never run in the app, and resizing to them wasn't tried. Nothing tells the person that building the library
  adds these formats. Also untried: the web page, 16-bit and HEIC sources, images with a color profile.

## Image, audio and video encoders

Our FFmpeg builds only decode, on purpose ([media.md](media.md)). The app writes WebP, AVIF and GIF itself, each format with an
implementation of its own behind `image.image_encoder`, which `lua/pdog/startup/image_encoders.lua` chooses. Each runs in a sandboxed
process.

| Format | Written by | Needs |
|---|---|---|
| GIF | `lua/image/gif_writer.lua` | nothing |
| WebP | libwebp, called from `lua/image/sandboxed_webp_encoder.lua` | `libwebp.so` |
| AVIF | libavif with libaom, called from `lua/image/sandboxed_avif_encoder.lua` | `libavif.so` |

The libraries aren't in the repository. `lua/built_from_source/image_encoder_build.lua` builds them on the person's computer (x86_64 Linux
only; all BSD-style). A missing library only affects its own format. At the effort used, AVIF takes seconds for 12 megapixels; higher efforts
took minutes and gave larger files.

Installed programs stay possible implementations. The user: "proprietary formats we should eventually support if theres external software that
users could run for it right". That covers formats we won't write ourselves (PSD, HEIC).

For audio and video encoders of our own, licenses decide. An FFmpeg built without `--enable-gpl` and `--enable-nonfree` stays LGPL.

| Format | Encoder | License | Note |
|---|---|---|---|
| PNG, APNG, GIF, TIFF, BMP, JPEG, FLAC, ALAC, WAV, ProRes, DNxHD, FFV1, AAC | FFmpeg's own | LGPL | |
| Opus, Vorbis | libopus, libvorbis | BSD | FFmpeg's own are incomplete or poor |
| MP3 | LAME | LGPL | |
| AAC, better at low bitrates | fdk-aac | not free | binaries may not be distributed |
| VP8, VP9, AV1 | libvpx, SVT-AV1 or libaom | BSD | |
| JPEG XL | libjxl | BSD | the app can't read it either |
| a better GIF | gifski | AGPL or paid | |
| H.264 | x264 | GPL | would make all of FFmpeg GPL |
| H.264 | OpenH264 | BSD | lower quality per bit |
| H.265 | x265 | GPL | |
| H.264, H.265, AV1 | the GPU (VAAPI, NVENC, Media Foundation, VideoToolbox) | driver's | |

Patents are separate from licenses. H.264: Cisco pays the fees only for its own OpenH264 binary, downloaded separately to the person's computer,
switchable off, with the notice "OpenH264 Video Codec provided by Cisco Systems, Inc."; the remaining US patents should expire around the end of
2027. H.265: fee pools. AAC: a pool exists; Fedora ships only the Low Complexity profile. AV1, VP9, Opus, FLAC, Vorbis, WebP and PNG were designed
to be royalty-free. Whether GPL code in a separate sandboxed process makes the app GPL is an unanswered legal question.

## Open questions about converting

Each has what is assumed until the user answers.

1. Is converting one action for one or many things, with no window made by hand? What replaces the window for many is open.
2. No trimming or track choice while converting, as they're edits. Assumed: none; width and height are the exception.
3. Where copies go. Assumed: beside the original, new ending, a number if taken; no folder question or name template.
4. The original always stays; no "convert and delete".
5. Transparency into a format without it. Assumed: white, said as a loss; the color a setting (not built).
6. Metadata is kept, including a photo's location; "Save a copy without metadata" drops it.
7. Default quality. Assumed: images at a visually equal similarity (to be measured), audio at usually transparent bitrates (Opus 128 kbit/s, MP3
   V2), video at the encoder's defaults.
8. Seeing the result first. Assumed: the copy is written and can be undone. Or does it open unsaved until Save?
9. Encoders. Assumed: our own library (libwebp, an AV1 encoder, libopus, LAME, FFmpeg's; about 10 MB), installed programs as alternatives.
10. H.264. Assumed: none of our own (AV1 or VP9 instead; H.264 through an installed FFmpeg or the GPU). Or Cisco's OpenH264 binary, or x264 (GPL).
11. MP3 and AAC of our own, given the AAC patent pool. Assumed: yes.
12. Video to GIF. Assumed: at most 480 px wide and 15 fps, both settings; the selected part, with a warning above 30 s.
13. How many conversions at once. Assumed: by cores and memory (setting `most_conversions_at_once`).
14. JPEG XL. Assumed: not now.
