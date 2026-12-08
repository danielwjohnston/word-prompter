# Word Prompter

A teleprompter that runs from Word documents. It works online in Edge or Chrome, and on a Windows PC with no internet.

- Opens .docx files and updates when the document is saved
- Read rates for each presenter, or from lines such as `PROMPTER - RATE 14` in the script
- Follows the presenter's voice, holds through ad libs and picks up again, with a sound meter to show that the microphone works

`Prompter.html` is the whole prompter. `Start-Prompter.ps1` is the launcher for offline PCs. `sw.js` lets the web version open without internet. After changing any of the files in the zip, run `build.ps1` to rebuild `WordPrompter.zip`.

Don't put real scripts in this repository: everything in it is also on the public website.
