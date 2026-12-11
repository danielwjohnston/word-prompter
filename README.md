# Word Prompter

A teleprompter that runs from Word documents. It works online in Edge or Chrome, and on a Windows PC with no internet.

- Opens .docx files and updates when the document is saved
- Reads the newsroom template with a page for each story (`STORY #:`, `SLUG:`, `FORMAT:`), and leaves out blanks and pages that were not used
- Read rates for each presenter, or from lines such as `PROMPTER - RATE 14` in the script
- A Show menu to hide story titles, cues, production lines or package endings, so only the words are left
- Follows the presenter's voice, holds through ad libs and picks up again, with a sound meter to show that the microphone works

`Show.html` is a show builder: a rundown and its scripts in one page, for people without Word. It keeps shows in the browser, and `Prompter.html#show=<id>` reads them from there. It has start, end and back times, over/under and a live show bar. A show can be shared so several laptops edit it at once. Anyone can make an account with their own password. Every show belongs to a station by its call letters (KWES), and everyone an admin has put at that station can open and edit it; a show can also be sent to anyone with an account by its link, and the owner can make a new link to revoke link-only access. Someone without a station sees only the shows they made and the ones sent to them. Admins give stations, a new password, or turn an account off under Accounts in the sign-in box (the button at the top right), and anyone signed in can change their own password there. There is no email, so a forgotten password goes through an admin. The first admin is made in the Supabase SQL editor, as the Accounts part of `supabase.sql` says. **Print or PDF...** prints the rundown or the scripts, or makes either as a PDF that opens in a new tab, so an iPad can keep it in Files, mark it up or send it; the PDF is made on the device and needs no internet. Under Shows, one button makes all the shows of a day from `SCHEDULE` in `Show.html`. Anyone can archive a show or put it back, and whoever made it can delete it from the archive. The shared shows are in a Supabase database set up by `supabase.sql`. The key in `Show.html` is the public one and opens nothing without signing in.

### Prompters that scroll together

Every prompter opened on the same show can follow one leader, so they all show the same words at the reading line, whatever their screen or text size. The button next to Follow voice (shortcut L) says which it is:

- **Leading:** the others follow this one. Turning on Follow voice or Auto scroll makes a prompter the leader; if another one is leading, it asks first. Click to stop leading.
- **Following:** this prompter shows what the leader shows. Moving it by hand (drag, wheel, arrows, Back to top) puts it on its own.
- **On my own:** scrolls independently. Click to follow the leader again.

The show builder shows who leads, next to the sign-in button, and an admin can click **Clear** there to stop that prompter leading (it stops following its voice and scrolling) so that no prompter leads until one is turned on again; it needs the part of `supabase.sql` about clearing the prompter leader. Windows of the same browser always reach each other. Other devices reach each other when the show is shared and everyone is signed in, through a private Supabase Realtime channel for the show that only those who can open the show can join; it needs the last part of `supabase.sql`. Prompters started from a Word document by the launcher don't take part yet.

### Save a show for Word Prompter or WinPlus-IP

In the show builder, choose **Save show...**.

- **Word Prompter (.json)** saves the full editable show. Use **Open a saved show...** to bring the backup back into Word Prompter.
- **WinPlus-IP (.awp)** and **WinPlus-IP (.xml)** save the same rundown format. In WinPlus-IP, choose **File → Open** and select the download. Each script paragraph is a separate block. Talent names, production cues and sound bites get their own blocks. Skipped stories are marked dropped.
- **WinPlus-IP Shared Directory** keeps a rundown in a newsroom's watched folder up to date. In desktop Edge or Chrome, check the air date, then choose **Choose folder and start updates...** and select the directory configured in WinPlus-IP. In WinPlus-IP, use **Open run order from newsroom** and select the show's name. Keep the show builder open on one publishing laptop. To disconnect, choose **Save show... → Stop updates**. Selecting another show or closing the tab also ends updates. Select the folder again to resume.

The Shared Directory export uses the show's on-air and off-air times. Set both times if WinPlus-IP expects a nonzero rundown length; a missing start time uses midnight and a missing end time uses the start time, and an earlier end time falls on the following day. The builder writes extensionless story files and then the tab-separated `.DAT` index. Editing a script raises that story's revision. Skipped stories and empty placeholders are omitted. Set the newsroom's encoding to UTF-8 and its bracket preferences to treat square brackets as instructions and angle brackets as sound on tape. Presenter names use instruction cues in this format. Because WinPlus-IP parses `[ ]`, `< >` and `{ }` in Shared Directory story files, avoid literal angle or curly brackets in spoken copy when syncing to a Shared Directory (or use `.awp`/`.xml`, where they stay plain text). Old `WP*.DAT` files and folders are never deleted automatically; clear old shows from the watched folder periodically.

### Show layouts from Cuez

New shows start from the station's Cuez episode templates. **Make a day's shows** gives each show in `SCHEDULE` its layout, and **New show** has a list to choose one. Each Cuez part is a block and each item a story, with its Shot as the format, its Anchor as the talent, its producer notes and its prompter text. Items that float in Cuez are skipped. The producer and switcher rows (SHOW PRODUCER, PCR PRODUCER, PRESHOW CONFIG) are left out, and pre-show items and floating parts go into a last block, skipped. Camera, clip and graphics cues stay in Cuez.

When the Cuez templates change: open each one in Cuez, paste `tools/cuez_export.js` into the browser console, then run `cuezDownload()` to save `cuez-templates.json`. Then `node tools/cuez_templates.mjs cuez-templates.json` rewrites the templates in `Show.html`. Which template each show uses is `LAYOUTS` in that file. Only templates belong here, never a day's scripts.

### Keep every rundown in WinPlus-IP without a browser

`winplus-sync.mjs` does the Shared Directory updates for a whole station, unattended, on the prompter PC (it needs Node). Double-click `Start WinPlus Sync.cmd`. The first time, it asks for the email and password of an account at the station; it keeps only Supabase's sign-in, in `%LOCALAPPDATA%\WordPrompter`, never the password. A separate account for it is best, because it shows as present on every show it follows.

It follows the station's shows for today and tomorrow, by the date at the end of their names ("5pm - Thu Dec 10", as Make a day's shows names them), and leaves out archived shows. Every two seconds it writes their changes into `C:\WordPrompter\Rundowns` (or `--folder`), in the same files and revisions as the show builder's Shared Directory option, so the two agree. Don't also publish the same show to the same folder from a browser. Rundowns Word Prompter made are moved to `Old` two days after their air date; nothing is deleted. Only one copy runs at a time. It writes a log to `%LOCALAPPDATA%\WordPrompter\winplus-sync.log`, and keeps retrying if the internet or the sign-in drops. Other options: `--station KWES`, `--days 2`.

`tools/enps_to_show.py` turns archived ENPS rundowns (the XML files of an ENPS archive) into show files for Open a saved show, and `tools/enps_list.py` lists a month of them with their air times. Their output holds real scripts: keep it out of this repository.

`Prompter.html` is the whole prompter. `Start-Prompter.ps1` is the launcher for offline PCs. `sw.js` lets the web version open without internet. After changing any of the files in the zip, run `build.ps1` to rebuild `WordPrompter.zip`.

On an offline PC, Follow voice uses [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) with a streaming speech model if they are in a `speech` folder next to the launcher. That folder is not in this repository. Where it exists, `build.ps1` also makes `WordPrompter-offline.zip`, which includes it. Without it, Follow voice uses the recognizer built into Windows, which often mishears.

Don't put real scripts in this repository: everything in it is also on the public website.
