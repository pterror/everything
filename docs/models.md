# 3D models

The app shows glTF 2.0 files (`.glb`, `.gltf`, `.vrm`) in windows, previews and web pages. The user asked for a "3d model preview" after GPU
rendering. The headers of the files in `lua/model_3d/` describe the data and the interfaces; this document has what they don't.

## Design

- A reader turns a file into a `Scene` (`scene.lua`), a drawer turns a `Scene` and a camera into pixels (`drawing.lua`), and one Way
  (`lua/pdog/viewers/model.lua`) shows any `Scene`. Neither the `Scene` nor the Way depends on glTF or Vulkan. A model is a scene, where camera and
  time give a picture, as the user's "images are fields" are from position to color.
- glTF is the only format read. OBJ, STL and PLY are listed as 3D models (`lua/files/file_categories.lua`) but have no reader.
- The file's vertex and index bytes are used as they are, and each drawer reads them through views like glTF's accessors. A large model doesn't
  become Lua tables or a converted second set of arrays.
- On drawing by GPU or by CPU the user said: "we'd need to support both software and hardware rendering anyway right? although if hardware
  rendering is easier software can go in backlog, idk up to u". Built: drawing with Vulkan, on a GPU or on a CPU driver such as Mesa's lavapipe.
  Not built: drawing without Vulkan.
- Windows has no model viewing yet: `lua/windows/system.lua` provides neither the reader nor the drawer.

## Reading a file that comes from anywhere

The JSON is parsed in a sandboxed process. The reader is type-checked Lua, so this isn't for memory safety: it lets the kernel enforce limits on
memory and CPU time, and the window never waits for a parser. A broken file may still have taken the process over, so the app checks everything
it answers again.

The geometry never passes through that process. The app checks indices and positions itself, in slices of a few milliseconds, because the
sandboxed process runs without LuaJIT's compiler and would be some fifty times slower (an estimate). Vulkan's `robustBufferAccess` is on, so an
index that slips through gives a wrong triangle and reads no other memory.

Limits are in bytes and seconds, never in numbers of items, because how many items a file has must not be assumed. The settings are under
`model_limits`.

A `.gltf` may name other files. Only relative paths that stay in its folder are read, and nothing is fetched from a network.

Not read:

- Sparse or unaligned accessors whose bytes are in a separate buffer file: the reader opens no other file.
- JSON nested more than 32 deep (`lua/web/json.lua`): the whole file is refused.
- Draco, meshopt and KTX2: the user agreed to leave them out for now, and no C++ is vendored for them. Draco and Basis (KTX2) are large C++
  libraries; a meshopt decoder is small enough to write in Lua.

The reader needs about 35 times the size of the JSON in memory.

## What is drawn

Drawn: base color and its texture, vertex colors, opaque, masked and blended materials, one- or two-sided faces, unlit materials, flat shading
where a mesh has no normals, and `KHR_texture_transform`.

Not drawn yet:

- Metalness and roughness, normal, occlusion and emissive maps. The `Scene` has them.
- The file's lights. No message is shown.
- `EXT_mesh_gpu_instancing`: the mesh appears once, with a message.
- Animations, points and lines, and any glTF scene but the default one. Skins and morph targets are applied only to an avatar that moves (below);
  otherwise the mesh appears as stored, in its bind pose. The app gives **no message** for any of these.
- See-through parts are drawn after the solid ones but not sorted by distance, so overlapping ones can look wrong.

A file that requires an unsupported extension isn't shown at all, because guessing what the extension changes could show something wrong. A damaged
part is left out and the rest is shown. A model with textures that can't be read is shown in plain colors with a message (the user's answer).

### Light on a model

There is one directional light plus ambient light. This is a placeholder; the user: "things like single point source e.g. seem arbitrary". Less
arbitrary, and not built: the file's own lights (`KHR_lights_punctual`), and for a file without lights an environment that lights from all around
and shows in reflections, which is what three.js, Blender and the glTF sample viewer do by default. Metalness and roughness need it too.

## Drawing with Vulkan

Each frame is drawn offscreen by a GPU process that only draws models. If the window is painted on the same graphics card, the frame stays there: the
model process exports images as dma-bufs, and the window's GPU process imports them once and paints from them (`lua/linux/shared_gpu_image_pool.lua`).

