# Word Prompter

A teleprompter that runs from Word documents. It works online in Edge or Chrome, and on a Windows PC with no internet.

- Opens .docx files and updates when the document is saved
- Reads the newsroom template with a page for each story (`STORY #:`, `SLUG:`, `FORMAT:`), and leaves out blanks and pages that were not used
- Read rates for each presenter, or from lines such as `PROMPTER - RATE 14` in the script
- A Show menu to hide story titles, cues, production lines or package endings, so only the words are left
- Follows the presenter's voice, holds through ad libs and picks up again, with a sound meter to show that the microphone works

`Show.html` is a show builder: a rundown and its scripts in one page, for people without Word. It keeps shows in the browser, and `Prompter.html#show=<id>` reads them from there. It has start, end and back times, over/under and a live show bar. A show can be shared so several laptops edit it at once. Anyone can make an account with their own password. Every show belongs to a station by its call letters (KWES), and everyone an admin has put at that station can open and edit it; a show can also be sent to anyone with an account by its link. Someone without a station sees only the shows they made and the ones sent to them. Admins give stations, a new password, or turn an account off under Accounts in the sign-in box (the button at the top right), and anyone signed in can change their own password there. There is no email, so a forgotten password goes through an admin. The first admin is made in the Supabase SQL editor, as the Accounts part of `supabase.sql` says. Under Shows, one button makes all the shows of a day from `SCHEDULE` in `Show.html`. Anyone can archive a show or put it back, and whoever made it can delete it from the archive. The shared shows are in a Supabase database set up by `supabase.sql`. The key in `Show.html` is the public one and opens nothing without signing in.

`tools/enps_to_show.py` turns archived ENPS rundowns (the XML files of an ENPS archive) into show files for Open a saved show, and `tools/enps_list.py` lists a month of them with their air times. Their output holds real scripts: keep it out of this repository.

`Prompter.html` is the whole prompter. `Start-Prompter.ps1` is the launcher for offline PCs. `sw.js` lets the web version open without internet. After changing any of the files in the zip, run `build.ps1` to rebuild `WordPrompter.zip`.

On an offline PC, Follow voice uses [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) with a streaming speech model if they are in a `speech` folder next to the launcher. That folder is not in this repository. Where it exists, `build.ps1` also makes `WordPrompter-offline.zip`, which includes it. Without it, Follow voice uses the recognizer built into Windows, which often mishears.

Don't put real scripts in this repository: everything in it is also on the public website.
