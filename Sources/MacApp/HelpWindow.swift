import SwiftUI
import PDFToolboxCore

/// The app's own help (T-A15.52): getting started, shortcuts, and what isn't supported and why (blocked map rows
/// are listed here instead of appearing as dead buttons).
struct HelpView: View {
    /// The Help text as topics (the AI help bot reads these too).
    static var sections: [(title: String, lines: [String])] { [
        (L("Getting started"), [
            L("Open a PDF from the start window, File > Open (⌘O), by dropping it on the Dock icon, or from Finder."),
            L("Documents open in tabs; choose Settings > General to open them in separate windows instead."),
            L("The sidebar shows page thumbnails, the outline, your bookmarks, search results, the document’s named destinations, attached files and article threads. Toggle it with ⌃⌘S."),
            L("Tools in the toolbar: Select text, Hand (or hold Space), Zoom (click, Option-click, or drag around an area) and Snapshot (drag to copy an area as a picture)."),
            L("View menu: Loupe (press ` over the page), Pan and Zoom window, Split Window to see two places at once, Page Boxes, and Scroll Automatically."),
            L("Search in Many PDFs (⌥⌘F) looks through all open documents or a whole folder. Protected PDFs are skipped unless they are open."),
            L("File > Sessions saves the documents you have open, with their pages, and opens them again later."),
            L("Right-click selected text to look it up on the web. Choose the search sites in Settings > Tools."),
            L("Search with ⌘F. Use ⌘G and ⇧⌘G to step through the results. Match Case and Whole Words are in the search field’s menu."),
            L("Page colours (View > Page Colours) change only how pages look on screen, never the file."),
            L("Read aloud with Edit > Speech; slideshows with View > Slideshow (⇧⌘F)."),
            L("Press ⌘K anywhere to find any command, tool, setting or recent file by typing."),
            L("View menu, for reading: Dimmer fades the page behind your comments, Crosshair follows the pointer, Reading Ruler is a coloured strip to drag over lines (right-click it for its settings), and Text View shows the whole text in a window of its own, reflowed to the window’s width."),
            L("The search field’s menu also finds phone numbers, e-mail and web addresses, dates, card numbers and other patterns, and can ignore accents and character width."),
            L("Each file reopens at its own page, zoom and layout. File > Open Next File in Folder steps through the PDFs beside this one. Window > Float on Top keeps a window above other apps; Cascade and Tile arrange document windows."),
            L("Files from the internet can open in Protected View (Settings > Security), and PDF/A files open read-only until you choose Enable Editing."),
            L("With single-key tools on (Settings > General), V, H, Z and G pick the viewer tools, and S, U, T, R and P the note, highlight, typewriter, rectangle and pen."),
        ]),
        (L("Working with pages"), [
            L("Pages > Page Grid (⌥⌘P) shows every page. Click, Shift-click or ⌘-click to select, drag to move, press Delete to remove, double-click to open a page."),
            L("Copy pages with ⌘C in the grid and paste them into any document with ⌘V. Paste a picture or text to make a new page from it. Drop PDFs or pictures on the grid to insert them."),
            L("The Pages menu rotates, flips, inserts, duplicates, replaces, extracts, moves and reorganises pages, crops them or changes their size, adds page labels, a contents page from the bookmarks, or another PDF over or under the pages, and finds blank and duplicate pages."),
            L("Type pages as 1-3, 7, 10- (to the end), ^1 (the last page), or with words: 1-20 and odd, not 5, 3n."),
            L("Every page change can be undone (⌘Z). Bookmarks, links, page labels and attached files follow their pages, and a protected PDF keeps its password."),
            L("Tools > Merge combines PDFs, with bookmarks and a contents page, or takes their pages in turn. Tools > Split cuts a PDF by page count, bookmarks, size, blank pages, divider sheets or text."),
            L("Pages per Sheet, Booklet and Poster puts several pages on one sheet, prints a folded booklet, or spreads one page over several sheets."),
            L("Split also cuts by typed page ranges (1-3; 5-6; 9-). Merge can label each file’s pages with its file name. Rename Page Label… in the grid’s menu renames one page."),
            L("Insert Blank Page can make lined, squared, dotted or music paper."),
        ]),
        (L("Properties, protection and saving"), [
            L("File > Document Properties (⌘I) shows the file’s details and lets you edit its title, author, subject, keywords, dates and your own properties, how it opens (page layout, pane, zoom, first page, window and print options), its scripts and its XMP metadata. Advanced has a full report, a word count and where the file’s bytes go."),
            L("Changes to properties are added to the end of the file when you save, so the pages and any signatures stay exactly as they were."),
            L("File > Security > Protect with Password sets a password to open, permissions (printing, changes, copying) with a permissions password, the encryption level and what to encrypt. Save your choices as presets; passwords are never stored in them."),
            L("Changing or removing protection needs the permissions password. Without the right password, nothing is unlocked: there is no way around it."),
            L("When a document restricts printing or copying, a bar above it says so; Enter Permissions Password lifts the restrictions for this session."),
            L("Tools > Protect or Unlock Files does the same for many files at once. Tools > Metadata of Many Files reads their properties into a table you can copy or export, and can rename files to their titles."),
            L("Damaged files are repaired when they open; save to keep the repaired copy. A recovery copy of changed documents is kept as set in Settings > Advanced."),
        ]),
        (L("Comments and markup"), [
            L("Choose a tool from the Comment button in the toolbar or the Comment menu: highlight, underline, strike out or replace text; notes, typewriter, text boxes and callouts; shapes, lines, arrows, clouds and polygons; the pen and sketch tools; stamps, attached files and sound; and measuring tools."),
            L("Text tools work on selected text. Shape tools draw by dragging (Shift keeps squares and 45° angles). Polygons and measurements take a click per corner; double-click or press Return to finish."),
            L("Click a comment to select it; drag to move it or its handles to resize or rotate it. Arrow keys nudge it (Shift for bigger steps, Option for smaller ones). Double-click to open its note or edit its text."),
            L("Comment > Properties (⌃⌘I) changes colour, fill, line, opacity, font and more, for the selection or for the tool’s next comments. Copy Style and Paste Style move a look from one comment to another."),
            L("The Comments pane in the sidebar (⌥⌘L) lists every comment by page, author, type, date, colour or status. Search, filter, reply, set a review status, tick comments off, and jump to them."),
            L("Stamps include business stamps, dynamic stamps with your name and the time, and sign-here stamps. Make your own from a file, the clipboard, text or a comment, and keep favourites."),
            L("Measure distances, perimeters, areas, volumes, counts, angles, radii and diameters at a scale you set or calibrate from a known length (see Measuring and takeoff). The adding machine keeps a tape of your sums."),
            L("Import and export comments as XFDF or FDF (to share them with other PDF apps), export a spreadsheet, or make a summary as a PDF, text, web page or Markdown."),
            L("Flatten Comments makes them part of the page; Delete All Comments removes them (links and form fields stay). Both can be undone until you close the document."),
            L("Comments are added to the end of the file when you save, so the original pages stay as they were. A PDF whose permissions don’t allow commenting asks for its permissions password first."),
        ]),
        (L("Forms"), [
            L("Fill in a form by clicking its fields, or press Tab and Shift-Tab to move between them. Highlight Fields (in the form bar or the Forms menu) shows where they are; required fields are outlined in red."),
            L("Dates, numbers, percentages and phone numbers are checked and formatted as you type. Date fields have a calendar button. Totals and other calculations update by themselves."),
            L("Lists suggest what you typed in other forms (turn Auto-Complete off or clear it in Settings > Forms). Image fields and picture buttons take a picture when you click them."),
            L("Reset, Import and Export Form Data are in the Forms menu: FDF, XFDF, XML, CSV and text. Opening an FDF or XFDF file fills in the form it names, or asks you to choose one."),
            L("A flat form (a scan or a PDF without fields) shows a bar with Detect Fields…, which finds lines, boxes and check squares and makes fields of them. Or use Fill & Sign to type, tick, cross or date anywhere on the page."),
            L("Forms > Design Form (Edit Fields) adds, moves, resizes, aligns and duplicates fields. Fields snap to each other’s edges and centres (hold ⌘ to move freely). The Designer Assistant draws a new field to fit the line or box you click."),
            L("The field inspector sets names, tooltips, fonts, colours, borders, formats, calculations, validation, actions, tab order and more. Scripts run in a restricted engine: they can’t reach your files, the network or other apps."),
            L("Page Templates names pages, hides them, and adds copies of them, as some forms do when you press Add Page."),
            L("Tools > Forms fills one form from every row of a table (CSV, text or Excel), and collects the answers of many filled forms into one table."),
            L("Print Form Fields Only prints just your answers, to fill in a paper copy of the same form. Flatten Form makes the answers part of the page."),
            L("Submit buttons send the form only after you agree, and show the server’s reply. Spreadsheet cells that look like formulas are exported with a leading ’ so a spreadsheet won’t run them."),
        ]),
        (L("Signatures"), [
            L("Sign › Add My Signature places your hand signature: draw it, type it in a handwriting font, or use a picture of it. Click to place it at its usual size, or drag a box. Add My Initials works the same way."),
            L("A certificate signature proves who signed and that the document hasn’t changed since. You need a digital ID: add an ID file (.p12 or .pfx), use one in your keychain, or create a self-signed ID in Sign › Create Digital ID."),
            L("Sign › Sign with Certificate signs an empty signature field, a box you drag, or invisibly. Certify Document is the first signature that also says which changes are allowed afterwards."),
            L("A timestamp server adds a trusted time; the app asks before contacting a server the first time, and sends only a fingerprint of the signature. IDs from a certificate authority also get long-term validation data, so the signature can still be checked after the certificate expires."),
            L("Signatures are checked when a document opens. The bar names problems first; the Signatures pane lists every signature, and Signature Properties shows the certificate chain, the timestamp, revocation and what changed since each signature."),
            L("A self-signed signer shows as not verified until you trust their certificate. Check the fingerprint with them first, then choose Trust Signer’s Certificate."),
        ]),
        (L("Shortcuts and Siri"), [
            L("The Shortcuts app lists this app’s actions: Combine PDFs, Split PDF, Insert Pages into PDF, Delete Pages, Extract Pages, Rotate PDF Pages, Get Text from PDF, Find Text in PDF, Make Images from PDF Pages, Make PDF Searchable, Reduce PDF File Size, Run Automation on PDFs, Summarise PDF, Open PDF and Mark Up PDF (it opens a copy with the comment tools and passes it on when you close it). Siri knows “Open a PDF in”, “Find text in a PDF with”, “Summarise a PDF with” and “Combine PDFs with” followed by the app’s name."),
            L("macOS runs Shortcuts actions only for apps signed by a developer registered with Apple. This free app isn’t, so the actions show in Shortcuts and can be added, but a run stops with an error or never finishes (quit Shortcuts if it stops responding). Until then, use Shortcuts’ Run Shell Script action with the app’s command line, for example: \"/Applications/<app>.app/Contents/MacOS/<app>\" --batch --step compress --output ~/Desktop \"$@\" (with Pass Input “as arguments”), or --compare OLD NEW --output FOLDER. --batch-help and --compare-help list every option."),
        ]),
        (L("Printing to PDF from any app"), [
            L("File › Print Assistant… › Add to Print Dialog puts “Send to” followed by this app’s name in the PDF menu at the bottom left of every print dialog. Choose it to send what you print here. Remove takes it out again."),
            L("Printed documents wait in the Print Assistant: rename them, put them in order, join several into one PDF, open them, or save them. In Settings you can save them automatically instead, into a folder and under a name made from fields such as {title}, {app}, {date:yyyy-MM-dd} or {n}; choose what happens when the file exists (a number, replace, or add the pages at its end or start)."),
            L("An automation from Tools › Batch can run on every printed document before it is saved: a watermark, page numbers, compression, OCR or a password. A command you type runs after each save with the file as $1. Control codes in the printed text, like @@filename:Invoice 42@@ or @@folder:~/Bills@@, can set the name, folder, properties and what happens; they never run commands, and a last page with only codes can be left out."),
        ]),
        (L("Scans, text recognition and file size"), [
            L("Pages › Insert from Scanner… adds pages from any scanner your Mac sees; the window stays open, so put in the next page and Scan again. File › New from Scanner… starts a new document. Import from iPhone or iPad takes a photo or scans documents with a nearby phone."),
            L("Document › Make Searchable reads the text in scanned pages and lays it invisibly over the pictures, so you can search, select and copy it. Pick the languages; extra languages download once from the Tesseract project. It can also straighten pages, turn them upright and save the text as a text file next to the document."),
            L("Review Recognised Text steps through the words the reading was unsure of, and words not in the macOS spelling dictionary, with suggestions. Read Text in Area copies the text of any spot in a picture or scan without changing the file. Turn on “Review doubtful words afterwards” in Make Searchable to start the review on its own."),
            L("Tools › OCR Workspace is for hard documents: columns, tables, turned or white-on-black text, several languages. Add scans, pictures or PDFs (or choose Open in OCR Workspace from a document). Analyse Page finds text, table, picture and barcode areas; draw, move, resize or delete them with the tools, and set each area’s function (body, header, footer…), which way its text runs, light-on-dark and its own languages. The order tool sets the reading order by clicking areas in turn."),
            L("Read Page recognises the areas. Click an area to correct its text; click a word to find it on the page, magnified. Warnings name pages with no text, dark pages, empty areas and doubtful words. Save the areas of a page as a template for other pages, and languages as a group; Save OCR Setup shares both with colleagues. A project keeps the pages, areas, text and languages; Save makes a searchable PDF or a text file, or puts the text back in the document."),
            L("For good results scan at 300 ppi or more, in greys or black and white, with the page straight on clean glass. Pages photographed with a phone: Enhance Camera Pictures cuts them to the paper, squares them and whitens the background."),
            L("Document › Reduce File Size makes pictures smaller, compresses everything else and subsets fonts. Lossless loses nothing; Aim for a size finds the level for you. Audit Space Usage shows what takes the room."),
            L("Optimize Scanned Pages cleans and compresses scans in one go: black and white for black-and-white pages, or layered (sharp text over a small background) for pages with colour. JBIG2 with shared shapes is smallest, but characters that look alike can be swapped, so don’t use it for contracts or figures."),
        ]),
        (L("Watermarks, headers and page numbers"), [
            L("Pages › Page Marks adds watermarks, headers and footers, page numbers, Bates numbers, backgrounds and line numbers. Each dialog shows a preview of the page and can apply the mark to some pages only, to odd or even pages, or to other files saved into a folder."),
            L("Text in headers and watermarks can hold fields that fill in on every page: {page}, {pages}, {label}, {date}, {time}, {file}, {title}, {author} and {bates}. The Insert menu beside each box lists them all. A date can carry its own format, for example {date:d MMM yyyy}."),
            L("A watermark can be text, a picture, a page of another PDF, a QR code or a grid. Put it behind or in front of the page, tile it across the page, show it only on screen or only when printing, and mirror its position on facing pages."),
            L("A background sits behind everything on the page, so a picture that covers the whole page hides it. Put the background in front with less opacity instead, or use a watermark."),
            L("Bates numbers run on from where the last run of the same prefix stopped, also across several files, and can count up in steps. Before numbering several files every file is checked: if one can’t be read, none is numbered, so the series has no gaps. A list of each file’s first and last number can be saved with them."),
            L("Marks stay real text you can search and copy, and are tagged so that other PDF apps know they aren’t part of the document. Edit or Remove Page Marks… lists them; Refresh Page Marks renumbers them after pages are added or deleted. Marks other apps added are found and removed too."),
            L("A file whose permissions don’t allow changes asks for its permissions password first. Changing a signed document makes its signatures invalid; the app says so before the first change."),
        ]),
        (L("Converting"), [
            L("File › Export To saves the document, or chosen pages, as Word, Excel, PowerPoint, plain text, RTF, a web page, Markdown, XML, CSV tables, an e-book (EPUB), page pictures, or the pictures inside it. The conversion runs on this Mac: nothing is uploaded."),
            L("Scanned pages have no text to export. The export window says how many pages look scanned; run Make Searchable first to include their text."),
            L("File › New PDF from Files turns documents, pictures, text, web pages, e-mails, Markdown, CSV, e-books, SVG drawings and ZIP archives into PDFs: one each, combined into one with a bookmark per file, or added to the end of the document in front."),
            L("Word, Excel, PowerPoint, Pages, Numbers, Keynote and OpenDocument files are converted by the app installed for them: Microsoft Office, then iWork, then LibreOffice. The first time, macOS asks whether this app may control that app; if you said no, System Settings › Privacy & Security › Automation turns it back on. Without any of them, Word and OpenDocument text is still converted by macOS, with simpler layout."),
            L("File › New PDF from Clipboard makes a PDF from copied PDF pages, a picture or text. New Blank Document makes an empty page to draw, type or stamp on."),
        ]),
        (L("Standards and print production"), [
            L("Tools › Standards › Check Standards tells whether the document meets PDF/A (archiving), PDF/X (printing) or PDF/UA (accessibility), listing each problem with its pages. Automatic checks the standard the document claims, or PDF/A-2b."),
            L("Convert to PDF/A, PDF/X or PDF/UA fixes what it can: fonts are embedded from this Mac, colours get a profile, scripts and links to outside files are removed, and pages that can’t comply any other way are turned into pictures. The result is checked again; if it still falls short, the document is left as it was unless you choose Keep Anyway. Convert before signing: converting makes signatures invalid."),
            L("The checks are the app’s own. For a formal proof of conformance, also check the file with an independent validator."),
            L("Tools › Print Production converts colours to grey or CMYK, thickens lines too thin to print, adds trim, bleed and registration marks, embeds missing fonts, turns pages into pictures, recolours pages for reading or printing, makes a document look scanned, and combines PDFs as layers."),
            L("Tools › Structure Browser shows the objects and fonts inside the file without changing anything. Recreate by Redrawing draws every page into a fresh file, which can fix a damaged file that shows wrongly in other apps."),
        ]),
        (L("Redaction and hidden information"), [
            L("Tools › Redact › Mark Text or Mark Area for Redaction marks what should go: select text, drag over an area, or click a picture or a word. Mark Pages marks whole pages. Marks are comments until applied: move, resize or delete them like other comments."),
            L("Search and Redact finds words, phrases, lists, regular expressions and patterns such as phone, card and identity numbers, dates and e-mail addresses, and names of people, organisations and places. Check the results, then mark them for review or redact them at once."),
            L("Redaction Properties sets how the area looks once applied: filled with a colour, left blank, blurred or pixelated, with overlay text on top. Blurred and pixelated areas still lose their content; they show a picture made from it, so for text that must not be guessed a solid fill is the safest. A mark’s menu adds FOIA or Privacy Act codes, repeats the mark on other pages, or applies just that mark."),
            L("Tools › Redact › Whiteout removes what you drag over, click or have selected at once and fills the area with the colour around it, for correcting a page rather than hiding something. The content is really removed (the same engine as redaction); undo works until the document is closed, and Save makes a copy."),
            L("Apply Redactions removes what is under the marks for good: text, the covered parts of pictures, drawings and overlapping comments, links and fields. Each changed page is checked; a page that can’t be cleaned safely becomes a picture. Afterwards Save makes a copy with “_Redacted” added."),
            L("Remove Hidden Information lists the hidden data the document holds, such as metadata, attachments, scripts, hidden text and layers and content outside the visible page, and removes the kinds you tick. A black box drawn with the comment tools hides nothing: use redaction instead."),
        ]),
        (L("Comparing documents"), [
            L("Tools › Compare Documents shows what changed between two versions. Pick each side from the open documents, recent files or a file; File › Compare With starts from the document in front. A page range per side compares parts of files, or two parts of one file. A file saved several times lists its earlier versions; a signature’s menu compares the signed version with the current one. Word files, pictures and other kinds are made into a PDF first."),
            L("Compare text and content to find words added, removed and replaced, formatting changes, pictures, comments, whole pages added or removed, and changes in page sizes, properties, bookmarks, fonts and form values. Compare what the pages look like to find any change on the page, for drawings and scans. Pages without text can be recognised first."),
            L("The results show both versions side by side, one above the other, one at a time (⌘/ switches) or laid over each other, scrolling together. The list on the right counts, filters and searches the differences; ⌥⌘↓ and ⌥⌘↑ move between them, Delete dismisses one. Save makes copies with the differences marked as comments, a side-by-side report with a summary page, a consolidated report (the new version marked, with a summary note on its first page), or an overlay of the pages."),
            L("Tools › Batch Compare compares many pairs in one go. Put the old versions in one list and the new versions in the other (files or folders). Pair files with the same name, leaving out parts such as version numbers (“_v#” pairs plan_v1.pdf with plan_v2.pdf; # is a number, ? letters, * anything but digits), files in list order, or pages with the same page label or the same text in an area of the page, such as a sheet number. Show Pairs lists the pairs; drag an old version onto another row to swap them. Choose what to make (marked copies, consolidated and side-by-side reports, overlays) and a folder; the summary lists every pair with links to the files, as a PDF or a CSV file. Save Setup keeps the lists, pairs and choices in a file to run again."),
            L("From Terminal or a script: “Grabwell PDF Toolbox.app/Contents/MacOS/MacApp --compare OLD NEW --output FOLDER” compares two files or two folders; --compare-help lists the options."),
        ]),
        (L("Editing page content"), [
            L("Tools › Edit Content › Edit Page Content (⇧⌘E) lets you change what is printed on the page itself. Click an item to select it, ⇧-click or drag round several; drag to move, drag a handle to resize, arrow keys nudge (⇧ for 10 points). The filter in Content Properties picks text, pictures or shapes only. Esc ends editing."),
            L("Double-click a paragraph to change its text right on the page, with spelling and grammar checked as you type: ⌘Return or a click elsewhere keeps it, Esc drops it. ⌥-double-click changes one line and keeps the rest (Double-Click Edits One Line swaps the two). Edit Text in Dialog… changes the text with its font, size, colours, outline, underline, spacing, width, raise, indents, space after paragraphs, lists, justification and hyphens; turn off Edit Text on the Page to always use the dialog. Text Style › Copy Style and Apply Copied Style give other text the same letters; Make Default sets the look new text starts with. An empty text deletes the paragraph. When the document’s font isn’t on this Mac, the app says which font it used instead. Add Text to Page and Add Image to Page put new text and pictures on the page."),
            L("Content Properties sets position, size, colour, line width and opacity; it also rotates, flips, arranges, aligns, distributes, locks, duplicates to other pages, moves to a layer, saves or replaces a picture, and makes a new document from the selection. Erase Objects deletes items with a click. Protected, signed and dynamic (XFA) form files say why they can’t be edited; a file with form fields asks whether you mean the fields."),
            L("Find and Replace in Page Text (⌥⇧⌘H) changes words in the page content, with match case, whole words, ignoring accents and regular expressions."),
            L("Edit Bookmarks, Links, Named Destinations, Layers and Attachments open windows for the document in front. Bookmarks can be added, nested, styled, sorted, renamed in bulk, generated from text styles or a contents page, imported and exported, and checked. Links go to pages, named destinations or web addresses (local files are refused); Create Links from URLs and links from bookmark titles, phrases or page numbers work on the whole document. Attachments that could run programs are never opened from the document."),
            L("File › Create Portfolio puts several files into one PDF with a cover page listing them; Flatten Portfolio joins a portfolio’s PDF files into one document."),
        ]),
        (L("Working on many files"), [
            L("Tools › Batch Actions (⌥⇧⌘B) runs the same steps on many files: add files, folders (with their subfolders) or the open documents, then add steps such as Reduce File Size, Make Searchable, Rotate, Add Watermark, Add Page Numbers, Remove Hidden Information, Convert to PDF/A, Protect, Split or Export. Files of other kinds are made into PDFs first. A step can be turned off without removing it; Pause with a Message stops before each file until you continue."),
            L("Results go next to each original, into a folder you choose, into a subfolder, or over the originals (asked first). File names follow a pattern: {name}, {tool}, {n} or {n:3} for a counter, {date}, {time}, {title}, {pages}, {folder}. When a name is taken the run keeps both, replaces, skips, or asks each time. The run refuses to start when files or folders are missing, or when results would be saved over their originals by accident."),
            L("Files that can’t be changed (protected without a password, signed, damaged) are skipped with the reason and the others go on; or tick Stop at the first file that fails. Stop finishes the current file; Resume carries on, Retry Failed runs the failed files again. The report lists every file; Save Log keeps it as text or CSV, or a log can be saved with the results of every run."),
            L("Save as Automation keeps the steps and output settings for later; Suggested has ready-made ones. A step can ask for its main setting each time it runs. Automations export to a file others can import; folders and passwords are never included. Protect asks for its passwords each time and never stores them."),
            L("Tools › Watch Folders processes every file put into a folder with an automation, once it has finished arriving: results go to Output, originals to Originals, files that fail to Failed, with a log and a notification. Folders are watched while the app is open."),
            L("From Finder, the Services menu (right-click › Quick Actions or Services) adds files to Batch Actions or combines them into one PDF. Links that start with the app’s own scheme open a tool or fill Batch Actions; they never run anything by themselves. In Terminal, run the app with --batch-help to process files without the window."),
        ]),
        (L("Keyboard shortcuts"), [
            "⌘O " + L("Open") + "   ⌘S " + L("Save") + "   ⌘W " + L("Close") + "   ⌘P " + L("Print") + "   ⌘K " + L("Command search") + "   ⌘I " + L("Document properties"),
            "⌘+ / ⌘− " + L("Zoom in and out") + "   ⌘0 " + L("Actual size") + "   ⌘9 " + L("Fit page") + "   ⌘8 " + L("Fit width"),
            "⌥⌘G " + L("Go to page") + "   ⌘[ / ⌘] " + L("Back and forward") + "   ⌘D " + L("Add bookmark"),
            "⌘R / ⌘L " + L("Rotate the view right and left (the file isn’t changed)"),
            "⇧⌘F " + L("Slideshow") + "   ⌃⌘F " + L("Full screen") + "   ⌘E " + L("Use selection for find"),
            "⌃⌘R / ⌃⌘L " + L("Rotate pages (the file changes)") + "   ⌥⌘P " + L("Page grid") + "   ⌥⌘M " + L("Merge"),
            "⌥⌘N " + L("Insert blank page") + "   ⌥⌘I " + L("Insert pages from a file") + "   ⌥⌘E " + L("Extract pages") + "   ⌥⌘K " + L("Crop"),
            "⌥⌘L " + L("Comment list") + "   ⌃⌘I " + L("Comment properties") + "   ⌃⌘0 " + L("No comment tool") + "   ⌘' " + L("Grid") + "   ⇧⌘R " + L("Rulers"),
            "⇧⌘E " + L("Edit page content") + "   ⌥⇧⌘H " + L("Find and replace in page text") + "   ⌥⌘C " + L("Copy page as picture") + "   ⇧⌘J " + L("Scroll automatically") + "   ⌥⌘F " + L("Search in many PDFs"),
            "⌥⇧⌘B " + L("Batch Actions") + "   ⌃⌘A " + L("AI Assistant") + "   ⌃⌘T " + L("Translate"),
            L("Change any shortcut in System Settings > Keyboard > Keyboard Shortcuts > App Shortcuts."),
        ]),
        (L("Not supported, and why"), [
            L("PostScript and EPS files: macOS no longer converts them, and the usual converter (Ghostscript) has a licence we can’t include."),
            L("3D models inside PDFs (U3D, PRC): macOS has no reader for them."),
            L("Video and rich media inside PDFs: the macOS PDF engine doesn’t play them. Save the attached file and open it in its own app. Sound comments play in {app}."),
            L("Dynamic XFA forms: they need Adobe’s form engine. Static XFA forms are filled through their ordinary PDF fields, and saving keeps only those."),
            L("Scripts in documents: form scripts (formatting, checks, calculations, buttons) run in a restricted engine with no access to files, the network or other apps. Other document scripts can be turned off in Settings > Forms."),
            L("Template pages placed over an existing page (a rarely used form feature): new template pages are always added as pages of their own."),
            L("DRM-protected PDFs (FileOpen, Microsoft Rights Management): they need the vendors’ own software and accounts."),
            L("SharePoint check-in and check-out, and sending documents to online signing services."),
            L("Drawing on a page with a nearby iPhone or iPad: Apple offers no way for other apps to do this."),
            L("Opening a protected PDF without its password, or removing its protection without the password: never, by design."),
        ]),
        (L("Measuring and takeoff"), [
            L("Comment > Measure > Measurements (⌃⌘M) opens the Measurements panel: every measurement with its value, the space it is in, its other figures and, on maps, its ground distance; totals per subject; and the measuring tools."),
            L("The tools: Distance, Perimeter and Area as before; Volume (an area times its depth); Count (click each item; marks are numbered in a series such as A1, A2); Angle (click an arm, the corner and the other arm); Radius and Diameter (drag across a circle, or Option-click three points on its edge)."),
            L("Find Scale on Page reads a scale note printed on the drawing, such as “SCALE 1:100” or 1/4\" = 1'-0\", and offers to use it. Store Scale in This Page (or All Pages) writes the scale into the file so other PDF apps measure with it too."),
            L("Viewports are areas of a page with their own scale, such as a detail drawn at a larger scale. A measurement uses the viewport its centre is in. Add one in the panel from the selected rectangle (or the whole page), with a separate up-and-down scale if the drawing is stretched. Maps made for geographic PDF readers show latitude and longitude while you draw, and distances and areas on the ground."),
            L("Select a measurement in the panel to give it a label, a subject, a depth or height (for volumes and wall areas), a slope (pitch, degrees or grade), a rise or drop, other units, or to mark it as a space such as a room; measurements inside a space are listed with its name."),
            L("Takeoff actions: Multiply makes copies a real distance apart; Offset draws a parallel shape outside or inside; Cut Out takes other selected shapes out of an area as holes; Sketch to Scale draws a rectangle of a width and height you type."),
            L("Own columns add your fields to the list: text, numbers, choices, ticks, dates, or formulas such as [Area] * [Price]. Save a measurement’s settings as a measuring tool, grouped in sets, to use again. Insert Legend puts the totals on the page; Export CSV saves the list for a spreadsheet."),
        ]),
        (L("AI on this Mac"), [
            L("Tools > AI > AI Assistant (⌃⌘A) answers questions about the open document with links to the pages it used, summarises it, finds dates, people, tasks, figures and contacts, and makes a quiz."),
            L("Type a request such as “rotate pages 2–4”, “go to page 10” or “convert to Word” and the assistant runs the command. Changes to the document ask first; turn changes off in Settings > AI."),
            L("Select text, then use Explain Selection or Rewrite Selection (proofread, shorter, clearer, formal, friendly). Translate… (⌃⌘T) translates the document, a page or the selection, and can open the translation as a new PDF."),
            L("Highlight Key Sentences marks the most important sentences; Suggest Bookmarks makes bookmarks from the headings; Redact by Description marks text such as names or phone numbers for redaction; Split by Meaning finds where each part (an invoice, a chapter) starts."),
            L("Everything runs on this Mac with Apple’s on-device model and Translation: nothing is sent to a server, and chats are forgotten when the window closes. It needs macOS 26 and Apple Intelligence turned on; without them the AI commands are hidden."),
            L("Scanned pages are read with on-device text recognition first (not saved into the file). Save your own prompts in Settings > AI to run them on any document."),
        ]),
        (L("Privacy"), [
            L("Documents never leave your Mac. {app} has no account and collects no data. The only network request it makes on its own is the update check, which you can turn off in Settings. Language data for text recognition is downloaded only when you ask for a language that needs it."),
        ]),
    ] }
    /// The menu command each topic points to (its title in the menu bar), for the AI help bot's "Open" button.
    static let tools: [String: String] = [
        L("Working with pages"): L("Page Grid"), L("Comments and markup"): L("Show Comment List"), L("Forms"): L("Prepare Form"),
        L("Signatures"): L("Sign with Certificate…"), L("Scans, text recognition and file size"): L("Make Searchable (OCR)…"),
        L("Redaction and hidden information"): L("Search and Redact…"), L("Comparing documents"): L("Compare Documents…"),
        L("Working on many files"): L("Batch Actions…"), L("AI on this Mac"): L("AI Assistant"), L("Measuring and takeoff"): L("Measurements"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("{app} Help")).font(.largeTitle.bold())
                ForEach(Array(Self.sections.enumerated()), id: \.offset) { n, sec in
                    if sec.title == L("Privacy") { AcknowledgementsSection() }
                    section(sec.title, sec.lines)
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(minWidth: 480, idealWidth: 640, minHeight: 360, idealHeight: 640)
    }

    func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title2.bold())
            ForEach(lines, id: \.self) { Text("• " + $0).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
        }
    }
}

