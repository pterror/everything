# Sound packs for keys

Mechvibes is a program that plays the sounds of a mechanical keyboard while one types. The user, on its sound packs: "we should recognize those just like vsixs".
The rest was decided by an LLM, including that a pack's folder opens as the pack first, not as a folder that offers it.

A pack opens as a page with a keyboard (`lua/pdog/viewers/sound_pack.lua`), which sounds while that window has the keyboard. The sounds can also play in all apps (below).
Not built: `random_pitch` (the page says so), shipping a pack with the app, and installing one into Mechvibes.

## Key sounds in all apps

On Linux, keys and mouse buttons can sound whichever app has the keyboard. The user wants key sounds to be more secure as an option, "e.g. restricted permissions on the key sounds dir(s) etc". The rest was decided by an LLM.

Reading every key is what a keylogger does, so it isn't done by a program that runs as the person: Linux lets only root and the group `input` read `/dev/input`, and a
person in that group would let every one of their programs read every key. Two services of the system do it instead:

- The **player** (`lua/pdog/startup/key_sound_player_program.lua`) is the only one that reads the keyboard. It is started as root, creates its socket, becomes
  the person's user with the group `input`, and only then opens the devices that were named on its command line. As its user ids changed, and as it sets
  `PR_SET_DUMPABLE` to 0, no program of the person can attach to it or read its memory. It reads nothing that the person's programs can change, except what
  arrives on its socket, which is one fixed format with limits (`lua/key_sounds/prepared_key_sounds_message.lua`). It starts no other program, writes no key
  anywhere and sends nothing back on the socket. It only plays.
- The **preparation** process (`lua/pdog/startup/key_sound_preparation_program.lua`) reads the settings and the pack, decodes the sounds with pdog's sandboxed
  FFmpeg and sends the samples to the player, again whenever the settings or the pack's folder change. It has no access to the keyboard. So a pack is never read
  by a process that can read the keyboard. When it stops, the player stops reading the devices.

Nothing is grabbed: other programs get all keys as before. A device that connects again is opened again. Both processes sleep until something happens; the kernel is
told not to wake the player for mouse movement (`EVIOCSMASK`).

Which sound plays: what the pack says for the key or button. A key that a format 1 pack with one file per key doesn't mention plays the pack's `sound`. A mouse button that
the pack's `config.json` doesn't mention plays `mouse0.wav` when pressed and `mouse1.wav` when released, if the folder has them. Keys are told apart by where they
are (the Linux key code), not by the keyboard layout. Only packs in a folder work, not ZIPs.

### Settings

In `settings.toml` ([settings.md](settings.md)):

```toml
[key_sounds]
play_key_sounds_in_all_apps = true
key_sound_pack_folder = "~/key-sound-pack"
key_sound_volume_percent = 100
play_random_key_sounds = false
```

With `play_random_key_sounds`, the sounds of all keys are put together, and each key press plays a random one of them. Mouse buttons keep their own sounds.

A pack page that has the keyboard still plays its own sounds, so there a key sounds twice.

### What a recording of the sound reveals

Any program of the person can record what the sound server plays, and a microphone or a call hears the speakers. Without the lock (below), any program of the person
can also change `settings.toml` and the pack, for example to a pack with a clearly different sound for every key.

| | Each key has its own sound (default) | Random sounds |
|---|---|---|
| Without the lock | Which keys were pressed, so also passwords. | When keys and buttons were pressed and released, and whether it was a key or a mouse button. But any program of the person can turn random sounds off or change the pack, and then record which keys are pressed. |
| With the lock | Which keys were pressed, if the recorder has the pack, or learns its sounds by recording while you type text that it knows, or by how often each sound occurs in a language. Keeping the pack secret therefore protects little. No program of the person can change the sounds. | When keys and buttons were pressed and released, and whether it was a key or a mouse button, not which key. No program of the person can change that. |

The times between key presses are still there in every case; from them, one can statistically guess some of what was typed.

Also:

- The player reads the chosen devices whoever is using them. If another person uses the computer in the same seat (fast user switching, or a lock screen), the
  programs of the user whose sound server plays can record that person's typing in the same way.
- A program of the person can stop or kill the player, which makes it silent, and take the place of the sound server's socket, which is a way of recording.

### Setting it up

The code has to be where only root can change it, as whoever can change it can read the keyboard. The player refuses to start otherwise.

1. Copy pdog, as root:

   ```sh
   sudo mkdir -p /opt/pdog
   sudo cp -R bin data lua native /opt/pdog/
   ```

   Copy it again to update.
2. Find the names of your keyboard and mouse: `grep Name= /proc/bus/input/devices`. Give `--input-device` once for each. A device can have several entries with
   the same name; all of them are read.
3. Write the two units, with your user name and your devices. In systemd, write `%` as `%%` and `$` as `$$`.

   `/etc/systemd/system/pdog-key-sound-player.service`:

   ```ini
   [Unit]
   Description=Plays key sounds (reads the keyboard)

   [Service]
   ExecStart=/opt/pdog/bin/pdog start=pdog.startup.key_sound_player_program --key-sounds-user=NAME "--input-device=KEYBOARD NAME" "--input-device=MOUSE NAME" --prepared-sounds-socket=/run/pdog-key-sounds/prepared-sounds
   RuntimeDirectory=pdog-key-sounds
   Restart=on-failure

   [Install]
   WantedBy=multi-user.target
   ```

   `/etc/systemd/system/pdog-key-sound-preparation.service`:

   ```ini
   [Unit]
   Description=Prepares the sounds for pdog-key-sound-player
   After=pdog-key-sound-player.service

   [Service]
   User=NAME
   ExecStart=/opt/pdog/bin/pdog start=pdog.startup.key_sound_preparation_program --prepared-sounds-socket=/run/pdog-key-sounds/prepared-sounds
   Restart=on-failure

   [Install]
   WantedBy=multi-user.target
   ```

   If your `XDG_CONFIG_HOME` isn't `~/.config`, add `Environment=XDG_CONFIG_HOME=…` to the second.
4. `sudo systemctl daemon-reload && sudo systemctl enable --now pdog-key-sound-player pdog-key-sound-preparation`, and turn it on in the settings. Errors are in
   `journalctl -u pdog-key-sound-player -u pdog-key-sound-preparation`.

