# Emacs browsing and file history: keep it in promnesia, or elsewhere?

Date: 2026-09-12

Question: I run promnesia with `Source(browser)` (HPI `my.browser` over browserexport) and `Source(auto.index, ".../docs/notes")`. Should Emacs URL visits (eww, elfeed, browse-url) and Emacs file open/save history also go into promnesia? What are the alternatives, and what fits best?

Verified against: promnesia 1.5.20251011, browserexport 0.4.4, HPI 0.7.20250911 (the installed versions), Emacs 31.1 (emacs-plus, the running instance), elfeed at commit 48dc501 (2026-09-09).

## Recommendation

1. **Recommended: log from Emacs into a small sqlite file with the built-in `sqlite-*` functions, then feed only the URL rows to promnesia.** One table `visits(ts, kind, target, title, source)`. Hook points exist for every event you care about (see section 2). Feed URLs to promnesia either by dumping them as a browserexport JSONL file into `my.browser.export.export_path` (zero promnesia code, but they appear as `src=browser`), or with a 20-line promnesia source that reads the sqlite directly (own `src` name, a locator back into Emacs). Keep file open/save rows Emacs-side and query them with `sqlite-select` for the org-clock use case. Trade-off: you write about 60 lines of elisp and maintain a schema.
2. **eww-history-ext plus a promnesia source reading its db.** Off-the-shelf persistence for eww and elfeed only (url, title, visit time). Trade-off: Rust dynamic module with a macOS quarantine dance, 12 stars, last push 2025-11, no browse-url or file coverage, so you still write the file logger yourself.
3. **ActivityWatch (activity-watch-mode + aw-watcher-web).** Best if the real goal is "what was I doing between 14:00 and 15:30" across apps. Trade-off: separate server and UI, heartbeats not visits, Emacs watcher reports file/project/major-mode but not eww URLs, and nothing flows into promnesia.
4. **Memacs.** Gives an org datetree you can grep or put in the agenda. Trade-off: Python batch tool, the Firefox module records one entry per URL (last visit), no Emacs-side capture, and it does not know about eww at all.

Do not push file:// visits into promnesia. Promnesia only surfaces visits for the URL in the current browser tab, its locator clicks need `open-in-editor` (Linux-only tested), and bare file visits have no context, which the README itself calls "boring" visits.

## 1. Promnesia data model and extension points

**Visit.** `Visit(NamedTuple)`: `url: Url`, `dt: datetime`, `locator: Loc`, `context: Context | None = None`, `duration: Second | None = None`, `debug: str | None = None`. `Loc(NamedTuple)` is `title: str`, `href: str | None`, with `Loc.make(title, href)` and `Loc.file(path, line=None, relative_to=None)`. A source is any callable returning `Results = Iterable[Visit | Exception]`; `Source(ff, *args, name=..., **kwargs)` wraps it. What lands in the db is `DbVisit(norm_url, orig_url, dt, locator, src, context, duration)`. Source: [src/promnesia/common.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/common.py).

**Sqlite schema.** Table `visits` with columns `norm_url, orig_url, dt (ISO string), locator_title, locator_href, src, context, duration (int)`. Source: [src/promnesia/database/common.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/database/common.py). Db lives at `default_output_dir()/promnesia.sqlite`.

**Server.** FastAPI on port 13131. Endpoints: `/visits` (body `url`), `/search` (`url`, substring), `/search_around` (`timestamp`), `/visited` (`urls[]`, used to mark links on a page), `/status`. `/visits` runs `canonify(url)` and returns exact `norm_url` matches plus "child" visits where `context IS NOT NULL AND norm_url LIKE url%`. `/search_around` returns visits between 3 hours before and 2 minutes after the timestamp. Source: [src/promnesia/server.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/server.py).

**Non-http URLs.** `cannon.canonify` prepends `http://` if there is no scheme and has no special casing for `file://` or custom schemes. I ran it against the installed version:

```
file:///Users/srijan/docs/notes/a.org          -> '/Users/srijan/docs/notes/a.org'
file:///Users/srijan/docs/notes/a.org#heading  -> '/Users/srijan/docs/notes/a.org'
org-protocol://x                               -> 'x'
emacs://file/Users/x/a.org                     -> 'file/Users/x/a.org'
```

