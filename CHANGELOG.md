# Changelog

## 0.2.0 (2 Jan 2027)

- Redaction looks: areas can be blurred or pixelated (normal or strong) instead of filled, and a new Whiteout tool
  covers content with the colour of the paper around it. The content underneath is still removed for good.
- Batch Compare (Tools › Compare): compare folders or lists of documents, matched by name (with patterns), list order,
  page labels or the text in an area of the page; fix the pairs by hand; marked copies, a consolidated report,
  side-by-side reports and overlays per pair; a summary as PDF (with links) or CSV; setups saved to a file; also
  `--compare` on the command line.
- OCR Workspace (Tools): for hard scans. Layout analysis into text, table, picture, barcode and ignore areas; draw
  and edit areas; reading order by clicking; per-area direction, light-on-dark and languages; correct the text with a
  word finder that magnifies its line; warnings per page; area templates and language groups, shared as a setup file;
  projects; save a searchable PDF or text, or put the text back into the document. Make Searchable can start the
  review of doubtful words on its own.
- Print to this app: File › Print Assistant adds a "Send to" entry to every print dialog's PDF menu. Printed
  documents wait in the assistant (rename, reorder, join, open, save) or are saved automatically with a name made
  from fields, a choice for existing files (number, replace, add at the end or start), an automation run before
  saving, a command after saving, and optional control codes in the printed text.
- Editing page text right on the page, with spelling checked as you type; the text dialog adds outline, underline,
  strikethrough, spacing, width, raise, indents, space after paragraphs, lists, justification, hyphenation and a
  wrap width for new text; Copy Style, Apply Style and a default style for new text.
- Shortcuts and Siri actions (15 actions, 4 Siri phrases). macOS runs them only for apps signed by a registered
  developer, which this free app isn't yet: Help shows the Run Shell Script route with the command line.

Fixed after a test on a real Mac:

- Dialogs shown as sheets (Redaction Properties, Insert Blank Pages, Apply Redactions and others) no longer open
  empty on macOS 27.
- Links in a PDF to other PDF files open them (at the page they name).
- Search no longer hangs after a change that rewrites the document, such as putting recognised text in it.
- The File menu has one Open Recent menu instead of two.
- A redaction mark drawn around one line no longer removes letters from the lines next to it; Whiteout is pure white
  next to text.
- Printing to the app works from every print dialog (it failed with "Error running print workflow"), records the
  app it came from and keeps the document's name.
- The on-page text box matches the page's letter size and line spacing at any zoom and hides the text under it.

## 0.1.0 (31 Dec 2026)

The first public version.

Measuring and takeoff (fifteenth milestone):

- New measuring tools: Volume (area × depth), Count (numbered marks in series such as A1, A2), Angle (three clicks),
  Radius and Diameter (drag a circle, or Option-click three points on its edge).
- Comment › Measure › Measurements (⌃⌘M): every measurement with its value, its space, its other figures and its
  ground distance on maps; totals per subject; the measuring tools, count series and default depth.
- Per measurement: label, subject, depth or height (volume and wall area), slope in pitch, degrees or grade, rise or
  drop, length, area and volume units, caption and segment lengths, and "this shape is a space" (rooms, floors) so
  measurements inside it are listed with its name.
- Takeoff actions: Multiply (copies a real distance apart), Offset (parallel shape out or in), Cut Out (holes), Sketch
  to Scale (rectangle from width and height), Insert Legend (totals on the page), Export CSV.
- Own columns: text, number, choice, tick, date and formula (such as [Area] * [Price]). Save a measurement's settings
  as a measuring tool, grouped in sets.
- Find Scale on Page reads a scale note on the drawing ("SCALE 1:100", 1/4" = 1'-0", "1 cm = 2 m") and offers it;
  Store Scale in This Page or All Pages writes it into the file for other PDF apps.
- Viewports: areas of a page with their own scale (and a separate up-and-down scale), read from the file and added in
  the panel; a measurement uses the one its centre is in. Map PDFs show latitude and longitude while drawing.
- The readout while drawing shows ΔX, ΔY and the angle of a distance, and the scale or viewport in use.
- Fixes from trying it on a real Mac: the page no longer jumps away after each measurement or edit (and the page
  badge stays quiet); a tool picked in the panel draws with the first click on the page; angles and radius/diameter
  circles show their value on the page; count rows read 1 with their series; picking a measurement on the page
  selects its row and shows its properties (only the ones that apply to it); panels come back where they were left;
  the sidebar buttons no longer sit under the window buttons; Settings opens wide enough for all its tab names; the
  start window no longer opens over a document the app was started with.

