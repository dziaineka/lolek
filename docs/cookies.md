# Cookies

Instagram and some other sites need a logged-in session. Export the cookies of the bot's accounts to a `cookies.txt` file (Netscape format) and set `LOLEK_GALLERY_DL_COOKIES_FILE` and `LOLEK_YT_DLP_COOKIES_FILE`.

Set `LOLEK_ADMIN_CHAT_ID` to your Telegram user id to get these features:

- **Alerts.** Lolek sends you a message when the login cookies of a site expire in 7 days or less, or when a site rejects the cookies (for example, HTTP 401). One message tells about all affected sites, at most one time in 24 hours.
- **Upload.** Send a fresh `cookies.txt` file to the bot in a private chat. Lolek keeps only the cookies of the supported sites, saves them in `<download dir>/.lolek/cookies.txt`, and uses them immediately. Then it deletes your message with the file and tells you which logins the file has. Lolek uses the newer file: the uploaded file or the configured file.

To remove the cookies of other sites before you send the file, run:

```bash
mix lolek.cookies.clean cookies.txt   # writes cookies.lolek.txt
```

The task keeps only the cookies of Instagram, X, YouTube, Facebook, TikTok, Threads, Bluesky, and Coub (the bot does the same with an uploaded file), and shows the logins in the file. Send `cookies.lolek.txt` to the bot.

A cookies file gives full access to the logged-in accounts. Use separate accounts for the bot, and export the cookies from a browser profile that has only these accounts. Telegram keeps the files of bot chats on its servers, and bot chats are not end-to-end encrypted.