The player needs a PulseAudio or PipeWire server (`--sound-server-socket=PATH` if its socket isn't `/run/user/UID/pulse/native`).

On NixOS the same two services, with the package of `package.nix`, which is in the store and so only root can change it:

```nix
let
  pdog = pkgs.callPackage "${pdogSource}/package.nix" { };
  start = "${pdog}/bin/pdog start=pdog.startup.";
  socket = "--prepared-sounds-socket=/run/pdog-key-sounds/prepared-sounds";
in {
  systemd.services.pdog-key-sound-player = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = ''${start}key_sound_player_program --key-sounds-user=NAME "--input-device=KEYBOARD NAME" "--input-device=MOUSE NAME" ${socket}'';
      RuntimeDirectory = "pdog-key-sounds";
      Restart = "on-failure";
    };
  };
  systemd.services.pdog-key-sound-preparation = {
    wantedBy = [ "multi-user.target" ];
    after = [ "pdog-key-sound-player.service" ];
    serviceConfig = {
      User = "NAME";
      ExecStart = "${start}key_sound_preparation_program ${socket}";
      Restart = "on-failure";
    };
  };
}
```

### Locking the sounds

An administrator can fix which sound each key plays, and whether the sounds are random. The preparation process then runs as a user of its own, takes the settings
from a file that only root can change, and refuses that file and every file of the pack unless only root can change them and the folders above them. The player takes
sounds from that user alone, so no program of the person can send others.

1. Create the user: `sudo useradd --system --no-create-home --shell /usr/sbin/nologin pdog-key-sounds`.
2. Copy the pack, as root, for example with `sudo cp -R ~/key-sound-pack /etc/pdog-key-sound-pack`.
3. Write the settings to `/etc/pdog-key-sounds.toml`, with the pack's absolute path.
4. In the player's unit, add `--prepared-sounds-sender-user=pdog-key-sounds`. In the other unit, set `User=pdog-key-sounds` and add
   `--locked-settings-file=/etc/pdog-key-sounds.toml`.

The `[key_sounds]` settings in the person's `settings.toml` then have no effect. The lock doesn't keep a person with administrator rights from changing anything.

## Recognition

A pack has no file extension, so every folder that is opened, and every ZIP that nothing else shows, is checked for `config.json`.

A ZIP also counts if its only top-level folder has the `config.json`. Listing a large archive takes about a second, so that folder is first guessed from the first
4 KB of the ZIP (`lua/key_sounds/zip_beginning.lua`). So the pack isn't recognized if large top-level files come before the folder. Mechvibes takes a `config.json`
at any depth; here a deeper one opens as an archive, and its folder as the pack.

## The two formats

From <https://github.com/hainguyents13/mechvibes> (MIT) at commit `a39e0b8a224cdcd7b66979fcd3fe12c76222bfe2`. Format 2 is documented there in
`docs/soundpack-config-v2.md`. Format 1 isn't documented; what's here is what `src/utils/config_converter.rs` does with it.

| | Format 1 | Format 2 |
|---|---|---|
| Told apart by (`soundpack_validator.rs`) | `config_version` 1, or none with `defines` and `sound` | `config_version` 2, number or text, with `definitions` or `defs` |
| Keys | `defines`, by iohook's numbers, in decimal | `definitions`, by W3C `KeyboardEvent.code` names; mouse buttons are `MouseLeft` and so on |
| One file for all keys | `key_define_type` "single": file `sound`, per key `[start, length]` in ms | `definition_method` "single": file `audio_file`, per key `timing`: `[[start, end], …]` in ms |
| A file per key | "multi": per key a file name, played whole; `null`, "" and "null" mean none | "multi": per key `audio_file`, else the pack's; without `timing` played whole |
| Sound on release | the key's number with a 0 in front, which Mechvibes uses in mouse packs | the second pair of `timing`. With more than two pairs Mechvibes plays nothing |
| Several recordings per key | no | `variants`, only with one file and not for mouse buttons |
| Loudness | no | `options.recommended_volume`, 0 to 2 |

Mechvibes converts a format 1 pack without `sound` by taking any sound file in the folder. We report that no file is named.

## Playing

- The MP3 encoder's delay (25 ms with LAME at 44.1 kHz) is removed, as the file states it. Mechvibes 3 keeps it (Symphonia 0.5.4 with `enable_gapless` off; read in
  `soundpack_loader.rs`, not run), so it plays such a file 25 ms earlier than we do. We keep ours: the times in Mechvibes' own packs fit the file without the delay
  (`vibrate.mp3`: sounds begin at 100 and 370 ms without it, at 125 and 395 ms with it; the pack says 99 and 368).
- WAV, FLAC, Ogg Vorbis, Opus and MP3 were checked to be exact to the sample, from the start and after seeking.
- From key press to the first samples reaching the output: median 5 ms, 95% under 11 ms (headless Sway, private PulseAudio, virtual keyboard). The first key in a
  window takes 55 to 77 ms, mostly because the window reads the compose table then.
- Windows reports neither which physical key was pressed nor releases, so there a key is found by what it types, as on a US keyboard, and only a click plays the
  release sound.
- Playing in all apps was tried with made-up input devices and a private PulseAudio server with a null sink: a sound that starts while another plays was heard 2.5 ms sooner
  than with the script that it replaces (median 10.9 against 13.4 ms), and neither process woke up in 10 seconds without a key press.
- Not tried: a real keyboard and speakers, PipeWire, the systemd units, becoming the user from root, GNOME, Hyprland, Windows. Format 1 and one file per key were
  only tried with packs made from format 2 ones, or made up for the test.