AI on the Mac (fourteenth milestone), using Apple's on-device model and Translation; nothing is uploaded:

- Tools › AI › AI Assistant (⌃⌘A): ask about the document and get answers with links to the pages used; summaries
  (brief, key points, detailed, simple, outline); find dates, people, tasks, figures, contacts, risks and keywords;
  summarise the comments; a quiz with hidden answers and a score; your own saved prompts; Copy, Export and Clear the
  chat. Scanned pages are read with on-device text recognition first.
- Type requests such as “rotate pages 2–4”, “go to page 10”, “convert to Word” or “add a password”: the assistant runs
  the command, asks before changing the document, and can be kept from changing documents in Settings › AI.
- Selected text: Explain, Rewrite (proofread, shorter, clearer, formal, friendly), Summarise and Translate, from the
  menu or by right-clicking.
- Translate… (⌃⌘T): the whole document, a page, the selection or the comments, with the language detected; open the
  translation as a new PDF or put translated comments back.
- Highlight Key Sentences, Suggest Bookmarks, Redact by Description (marks for review) and Split by Meaning.
- Help › Ask Help with AI answers how-to questions from the app's Help and opens the command it describes.
- Finder › Services › Summarise with AI and Translate with AI.
- Settings › AI. The AI commands are hidden on Macs that can't run Apple's model, and greyed with the reason when
  Apple Intelligence is turned off.

Batch and automation (thirteenth milestone):

- Tools › Batch Actions (⌥⇧⌘B): add files, folders (with subfolders) or the open documents, then steps: Reduce File
  Size, Make Searchable, Rotate, Delete or Keep Pages, Reverse, Add Watermark, Add Page Numbers, Remove Marks,
  Document Properties, Remove Hidden Information, Flatten or Remove Comments, Convert to PDF/A, Protect, Remove
  Protection, Split, Export, Repair and Pause with a Message. Steps can be turned off; other kinds of files are made
  into PDFs first.
- Output: next to each original, a chosen folder, a subfolder or over the originals (asked first); name patterns
  with counters, dates, titles and page counts; when a name is taken: keep both, replace, skip or ask; a dated folder
  per run; originals kept, moved or put in the Trash. The run refuses to start on missing files or folders and on
  settings that would save over the originals by accident.