So file URLs index without error, but the scheme is stripped and the extension would only query them when the browser tab itself is on that `file://` URL. Source: [src/promnesia/cannon.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/cannon.py) plus the test above. The plaintext regex used by `auto`/`shellcmd` accepts `(https?|ftp|file)://` only ([sources/plaintext.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/plaintext.py)).

**Locator and "open in editor".** README: "Clicking on the locator will open your text editor via MIME integration", via the `editor://` scheme from [open-in-editor](https://github.com/karlicoss/open-in-editor). open-in-editor supports `editor:///path/to/file:123` and `--editor emacs` (emacsclient), but says "The script was tested on Linux only! I'd be happy if someone contributes adjustments for OSX." The sidebar just sets `link.href = loc.href`; special handling for `editor://` is commented out ([extension/src/display.ts](https://github.com/karlicoss/promnesia/blob/master/extension/src/display.ts)). TROUBLESHOOTING.org: if editor links do nothing, "You probably need to install open-in-editor." Sources: [README.org](https://github.com/karlicoss/promnesia/blob/master/README.org), [doc/TROUBLESHOOTING.org](https://github.com/karlicoss/promnesia/blob/master/doc/TROUBLESHOOTING.org).

**Custom sources.** SOURCES.org: "Adding your own data sources is very easy! ... use existing simple modules as a reference, for example: pocket, 25 lines of code; fbmessenger, 30 lines of code. After that, you can simply import your custom source in config.py." Source: [doc/SOURCES.org](https://github.com/karlicoss/promnesia/blob/master/doc/SOURCES.org).

**Built-in sources relevant here.**
- `browser`: converts each browserexport visit to `Visit(url=v.url, dt=v.dt, locator=Loc(title=title or url, href=url), duration=...)`, no context ([sources/browser.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/browser.py)).
- `shellcmd`: runs a command, parses `file:lineno:rest` lines, `dt` is the file mtime or `now()`. Not a timeline tool ([sources/shellcmd.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/shellcmd.py)).
- `auto`: dispatches org, markdown, html, json, csv, plaintext by type; JSON is walked for URL strings; locator is `Loc.file(path)` without line numbers ([sources/auto.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/auto.py)).
- `org`: URLs from heading, properties, body; `dt` from an inactive timestamp in the heading or a `CREATED` property, else file mtime; locator is file plus line; context is heading plus body ([sources/org.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/org.py)).

**CLI.** `promnesia index [--sources NAME] [--overwrite] [--dry]`, `promnesia serve`, `promnesia doctor {config,database,server}`, `promnesia config {check,create}` ([src/promnesia/__main__.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/__main__.py)).

**Emacs client.** None. GitHub repository search for "promnesia emacs" returns 0 results, and a web search finds nothing named promnesia.el. The only Emacs touchpoints are the `org` source and `editor://` locators.

**HPI `my.browser` and browserexport.** `my.browser.all.history()` merges `my.browser.export` and `my.browser.active_browser`; `export.py` is `export_path: Paths` plus `read_and_merge(inputs())` ([HPI src/my/browser/export.py](https://github.com/karlicoss/HPI/blob/master/src/my/browser/export.py)). browserexport's `read_visits()` picks the parser by extension: `.json` and `.jsonl` map to `Visit.from_dict`, everything else tries `Browser.detect()` ([browserexport/parse.py](https://github.com/purarue/browserexport/blob/master/browserexport/parse.py)). `Visit` is `url, dt, metadata`, with `Metadata(title, description, preview_image, duration)`; serialised `dt` is epoch seconds, `from_dict` does `datetime.fromtimestamp(..., UTC)` ([browserexport/model.py](https://github.com/purarue/browserexport/blob/master/browserexport/model.py)). README: "merged files like history.json can also be used as inputs files themselves, this reads those by mapping the JSON onto the Visit schema directly", and custom browsers can be added via the `Browser` protocol ([README](https://github.com/purarue/browserexport/blob/master/README.md)). Supported browsers: Firefox family (incl. Android), Chromium family (Chrome, Brave, Vivaldi, Opera, Arc, Edge), Safari, Palemoon, qutebrowser. There is no Emacs or eww input. Consequence: a JSONL of `{"url":..., "dt": <epoch>, "metadata": {"title": ...}}` rows dropped into `export_path` is ingested with no code changes. The HPI comment says "sqlite files" but the code does not check.

## 2. What Emacs records today

All line numbers are from the Emacs 31.1 lisp directory (`/opt/homebrew/Cellar/emacs-plus@31/31.1/share/emacs/31.1/lisp/`) and the elfeed checkout under `var/elpaca/sources/elfeed/`.

**eww.** `eww-history` is a buffer-local list of `eww-data` plists (`net/eww.el:363`, made local at `:1463`), capped by `eww-history-limit` (default 50, `:165`). `eww-save-history` (`:2693`) pushes `eww-data`, whose keys are `:url :title :point :text :dom :source :peer :readable`; there is no timestamp. Cross-session persistence exists only through desktop.el: `eww-desktop-misc-data` (`:2966`) saves `:url :title :point` per history entry (`eww-desktop-data-save`, `:2938`), and `eww-restore-desktop` (`:144`, default nil) controls reload. `eww-bookmarks` do carry a `:time` (`:2496`), history does not. Hook: `eww-after-render-hook` (`:226`). NEWS for 30.1 changed history navigation (`eww-before-browse-history-function`, `eww-readable-adds-to-history`); NEWS for 31.1 has no eww history entries. Conclusion: no persistent, timestamped eww history in stock Emacs 30/31.

**elfeed.** `elfeed-entry` is `id title link date content content-type enclosures tags feed-id meta` (`elfeed-db.el:140`); `date` is the feed's publish date. Reading an entry only removes the `unread` tag; nothing records when you read it. Arbitrary per-entry metadata can be stored with `(setf (elfeed-meta entry :key) value)` and is persisted with the db (`elfeed-db.el:40, :478`). Logging points: `elfeed-show-entry` (`elfeed-show.el:262`), `elfeed-show-update-hook` (`:98`), `elfeed-search-update-hook` (`elfeed-search.el:56`, fires on list refresh, not per entry). `elfeed-search-browse-url` (`:1182`) and `elfeed-show-visit` (`elfeed-show.el:308`) untag `unread` and call `elfeed-browse-url`, which ends in `browse-url`, so a `browse-url` advice sees them too.

**recentf.** `recentf-list` is "List of recently opened files" (`recentf.el:56`), a plain list of strings, no timestamps; `recentf-max-saved-items` defaults to 25 (`:76`, yours is 300).

**browse-url.** `browse-url` (`net/browse-url.el:888`) applies `browse-url-transform-alist`, then picks `(or (browse-url-select-handler url) browse-url-browser-function)`. There is no hook, so `(advice-add 'browse-url :before ...)` is the single point that sees every URL, whatever handler wins. Your `browse-url-browser-function` is `sj-browse-url` and `browse-url-handlers` is empty, so the advice or `sj-browse-url` itself can log.

**sqlite in Emacs.** The running Emacs reports `(sqlite-available-p)` t with `sqlite-open`, `sqlite-execute`, `sqlite-select`, `sqlite-execute-batch` (NEWS.30), `with-sqlite-transaction` and `sqlite-mode-open-file` (NEWS.29) all present. Manual: [Database (elisp)](https://www.gnu.org/software/emacs/manual/html_node/elisp/Database.html).

**Existing packages.**
- [eww-history-ext](https://github.com/localfirstapp/eww-history-ext) (moved from 1History org; last push 2025-11-03, 12 stars): Rust dynamic module. `eww-history-ext.el:40` default db `eww-history.db` in `user-emacs-directory`; `:140` `add-hook 'eww-after-render-hook`; `:143` `advice-add 'elfeed-search-show-entry :around` when `eww-history-ext-elfeed-integration`; `:98` `eww-history-ext-save-history (url title)`; `:104` `query-by-range (start end)`. Schema (`src/db.rs:61-73`): `eww_history_urls(url, title, visit_count)` and `eww_history_visits(url_id, visit_time integer, UNIQUE(url_id, visit_time))`. README notes the macOS `xattr -d com.apple.quarantine` step.
- [dogears](https://github.com/alphapapa/dogears.el) (last push 2024-06-15): remembers places via idle timer and hooks, bookmark records; README says the list "is empty when Emacs starts", so no persistence.
- [browser-hist.el](https://github.com/agzam/browser-hist.el) (last push 2026-04-25): reverse direction, reads Chrome/Brave/Firefox/Safari sqlite into Emacs completion with built-in sqlite (copies the db first); `browser-hist-search`, Embark actions. [consult-omni](https://github.com/armindarvish/consult-omni) (last push 2026-06-25) has `consult-omni-browser-history` which `(require 'browser-hist)`, plus an `elfeed` source. No eww source.

## 3. Alternatives

- **1History** ([localfirstapp/1History](https://github.com/localfirstapp/1History), last push 2026-04-26, 550 stars): merges Chrome/Firefox/Safari into `~/onehistory.db`, web UI on port 9960 (`onehistory backup`, `onehistory serve`). `backup -f` takes browser sqlite files only; no eww, eww-history-ext, or generic import is documented despite the shared author.
- **browserexport standalone** (last push 2026-08-09): `browserexport save`/`merge --json`; same data model as above, so it is the cheapest "Emacs URLs as just another browser" path if you emit its JSONL.
- **Memacs** ([novoid/Memacs](https://github.com/novoid/Memacs), version 2026.05.25, Python >= 3.9): generates org files per source; modules include `memacs_firefox.py`, `memacs_chrome.py`, `memacs_filenametimestamps.py`. The Firefox module queries `moz_places` (`url, title, visit_count, last_visit_date`), so it yields one entry per URL at its last visit, not a visit log. karlicoss describes Memacs as "a personal timeline/information search system" you "query actively", versus promnesia's passive sidebar ([beepb00p.xyz/promnesia.html](https://beepb00p.xyz/promnesia.html)).
- **ActivityWatch**: aw-watcher-web supports Chrome, Edge, Firefox and records active tab "title, URL, audible and incognito state" ([watchers docs](https://docs.activitywatch.net/en/latest/watchers.html)); activity-watch-mode ([pauldub](https://github.com/pauldub/activity-watch-mode), last push 2026-03-18) posts heartbeats with `language` (major-mode), `project`, `file` (`buffer-file-name`) to bucket `aw-watcher-emacs_<host>` at `localhost:5600` (`activity-watch-mode.el:231-259`) and can inject an org-clock property. eww buffers have no file, so URLs are not captured from Emacs.
- **Memex, Historious, screen recall (screenpipe, Rewind, openrecall)**: Memex and Historious are browser-only annotation/history services; screen-recall tools capture everything by OCR at a large privacy and disk cost. None ingest Emacs events natively. Not investigated further.
- **DIY Emacs sqlite log**: hooks from section 2 writing `(ts, kind, target, title, source)` via `sqlite-execute`; Emacs can then answer "what did I touch between X and Y" with one `sqlite-select`, and promnesia can read the same file with a custom source.

## 4. Fit analysis

**(a) eww, elfeed, browse-url visits into promnesia: natural fit.** These are real URL visits with a timestamp, exactly `Visit(url, dt, locator, context)`. A custom source can set `locator=Loc.make("eww", href=url)` or an `org-protocol://` / `elfeed` locator, and `context` to the elfeed feed title or the eww page title so they are not "boring". Simplest path is the browserexport JSONL drop, which needs no promnesia code but loses the source distinction (`src=browser`).

**(b) File open/save timeline into promnesia: misfit.** Promnesia is queried per browser tab URL; a `file:///...` visit only surfaces if the tab is on that file URL, and `canonify` collapses it to a bare path. The locator for a file is `editor://`, which on macOS has no tested handler. Visits with no context are filtered to the "boring" bucket. `/search_around` does give a 3h-back window around a timestamp, but it is driven from the browser extension, not from Emacs, so it does not help an org-clock correction made in Emacs. Nothing breaks if you index them, but nothing useful appears either.

**(c) The blog's real need** (reconstruct what I worked on when, for org-clock) is an Emacs-side query over a timestamped file log. That is option 1's sqlite table plus a command that lists rows between two times, or ActivityWatch if you also want window-level time across apps. The blog's `*Messages*` approach loses data on restart; the sqlite table does not.

## 5. Your current promnesia state (checked live, 2026-09-12)

- Db: `~/Library/Application Support/promnesia/promnesia.sqlite` (85 MB). Visits per source: browser 176863, notes 313, error 1. Browser visits span 2024-11-13 to 2026-09-13.
- 608 visits already have `file:` as `orig_url` (from the browser source), so file URLs index without error today, as section 1 predicts.
- The `notes` source is noisy: of 313 visits, 279 are http, 20 are org version strings like `6.6.2.1` indexed as URLs, 13 other, 1 file. Locators are `editor:///...:1` (line 1, no line numbers). Worth checking that org files under `notes` are being handled by the `org` source rather than plaintext, or excluding version-like tokens.
- In `config.org`, `browse-url-browser-function` is `sj-browse-url` with `sj-browse-url-default-handler` set to `eww-browse-url` and `sj-browse-url-handlers` dispatching reddit, HN, mastodon and Jira to in-Emacs viewers. Every URL opened from Emacs (elfeed, org links, mastodon, eww itself) passes through that one function, so it is the natural single logging point instead of advising `browse-url`.
- Running Emacs: 31.1, `sqlite-open` available, elfeed loaded, `recentf-max-saved-items` 300 with 95 entries, `eww-history-limit` 50.

## What I could not verify

- Whether HPI `my.browser.export` will accept `.jsonl` in `export_path` in practice (code path says yes via browserexport `read_visits`; not executed end to end).
- open-in-editor behaviour on macOS (author states Linux-only testing; no macOS report found).
- eww-history-ext `visit_time` unit (a comment in `db.rs:22` divides by 1000, suggesting milliseconds; not confirmed by running it).
- 1History's internal schema and whether its `backup -f` would read an eww-history-ext db (undocumented; not attempted).
- The exact aw-watcher-web event schema beyond the docs sentence quoted.
- The consult-omni README does not list which browsers its history source supports; it defers to browser-hist.el.

## Sources

- promnesia: [README.org](https://github.com/karlicoss/promnesia/blob/master/README.org), [doc/SOURCES.org](https://github.com/karlicoss/promnesia/blob/master/doc/SOURCES.org), [doc/config.py](https://github.com/karlicoss/promnesia/blob/master/doc/config.py), [doc/TROUBLESHOOTING.org](https://github.com/karlicoss/promnesia/blob/master/doc/TROUBLESHOOTING.org), [common.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/common.py), [cannon.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/cannon.py), [server.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/server.py), [database/common.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/database/common.py), [sources/browser.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/browser.py), [sources/shellcmd.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/shellcmd.py), [sources/plaintext.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/plaintext.py), [sources/auto.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/auto.py), [sources/org.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/sources/org.py), [__main__.py](https://github.com/karlicoss/promnesia/blob/master/src/promnesia/__main__.py), [extension/src/display.ts](https://github.com/karlicoss/promnesia/blob/master/extension/src/display.ts), [beepb00p.xyz/promnesia.html](https://beepb00p.xyz/promnesia.html)
- [open-in-editor README](https://github.com/karlicoss/open-in-editor)
- HPI: [my/browser/all.py](https://github.com/karlicoss/HPI/blob/master/src/my/browser/all.py), [my/browser/export.py](https://github.com/karlicoss/HPI/blob/master/src/my/browser/export.py)
- browserexport: [README](https://github.com/purarue/browserexport/blob/master/README.md), [parse.py](https://github.com/purarue/browserexport/blob/master/browserexport/parse.py), [model.py](https://github.com/purarue/browserexport/blob/master/browserexport/model.py)
- Emacs 31.1 sources: `lisp/net/eww.el`, `lisp/recentf.el`, `lisp/net/browse-url.el`, `etc/NEWS`, `etc/NEWS.30`, `etc/NEWS.29`; [elisp manual, Database](https://www.gnu.org/software/emacs/manual/html_node/elisp/Database.html)
- elfeed (commit 48dc501): `elfeed-db.el`, `elfeed-show.el`, `elfeed-search.el`
- [eww-history-ext](https://github.com/localfirstapp/eww-history-ext) (README.org, eww-history-ext.el, src/db.rs), [1History](https://github.com/localfirstapp/1History), [Memacs](https://github.com/novoid/Memacs) (README.org, memacs/firefox.py, bin/), [browser-hist.el](https://github.com/agzam/browser-hist.el), [consult-omni](https://github.com/armindarvish/consult-omni) (sources/consult-omni-browser-history.el), [dogears.el](https://github.com/alphapapa/dogears.el), [ActivityWatch watchers](https://docs.activitywatch.net/en/latest/watchers.html), [activity-watch-mode](https://github.com/pauldub/activity-watch-mode)
- Blog: [Modeling browser history in Emacs](https://ray-on-emacs.blogspot.com/2026/07/modeling-browser-history-in-emacs.html)
- Repo activity dates from the GitHub REST API (`pushed_at`), fetched 2026-09-12.