/// Open-source libraries linked into the app, with their licences (read from the app's Licenses folder, or from
/// Vendor/ when run from a build folder).
struct Acknowledgements {
    struct Entry: Hashable { var line: String; var licence: String }

    static var folder: URL? {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("Licenses"), FileManager.default.fileExists(atPath: u.path) { return u }
        let dev = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Vendor")
        return FileManager.default.fileExists(atPath: dev.appendingPathComponent("CTesseract.versions.txt").path) ? dev : nil
    }

    /// One entry per library: "Name version (licence) — web address" and the licence text.
    static func entries(in folder: URL? = folder) -> [Entry] {
        guard let folder else { return [] }
        let versions = (try? String(contentsOf: folder.appendingPathComponent("versions.txt"), encoding: .utf8))
            ?? (try? String(contentsOf: folder.appendingPathComponent("CTesseract.versions.txt"), encoding: .utf8)) ?? ""
        return versions.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.map { line in
            let name = line.split(separator: " ").first.map { $0.lowercased() } ?? ""
            let text = (try? String(contentsOf: folder.appendingPathComponent("LICENSE-\(name).txt"), encoding: .utf8)) ?? ""
            return Entry(line: line, licence: text)
        }
    }
}

struct AcknowledgementsSection: View {
    let entries = Acknowledgements.entries()
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Acknowledgements")).font(.title2.bold())
            Text("• " + L("{app} is built on Apple’s own frameworks. Text recognition and black-and-white compression use these open-source libraries, under their licences:"))
                .fixedSize(horizontal: false, vertical: true)
            if entries.isEmpty {
                Text("• " + L("This build includes no other libraries.")).foregroundStyle(.secondary)
            }
            ForEach(entries, id: \.self) { e in
                DisclosureGroup(e.line) {
                    ScrollView { Text(e.licence).font(.system(size: 10, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 180)
                }
            }
        }
    }
}
