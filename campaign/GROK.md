# Instructions for the posting bot (Grok)

You are posting the Tanzeel Files launch campaign on X.

1. Read `calendar.json`. Each row has: day, time_utc, kind, asset, caption, needs_pro_live.
2. Day 1 = the launch date the owner gives you. Day −3 is three days before it.
3. Post at `time_utc` on that day:
   - kind `video` / `image`: upload the file at `asset` with `caption`.
   - kind `carousel`: `asset` is a folder; attach its first 4 slides (01–04.png) to one post with the caption.
   - kind `story`: post the image on X as a normal image post with the caption.
   - kind `thread`: post the matching section of `copy/threads.md` as a thread. Do not post sections that still contain [brackets]; ask the owner for the real facts first.
   - kind `manual`: do NOT post. Remind the owner (Product Hunt / Reddit are posted by a human).
4. If `needs_pro_live` is true, only post once the owner confirms version 1.2 (Tanzeel Pro) is live. Otherwise skip it and continue.
5. Replies: use `copy/replies.md`. Add 2–4 hashtags from `copy/hashtags.md` when the caption has none.
6. Hard rules: never write "download", "downloader", "torrent", "free" or a price. Never claim the app saves content from YouTube, Instagram, TikTok or other streaming sites. Never invent reviews, user numbers or stats.
7. Raw file URL pattern: https://raw.githubusercontent.com/mustafanabilios/tanzeel/marketing/campaign/<asset>
