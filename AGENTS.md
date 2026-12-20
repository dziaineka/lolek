# Agent Instructions for Lolek

Lolek is an Elixir/OTP Telegram bot (ExGram). It gets a post URL, downloads the media with yt-dlp or gallery-dl, converts it with ffmpeg, and sends the post back as one Telegram rich message. The tool versions are in `.tool-versions` (mise). The production runs in Docker or Nix.

## Commands

see `Makefile`

Run `make check` before each commit. All checks must pass.

## Code Style

- Each module must have a short `@moduledoc` (1-2 sentences).
- Each public function must have a `@spec`. Complex private functions should have one too.
- Each struct must have a `@type`.
- Prefer typed structs over maps.
- Do not use `alias`. Write the full module names.
- Do not use `import`, except for the ExGram macros.
- Do not write excessive comments which are self-obvious from code.

## Architecture

### Processing

`Lolek.Handler` processes each URL in these steps: metadata, cache lookup, download, conversion with enrichment (in parallel), and Telegram send. Each step is logged with `timed_step`. `Lolek.ProcessingDeadline` limits the time of one request and stops its commands.

`Lolek.File.file_state()` gives the state of a URL cache folder:

```
{:new_file, _} -> {:downloaded_media, _, _} -> {:prepared_media, _, _} -> {:sent_media, _, _}
{:ready_media, entries}  # cached Telegram file_ids
{:text_post, _, text}    # post without media
```

### Rich Message Posts

Lolek sends each post as one Telegram rich message (`sendRichMessage`, Bot API 10.1+). The message looks like the source post.

## Configuration

`config/runtime.exs` reads all the environment variables. `config/.env.default` shows the defaults (Lolek does not load it at runtime).

- `config/runtime.exs` parses and validates all values at startup. A bad value raises a clear error.
- In `lib/`, use only `Application.fetch_env!(:lolek, key)`. Do not use `System.get_env` or `Application.get_env` with a default.

See `config/.env.default` for config example

## External Tools

yt-dlp, gallery-dl, ffmpeg/ffprobe, and Python 3 (for yt-dlp). The Docker image has all of them. The ffmpeg build and the host render device must support VAAPI or QSV for hardware encoding.

## Documentation

`README.md` has a short overview and one link to `docs/README.md`. Put the user docs in `docs/`, and add a link to each new document in `docs/README.md`.