- Each model has three such images. The app counts who uses each one, and a frame is only written into an image that nothing displays or reads.
- The app only passes a frame on once the GPU has finished it. So no half-drawn frame is shown, and the window never waits for a model.
- The frame is read back into memory instead if the window is painted by the CPU or on another card, if sharing fails, for previews, and for the
  first few frames of each new size, until the images have been created. While the window is painted on the GPU, the CPU still needs the pixels now and then to find out
  where the model can be clicked, so a few frames are also read back.
- If the model process ends, the window goes on and the model comes back after a little over a second. If the window's GPU process ends, the CPU
  paints the window, with frames that are read back, until that process has started again.

**Full resolution while moving.** A frame always has all device pixels of the view. Only antialiasing is left out while the view moves, if drawing with
it takes more than 40 ms, and it's back when the view rests. Frames that also upload data or create images don't count for this, because they say
nothing about the following ones. Only the latest view is drawn after the current frame, so the model is never more than one frame behind.

**A separate GPU process.** A process that doesn't answer an order for 6 s is ended, and a large model on a CPU driver can come near that. With
their own process, models can't take the window painter down. The user allowed models on a real GPU and wants the app to survive if it fails.

**Few Vulkan features.** Every new Vulkan call brings rules that have to be reviewed by hand in `data/vulkan/held`. So the vertex shader reads the
file's bytes from a storage buffer (no vertex input state), and textures have no sampler: the shader wraps and blends four texels itself, with no
smaller mip levels, and supersampling reduces flicker. A sampler would add objects, image layouts per level and their rules.

**Time limits on a GPU.** A submitted order can't be interrupted. If it runs for about 10 s the kernel resets the GPU for every program, and ending
the process doesn't take the order back. So a frame is split into orders, each of which can cost at most 50 ms by an estimate: costs of a fragment
and of a vertex, measured when the model process starts, times the most there can be. Fragments are bounded by scissor rectangles and by the sum of
triangle areas and perimeters; with rectangles alone, a torus of a million triangles (long thin runs) was estimated at 2.8 s. A CPU driver isn't
reset, so there an order is just filled to about 50 ms by how long the last one took. On a GPU the app sends an order while the one before it still
runs, but the GPU process gives the GPU only one at a time, so the limit stays the same.

What this limit doesn't cover:

- The estimate may be 10 to 20 times too low, and the GPU is measured once, though it may be clocked down or hot later.
- Uploading textures, and clearing and reading back the picture, aren't counted; their size is limited instead.
- The app computes the area sums and the GPU process takes them as given.
- A hostile file can keep the GPU busy with 50 ms orders until the time limit for a frame.

**Speed**, from the pointer's move to the finished frame in the app, antialiased unless noted (median, Ryzen 9 9900X):

| Textured triangles | Device pixels | Built-in graphics (two compute units) | lavapipe |
| --- | --- | --- | --- |
| 2,000 | 800×600 | 1.9 ms | 7.6 ms |
| 2,000 | 1600×1200 | 3.0 ms | 35 ms |
| 1,000,000 | 800×600 | 3.7 ms | 69 ms, not antialiased |
| 1,000,000 | 1600×1200 | 8.6 ms | 80 ms, not antialiased |

After that the window waits for its next frame and is painted, which took 6 to 8 ms together on the built-in graphics at 60 Hz. Fewer pixels would
help little with many triangles on lavapipe, as most of its time goes into the vertices. No other GPU has been tried, and sharing frames has only
been tried with Mesa's RADV driver.

Costs that grow with the model: every order lists its draws again with the camera's constants, and the app keeps a copy of the geometry and the
textures besides the one on the GPU.

## Opening, turning and previews

- Dragging turns the model; the user: "makes sense, how pan though". So Shift+drag, middle-button drag and Space+drag pan. All of these are bindings,
  and the arrow keys turn too, so nothing needs a drag (WCAG 2.5.7).
- A drag on a picture may move its window or drag the file. On a model it turns the model, so the window is moved by its handle.
- There is nothing behind a model by default, as for pictures ("i prefer transparent background"), and clicks go through where nothing is drawn.
- A model in an archive opens too (the user: "hmm opening glb in zip no worky?"). It's read into memory as a whole, so it has a size limit that a
  file on disk doesn't, and a `.gltf` takes its buffers and textures from the entries beside it. A web page doesn't open archives.
- Previews are only made of files up to 64 MiB.

