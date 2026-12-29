# Changelog

## Unreleased

- The folder under Save To… is no longer cut to "Downloa…" on macOS 26

## 0.2

- While a file converts, the wheel is one whole ring that fills with green. It pops and throws a few sparks when everything is saved
- Several files can become different formats in one go. Turn off Apply to All under the wheel, or press A, to pick file by file
- By Kind picks one format for each kind of file when songs, photos and others are mixed
- Skip leaves a file out, and a review page shows every pick before the conversion starts
- The progress and the count of saved files are right when many files become one archive
- A click just beside the text under the wheel no longer closes the wheel when Apply to All is there
- Resize brings files under a size in KB, MB or GB, or to a width, height or percentage. Pick the unit, then the number, or type any number on the wheel. It works for photos, PDFs (file size only), and video and compressed audio when FFmpeg is installed
- Resize packs a PDF tighter before it touches the pictures. Text stays text, and links and bookmarks stay
- One PDF is now called Merge PDF. It also takes PDFs, alone or mixed with images and documents, and opens a page where you drag the files into order first
- In a merged PDF, images get paper-sized pages in their own shape, and each file gets a bookmark
- Clicking the ring in the menu bar opens a menu with Open Wheel, Choose Files…, Settings…, About Mold and Quit Mold
- Settings show what they are set to, and say in the wheel when a shortcut is taken or a permission is missing. The menu bar opens them in the wheel too
- The shortcuts are now Control-Option-click, Control-Command-M, Option-Shift-Space and Option-Space. Control-Option-M is gone, because VoiceOver uses those keys
- Control-Command-M opens the wheel until Control-Option-click has its permission
- Clearer names on the wheel: Choose…, Save To…, Last File, Show in Finder, Convert Again and New Files. Quality and Save To… show what they are set to
- An arrow in the hole goes back one step, and the page shrinks into the slice that opened it. An X stops a conversion or closes the wheel
- Picking a quality stays on the page and moves the checkmark
- More keys while the wheel is open: Tab, Command-O, Command-Comma, Command-Period, Command-W and Command-Q
- VoiceOver reads each page, its slices, the button in the hole, the progress and the results
- A conversion you stop keeps the files that were already saved, and says how many
- The formats of a file's own kind come first, so PNG to JPEG takes one click
- Errors opens a page with every file that couldn't be converted. Point at a file to read why, or copy the list
- Error messages say what went wrong and what you can do
- With the wheel closed, the ring in the menu bar shows the progress and a notification tells you when it's done
- Quitting during a conversion asks you to quit again
- When Mold opens at login, only the ring appears

## 0.1

The first public release.

- A Liquid Glass wheel that opens around the cursor with Control-Option-click
- Converts images, documents, data, audio, video, archives, fonts, 3D and subtitles, all on your Mac
- Works with files selected in Finder, dropped, pasted or chosen
- More video and audio formats when FFmpeg is installed
