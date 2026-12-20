# Large posts

Lolek sends a post as one Telegram rich message. The Telegram Bot API sends all the files of the message in one request, and Telegram rejects a request above about 60 MB (HTTP 413 "Request Entity Too Large"). For example, a post with four 1080p videos of 100 MB in total fails.

Lolek has two modes for large posts.

## With an upload channel (recommended)

Lolek uploads each file to a private channel first, five files at a time. Then it sends the post with the Telegram file IDs, so the post request has no files. The size of a post has no limit, and the videos keep their quality.

To set up the channel:

1. Create a private Telegram channel.
2. Add the bot to the channel as an admin that can post messages.
3. Get the channel id. Forward a message from the channel to a bot such as `@userinfobot`, or open the channel in Telegram Web: the id is the number after `#` in the address, with `-100` before it (for example, `-1001234567890`).
4. Set `LOLEK_UPLOAD_CHAT_ID` to the channel id and restart Lolek.

Notes:

- The uploaded messages stay in the channel. Do not delete them: the cached file IDs can stop working when Telegram removes the files.
- Telegram lets a bot post about 20 messages in one minute in one chat. A post with many files can wait for this limit, so it is slower.
- When the channel does not accept a file, Lolek writes a warning to the log and sends this file in the post request.

## Without an upload channel

The files of one post must fit in `LOLEK_MAX_UPLOAD_REQUEST_SIZE` (default `50000000` bytes). When the files are larger:

1. Lolek encodes the videos again. All the videos get the same bitrate. A video that is smaller than its share keeps its size, and the other videos get the remaining space.
2. Lolek does not encode a video when its bitrate would be less than 150 kbit/s.
3. Lolek omits the files that still do not fit, and writes a warning to the log.

`LOLEK_MAX_FILE_SIZE_TO_SEND_TO_TELEGRAM` must not be larger than `LOLEK_MAX_UPLOAD_REQUEST_SIZE`.

## With a local Bot API server

With `LOLEK_TELEGRAM_LOCAL_FILE_UPLOADS=true`, the local Bot API server reads the files from the disk. The post request has no files, so the size limit does not apply.

## Settings

| Variable | Default | Description |
| --- | --- | --- |
| `LOLEK_UPLOAD_CHAT_ID` | not set | Id of the private upload channel |
| `LOLEK_MAX_UPLOAD_REQUEST_SIZE` | `50000000` | Maximum total size of the files in one post request, without an upload channel |