## Avatars (VRM)

The user: ".vrm/.vroid previews how hard". A `.vrm` is a binary glTF with the extension `VRM` (version 0.x, faces -Z) or `VRMC_vrm` (1.0, faces +Z);
`Scene.front` makes both face the viewer.

- MToon materials are shown in base color and texture without light, the fallback that the MToon specification allows. The shade color would need
  three more numbers per draw in the records, both shaders, the transfer from the reader and the web page's types; a faithful one also a second
  texture per draw.
- In windows an avatar moves as its specification says (`lua/model_3d/avatar_motion.lua`): the chosen expression, look-at, node constraints and
  spring bones with their colliders. The "Expression" control picks one expression; nothing blinks by itself. "Eyes" is "Look at viewer" (the
  default) or "Look ahead". Turning the view left or right, by key or drag, turns the model, so its hair swings. Nothing is redrawn once everything
  rests. Vertices are moved on the CPU and uploaded to the card.
- A file decides how long a step of the motion takes, so setting an avatar up, its motion and moving its vertices are sliced computations
  (`media.sliced_computation`): the window stays responsive, and a heavy avatar moves at fewer frames a second. A frame waits for its pose,
  so such a model also follows a drag that much later. Spring bones that compute for more than 50 ms in one step are no longer simulated.
- Measured 2027-01-03 on a Ryzen 9 9900X, with made-up avatars whose added vertices each hang on four joints and have one morph target.
  Time from a new pose until the frame's orders are sent (deforming, bounds, records), and the longest time without a break: 30,000
  vertices 20 ms and 6 ms; 100,000 vertices 80 ms and 13 ms; 300,000 vertices 200 ms and 21 ms. The first pose, which also reads the
  vertices, takes 45, 160 and 660 ms. The motion itself takes under 1 ms. Uploading the 7 MB of the 300,000 vertices to the card takes
  3 to 12 ms (median 6), in the GPU process. With 200,000 nodes in one chain, each with an aim constraint, the longest time without a
  break is 42 ms.
- Previews, tiles and web pages show the avatar as stored, without a notice.
- In windows a tile is the avatar's own thumbnail if it has one: for a made-up avatar (9 MB, 58,000 triangles) drawn on the CPU it took about 0.1 s,
  drawing the model 0.85 to 1.1 s. Web pages always draw their tiles.
- `.vroid` projects aren't shown: see [questions.md](questions.md). Metadata: [metadata.md](metadata.md).

## In a web page

The browser draws the model with WebGL 2, so turning it costs no round trip. The computer first drew every view and sent pictures; the user
rejected that ("bandwidth AND latency????????", "consider downscaling textures + progressive streaming idk"), having already required a thin client
that is "not fucking vnc". A device may keep anything it's allowed to display, so the model's data is sent to it.

What is sent (`lua/model_3d/sent.lua`, `lua/pdog/model_views.lua`): a description; the ranges of the file's buffers as stored, which WebGL takes
without conversion, largest parts first; then, once all geometry is there, textures scaled down and re-encoded on the computer, first small, then
at the size the device can show. The page draws parts as they arrive. There is no coarse stand-in for a huge mesh; whether one is needed is for the
user to say, after large models turn out to feel slow.

A model over the page's geometry limit shows a still picture drawn by the computer, with "Load anyway". A model over the computer's own geometry
limit isn't sent at all. Without WebGL 2 the page shows an error.

Shared with the computer's drawing: reading and checking the file, the camera, the Way and the shading code (`lua/model_3d/shading.lua`). Separate:
the API calls and how vertices are fetched, as WebGL 2 has no storage buffers. WebGL 2 is the minimum for its 32-bit indices, non-power-of-two
textures with mipmaps, sRGB textures, multisampling and shader derivatives.

About browsers:

- They keep only a limited number of WebGL contexts (about 16, and a phone drops them in the background), so a model that hasn't been seen for five
  seconds gives its context up and reloads when seen again.
- With `EXT_clip_control` depth is reversed 32-bit float as on the GPU path; without it, near and far planes are fitted to the scene, and the
  nearest thousandth of the far distance is clipped.
- Tried only with made-up models in headless Chrome and Firefox. With surfaces very close together, Firefox told apart as much as 32-bit depth
  allows; Chrome's software renderer (SwiftShader) did worse even on a plain canvas. Chrome on a real GPU wasn't tried.