- Running: protected files ask for their password once (documents unlocked in the app don't ask again), damaged
  files are repaired and tried again, signed files and portfolios are skipped with the reason, the others go on (or
  stop at the first failure); Stop, Resume, Retry Failed, Show Results; a report per file, Save Log (text or CSV) or
  a log saved with every run; a notification when the app is in the background.
- Automations: save, edit, duplicate, rename, delete; six suggested ones; settings asked when they run; export and
  import as a file (folders and passwords left out, unknown steps counted).
- Tools › Watch Folders: every file that arrives in a folder is processed with an automation once it stops
  changing; Output, Originals and Failed folders, a log, a notification; missing folders announced at launch.
- From outside: Finder's Services menu (Add to Batch Actions, Combine into One PDF), command links that open a tool
  or fill a list (never running anything by themselves), and `--batch` on the command line with steps or a saved
  automation (`--batch-help` lists them).

Editing page content (twelfth milestone):

- Tools › Edit Content › Edit Page Content (⇧⌘E): select text, pictures and shapes on the page (click, ⇧-click,
  drag round several, filter by kind), move, resize, nudge, rotate, flip, arrange, align, distribute, lock, delete,
  and set colours, line width and opacity in Content Properties. Erase Objects deletes with a click.
- Text: double-click a paragraph to change its text and look, ⌥-double-click to change one line; an empty text
  deletes it. Add Text to Page writes real page content in a font of this Mac. A notice says when a font had to be
  replaced. Find and Replace in Page Text with match case, whole words, accents and regular expressions.
- Pictures: Add Image to Page (fitted and kept inside the page), Replace Image, Save Image. Duplicate to Pages,
  Move to Layer and New Document from Selection (“_Selection.pdf”).
- Protected, signed and XFA files say why they can’t be edited; a file with form fields asks whether you mean the
  fields.
- Edit Bookmarks: add, nest, reorder, rename, style, set targets, and bulk tools (add text with macros, every Nth
  page, change case, sort, merge duplicates, find and replace, set zoom, remove actions, validate, generate from
  text styles or a contents page, import and export as text or a web page, convert to named destinations).
- Links (create, edit, look, links from URLs, phrases, page numbers and bookmark titles, remove web links, CSV),
  Named Destinations, Layers (add, properties, delete, flatten, import a PDF as a layer) and Attachments (add,
  describe, save, open safely, paste from the clipboard). Create Portfolio and Flatten Portfolio.
- Fixed: whole-document changes no longer drop named destinations.

Comparing documents (eleventh milestone):

- Tools › Compare Documents and File › Compare With: pick the old and new versions from open documents, recent files
  or a file (Word, pictures and other kinds are made into a PDF first), with a page range per side, Swap, recent
  comparisons, and the last files and options remembered. A file saved several times offers its earlier versions,
  and a signature's menu compares the signed version with the current one.
- Text and content: words added, removed and replaced, punctuation and one-letter differences (each can be turned
  off), capitals, look-alike characters (curly quotes, dashes, ligatures) counted as the same unless asked,
  headers and footers left out on request, formatting changes, pictures added, removed or moved, comments, form
  values, whole pages added or removed, and page sizes, properties, bookmarks and fonts. Unrelated files say so.
- What pages look like: pages compared pixel by pixel with presets for printed and scanned documents or your own
  values; changed areas marked. Scanned pages can be recognised before comparing.
- Results: side by side, one above the other, one at a time or laid over each other with a slider or in colour,
  scrolling together; pages without a counterpart are dimmed. The differences list counts, filters (remembered),
  searches, dismisses and copies, with First / Previous / Next / Last; a summary with word counts.
- Save copies with the differences marked as comments (one note per changed page), a side-by-side report with a
  summary page and legend, or an overlay of the pages. Saved results are recognised if compared again.

Redaction and hidden information (tenth milestone):

- Tools › Redact: Mark Text and Mark Area for Redaction (a click marks a whole picture or a word), Mark Pages, Next
  and Previous mark, Redaction Properties. Marks are standard Redact comments: they can be moved, resized, listed
  and undone, and marks made in other apps are read too.
- Apply Redactions removes what is under the marks for good: characters (the rest of the line keeps its place),
  the covered parts of pictures and their masks, drawings cut along the mark, and content inside forms. Every
  changed page is checked afterwards; a page that can't be cleaned object by object becomes a picture and is named
  in the report. The whole file is rewritten, so no earlier version stays inside.
- Overlay text with colour, size, alignment and repeat, and the US FOIA and Privacy Act code sets on each mark's
  menu; Repeat Mark Across Pages; Apply This Mark; instant mode.
- A bar says when marks aren't applied yet; saving with unapplied marks offers Apply & Save; after applying, Save
  makes a copy with "_Redacted" added.
- Search and Redact: words and phrases (lists loaded and saved as text), match case, whole words, regular
  expressions, pattern sets for the US, UK, Canada, Germany, France and Japan, and names of people, organisations and
  places found by meaning on this Mac; results with context to check before marking or redacting.
- Remove Hidden Information examines the document first and lists what it holds: metadata, attachments, scripts and
  actions, links, comments, form fields, bookmarks, hidden text, hidden layers, content outside the visible page,
  thumbnails, other apps' private data and tags.
- A dark box or highlight that only covers content warns that it hides nothing and offers to redact instead.

Converting and standards (ninth milestone):

- File › Export To: Word, Excel, PowerPoint, plain text, RTF, HTML, Markdown, XML, CSV tables, EPUB, page pictures
  (PNG, JPEG, TIFF, HEIC and more) and the pictures inside the document, for all or chosen pages. Headings, lists and
  tables are found and rebuilt; everything runs on this Mac. Scanned pages are counted, with a hint to make them
  searchable first. Files that forbid copying ask for their permissions password.
- File › New PDF from Files: documents, pictures, text, web pages, e-mails, Markdown, CSV, EPUB, SVG and ZIP archives
  become PDFs, one each, combined with a bookmark per file, or appended to the front document. Office, Pages, Numbers,
  Keynote and OpenDocument files go through the app installed for them (Microsoft Office, iWork or LibreOffice); if
  macOS's Automation permission is missing, the app offers System Settings, Try Again or Skip.
- The create window has layout choices for pictures (paper or picture size, several per page, fit and alignment,
  labels, a bookmark each), text (paragraphs, fixed-width font, columns with a line, margins) and CSV tables.
- File › New Blank Document (paper or custom size, orientation, pages) and New PDF from Clipboard.
- Tools › Standards: check and convert to PDF/A-1 to 4 (all levels), PDF/X-1a, X-3 and X-4 and PDF/UA-1, with
  Automatic choosing what fits. Conversion embeds fonts, adds colour profiles, removes what the standard forbids and
  turns only the pages that can't comply into pictures; the result is checked again and a shortfall is never kept
  without asking. Reports save as text, web page or XML. Remove Standard Claims and PDF Version.
- Tools › Print Production: convert colours to grey or CMYK, fix thin lines, printer marks (trim, bleed,
  registration, colour bars, page information), embed fonts, turn pages into pictures, recolour pages, make it look
  scanned, and combine PDFs as layers. Tools › Structure Browser and Recreate by Redrawing.
- The Tools window opens the watermark, page number, picture, Office and PDF/A tools.

Watermarks, headers and page numbers (eighth milestone):

- Pages › Page Marks: watermarks (text, picture, a page of another PDF, QR code or grid; anchored with offsets, tiled,
  turned, behind or in front, mirrored on facing pages, a hand-stamped look, on screen only or when printing only),
  headers and footers with six boxes and fields such as {page}, {pages}, {date:format}, {file} and {title}, page
  numbers in five styles, Bates numbers (prefix, suffix, digits, step, a series that runs on), backgrounds and line
  numbers. Every dialog has a live preview, page ranges with odd and even pages, saved settings and ready-made ones.
- Apply to Files marks other PDFs with the same settings, in the background with Stop. A Bates series runs on from
  file to file, every file is checked first (none is numbered if one can't be read), copies can be named by their
  numbers, and a list of each file's first and last number is saved.
- Edit or Remove Page Marks lists every mark with its pages, edits ours from the settings stored in the file, removes
  marks other apps made (tagged marks and watermark annotations), and Refresh redraws numbers after pages change.
- Marks are real text, tagged as page furniture (Header, Footer, Page number, Bates, Watermark, Background) and kept
  in a layer per kind, so other apps can find, hide or remove them too.
- Merge can print each file's name on its pages.
- Files whose permissions don't allow changes ask for the permissions password; changing a signed document first says
  that its signatures will stop being valid.

Text recognition and compression (seventh milestone):

- Make Searchable: scanned pages get an invisible text layer read by the Mac's own text recognition or by Tesseract
  (about 100 languages, downloaded once when needed); skip or redo pages that have text; remove specks and shadows,
  straighten and turn pages upright, for the reading only or on the pages; a time limit per page and a choice to
  skip a page that can't be read; the text can also be saved as a text file next to the document.
- Review Recognised Text: doubtful words and words not in the spelling dictionary, with the word's picture and
  suggestions. Read Text in Area copies the text of any spot in a scan or picture. Scanned documents offer Make
  Searchable in a bar.
- Reduce File Size: Small, Balanced, High quality and Lossless, or aim for a size; custom settings for pictures,
  black-and-white encoders (JBIG2, CCITT Group 4), font subsetting and what to remove; progress with Stop; Audit Space
  Usage; an optional reduce on save for large files.
- Optimize Scanned Pages: clean-up, straightening and optional text, then scans as black and white or layered
  (sharp text over a small background).
- Enhance Camera Pictures: finds the paper's edges (or drag the corners), squares the page, whitens the background,
  reduces noise and sharpens.
- Insert from Scanner and New from Scanner (scan page after page), and Import from iPhone or iPad (Take Photo, Scan
  Documents, Add Sketch).

Signatures (sixth milestone):

- Hand signatures, initials and company stamps: draw, type in a handwriting font, or use a picture (its white
  background made clear); a library to rename, delete, export and import them, or a one-time signature that isn't
  kept; placed with a click or a drag, moved and resized like a comment.
- Digital IDs: use ID files (.p12/.pfx), identities in your keychain, or create a self-signed ID; a Digital IDs window
  with expiry warnings; trusted certificates; export your certificate to give to others.
- Sign and certify with a certificate: into an empty field, a box you drag, or invisibly; reason, location and
  contact; signing profiles; a list of content that could change what the document shows before you sign;
  appearance with your hand signature as the picture; PKCS#7 or CAdES; timestamps from a timestamp server
  (asked before first contact); document timestamps; long-term validation data (OCSP and CRL answers) for IDs from a
  certificate authority.
- Checking: signatures are checked on open, with an info bar (problems first) and a Signatures pane; details show the
  certificate chain, the timestamp, revocation and every change made since each signature, judged against what the
  signer allowed; View Signed Version; Clear Signature and Clear All Signatures.

More for the first four milestones:

- Reading: View › Text View (the whole text, reflowed to the window, with font size, dark paper and Save as Text),
  Reading Ruler, Dimmer, Crosshair; Edit › Copy Snapshot Area as Text; pattern search (phone, e-mail, web, dates,
  card numbers, US SSN, UK NINO, IBAN); searches that ignore accents and character width; read aloud to an audio file.
- Windows and files: each file reopens at its own page, zoom and layout; Open Next/Previous File in Folder; a file to
  open at every start; Cascade, Tile and Close All Documents; Float on Top; a Dock menu with recent files; single-key
  tools.
- Safety: Protected View for files from the internet, PDF/A files read-only until Enable Editing, a FIPS mode that
  offers only approved encryption, a password-strength meter, a warning before changes that break signatures, a
  warning when protection would block screen readers, attachments that can run programs only saved (never opened),
  and a clear message naming other companies' protection (FileOpen, Vitrium, Microsoft RMS and others).
- Pages: lined, squared, dotted and music paper for blank pages; rotate and delete buttons on page-grid thumbnails;
  page labels from bookmarks; renaming one page's label; split by typed page ranges; page labels from file names
  when merging; a warning before splitting a signed file.
- Comments: Group and Ungroup, Copy to Pages, Replace Colour; printing with or without comments (or stamps only);
  comment CSV exports are safe to open in a spreadsheet.
- Properties: a PDF/UA claim; custom property names may not reuse the standard ones.

Forms (fifth milestone):

- Fill in forms in the window: text, check boxes, radio buttons, dropdowns and lists, with Tab, Space, Return and
  arrow keys; a form bar with N of T filled and the required fields left; Highlight Fields; Clear Form and Reset
  Selected Fields; Auto-Complete; a calendar button on date fields; pictures in image fields.
- Formats, validation and calculations (number, percentage, date, time, ZIP, phone, masks; ranges; sum, product,
  average, minimum, maximum, formulas) and form scripts, run in a restricted engine with no access to files, the
  network or other apps. A JavaScript console (⌥⌘J).
- Prepare Form (⌥⌘E): add text, check box, radio, dropdown, list, button, signature, date, image and barcode fields;
  move with snapping guides, resize, align, distribute, copy, paste, linked copies, multiple copies, duplicate on
  pages; tab order; the field inspector for every property and action; defaults per field type, Inherit Properties,
  Select Fields by kind, tooltips from names, calculation order, Remove Read-Only Flags.
- Flat and scanned forms: Fill & Sign (text, comb text, ticks, crosses, dots, lines, boxes, dates, predefined text),
  Recognize Fields while filling, Detect Form Fields to make real fields, the Designer Assistant, and Migrate
  Typewritten Text into fields.
- Form data: import and export FDF, XFDF, XML, CSV, text, HTML, XDP and Excel; opening an FDF or XFDF fills the form
  it names; e-mail data; submit buttons (after you agree) with the server's reply; formula-looking spreadsheet cells
  are made safe.
- Tools › Forms: fill one form from every row of a table, and collect the data of many forms into one table.
- Page Templates, Print Form Fields Only, Flatten Form Fields (flatten, keep or remove), and merge choices for forms
  (rename clashing fields, merge same-named ones, flatten, or drop them).
- Static XFA forms are filled through their ordinary fields; dynamic XFA forms are explained.

Comments and markup (fourth milestone):

- Comment tools in the toolbar and a new Comment menu: highlight, underline, squiggly underline, strikethrough, area and
  freehand highlight, insert and replace text, text correction; notes, typewriter, text boxes, callouts; rectangles,
  ovals, lines, arrows, polygons, polylines, clouds, stars, triangles, hearts; pen, sketch (rough strokes become clean
  shapes) and eraser; stamps, attached files and sound; distance, perimeter and area.
- Select, move, resize, rotate, nudge, align, distribute, arrange, lock, cut, copy, paste, duplicate; add and delete
  points; convert lines and shapes to measurements and back.
- Properties panel (⌃⌘I) for the selection or the tool's defaults: colours, opacity, line style, endings, blend mode,
  font, flags, identity. Copy and apply styles, favourites, saved comment styles, colour presets (⌥⇧⌘1…5).
- Comments pane (⌥⌘L): grouped by page, type, author, date, colour, subject or status; filters, search, replies,
  review status with history, check marks; filtered-out comments are hidden on the page too.
- Stamps: standard business, dynamic, sign-here; custom stamps from pictures, PDF pages, the clipboard, comments or
  text with tokens (%name%, %date%, %counter%…), with favourites and counters.
- Measuring at a set or calibrated scale, labels, export to CSV, and an adding machine with a tape.
- Grid, rulers, guides, snapping, thin-line view, Exclusive Mode, Mark All Search Results.
- Summarize Comments as a PDF (page beside its comments, numbered) or as text, HTML or Markdown; export and import XFDF
  and FDF; export CSV; flatten comments; delete all comments; new document from commented pages.
- Comments are appended to the file (original bytes kept). A file that doesn't allow commenting asks for its
  permissions password first.

Saving, security and properties (third milestone):

- Document Properties (⌘I): file details, title, author, subject, keywords, dates, trapped, custom properties, how
  the document opens (layout, pane, zoom, first page, window, print and reading options), scripts and document
  actions, XMP metadata, fonts, the current page's boxes, a full report, word count and space usage.
- Property changes are appended to the file when saved, so pages and signatures stay exactly as they were.
- Protect with Password: password to open, permissions (printing, changes, copying, accessibility) with a
  permissions password, 40-bit RC4 to 256-bit AES, everything / all but metadata / only attachments, presets.
  Change and remove protection only with the permissions password.
- Permissions are respected: printing and changes ask for the permissions password; a bar above the document says
  what is restricted, and also when it is signed, claims PDF/A, has forms or scripts, or was repaired.
- Damaged files are repaired when they open; certificate-protected files say why they can't open.
- Tools › Protect or Unlock Files and Tools › Metadata of Many Files (table, export, rename to titles).
- File › Save and Revert; recovery copies of changed documents at a set interval; passwords typed in a session are
  tried on the next protected file (never stored).

Page tools (second milestone):

- Page grid: select, drag to move, delete, copy and paste pages between documents, drop PDFs or pictures to insert.
- Pages menu: rotate, flip, insert blank pages, files, pictures or the clipboard, duplicate, replace, extract, move,
  swap, reverse, reorganise (two-sided scans, booklet order, bookmark order, custom), crop (to an area, by margins or
  to the content), page size, margins, normalise, split pages into parts, page labels, contents page from bookmarks,
  overlay and underlay, remove blank pages, find duplicate pages, select pages by number or content.
- Merge tool (bookmarks per file, contents page, blank pages after odd files, same width, alternate pages, insert
  repeatedly, list files, presets), Split tool (every N pages, after pages, equal parts, size, bookmarks, blank
  pages, divider sheets, text), pages per sheet, booklets, posters and one tall page.
- Our own PDF reader and writer: page changes keep bookmarks, links, labels, attached files, form fields and the
  file's password; every change can be undone.

The first milestone: a PDF viewer with the app's shell.

- Open PDFs from Finder, the start window, a web address or a saved session; tabs or windows; protected PDFs open
  only with their password.
- Page layouts (single, continuous, two-up, cover, right to left, horizontal), zoom modes, view rotation, split
  window, loupe, Pan and Zoom window, page boxes, automatic scrolling, page colour themes for reading.
- Sidebar with thumbnails, outline, your own bookmarks, search results, named destinations, attached files and
  article threads.
- Find with match case and whole words, and search across all open PDFs or a whole folder.
- Select, hand, zoom and snapshot tools; copy text with options; copy or save a page or an area as a picture; look
  up the selection on the web.
- Read aloud, slideshows with transitions, printing and sharing.
- Start window with recent files, favourites, history and every tool; ⌘K command search; settings with export,
  import and reset; update checks.
