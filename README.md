# Arcie Rails

A mountable Rails UI for [Arcie](https://github.com/tdegrunt/arcie) CSV imports and exports.

Users can:

- upload CSV files, or start from an empty template or the current data
- edit the CSV in a spreadsheet-like sheet ([Mensa's](https://github.com/entdec/mensa)): edit cells, paste from Excel, undo, add and remove rows, add, rename and remove columns. Rows and cells that failed are highlighted with their validation errors
- run a **test import**: the full import inside a transaction that is always rolled back, so it reports every problem without changing data
- run the import, and retry only the failed rows in a new import
- see recent imports
- export each table as CSV, in the background: exports are kept and listed at `/exports`

## Installation

Arcie Rails needs [Mensa](https://github.com/entdec/mensa) 0.14.1 or later (it is a dependency, set up as Mensa's `rails g mensa:install` says: its importmap entry and a Tailwind build that includes its classes). It works with PostgreSQL, MySQL, MariaDB and SQLite, see [Databases](#databases).

```ruby
gem "arcie-rails"
```

```sh
bin/rails generate arcie:install
bin/rails db:migrate
```

The generator copies the `arcie_imports` and `arcie_exports` migrations, adds `config/initializers/arcie.rb` and mounts the engine at `/arcie`. Imports keep their files with Active Storage, so the app needs it set up (`bin/rails active_storage:install`).

Exports are records too (`arcie_exports`), written in the background by `Arcie::ExportJob` and kept with Active Storage, listed at `/exports`. An app that installed Arcie before them runs `bin/rails arcie:install:migrations` and `bin/rails db:migrate`.

## Making models importable

```ruby
class Product < ApplicationRecord
  arcie_importable deny: [:id, /_at\z/], unique_by: [[:number]]
end

class Order < ApplicationRecord
  has_many :contacts

  # Deny the nested account_* columns, but allow the account_id foreign key
  arcie_importable deny: [:id, /_at\z/, "account_*", :contact_country_code],
    allow: [:account_id],
    scope: -> { where(archived: false) },
    label: "Sales orders"
end
```

| Option | |
| --- | --- |
| `deny` | Column patterns that are not imported. Defaults to none, or to every column when only `allow` is given |
| `allow` | Column patterns that are imported, even when denied. Applied after `deny` |
| `scope` | Relation to import into and export from, evaluated on the model |
| `label` | Name shown in the UI, defaults to the plural human model name |
| `after_import` | Called after an import (not a test import) that imported rows, with the ids of the records it inserted and updated: `->(inserted:, updated:) { … }` |
| `columns` | Per column: the CSV `header`, a value converter (`convert`) and a lookup made once per import (`lookup`), see Arcie's README |
| `unique_by`, `nested_unique_by`, `extra_attributes_store` | Passed to `Arcie::Importer` |

Patterns are symbols or strings matching a CSV column exactly, strings with a `*` wildcard (`"contact_*"`), or regexps. Nested association columns use their CSV names (`contact_city`). An allowed column is always imported, so a column cannot be denied out of an allowed wildcard: `allow: ["contact_*"], deny: [:contact_country_code]` still imports `contact_country_code`. Leave it out of the allow pattern instead, with a regexp (`allow: [/\Acontact_(?!country_code\z)/]`) or by listing the columns. Columns that are not importable are ignored on import, struck through in the editor, and left out of templates and exports.

A file with another system's headers and values imports as it is:

```ruby
class Member < ApplicationRecord
  arcie_importable allow: [:code, :name, :gender],
    columns: {
      code: {header: "Code"},
      gender: {header: "Sex", convert: ->(value) { {"M" => "male", "F" => "female"}[value] }}
    },
    after_import: ->(inserted:, updated:) { WelcomeMailJob.perform_later(inserted) }
end
```

The editor, templates and exports use the columns' headers. Arcie upserts the rows, after the model's `after_initialize` and `before_validation` callbacks and its validations, without its other callbacks (`after_save`, `after_commit`, a state machine's transitions): what should follow, as sending mails or scheduling, goes in `after_import`, for all records at once. It runs in the import's job, after the import's transaction is committed.

A model can have more than one importer: a name as the first argument declares another one, as for another system's export of the same records. Each has its own options, and its own entry in the UI, labelled with its name ("Contacts (Crm)") unless it has a `label`:

```ruby
class Contact < ApplicationRecord
  arcie_importable allow: [:code, :first_name, :last_name], unique_by: [[:code]]
  arcie_importable :crm, allow: [:code, :first_name, :last_name], unique_by: [[:code]],
    columns: {code: {header: "Code"}, first_name: {header: "Given name"}, last_name: {header: "Family name"}}
end
```

`Contact.arcie_importer` returns the default importer, an `Arcie::Importer`, to use from code, and `Contact.arcie_importer(:crm)` the named one. `Contact.arcie_importable_definition(:crm)` returns its declaration (`label`, `key`, `after_import`), and `Arcie::Rails.importables` all of them by key: `contact`, and `contact-crm` for a named one.

## Importing into a record

An importer can import into one record, its target, as a list's subscribers or an account's locations. `target_scope` is the relation the targets are found in, and `scope` is given the target:

```ruby
class Location < ApplicationRecord
  belongs_to :account

  arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations },
    after_import: ->(inserted:, updated:, target:) { target.touch }
end
```

Open an import for a record with a signed GlobalID, purpose `"arcie"`, as `new_import_path(resource: "location-account", target: account.to_sgid(for: "arcie").to_s)` (in the engine's routes, `arcie.new_import_path` from the host). The page shows that importer only, into that record. The import keeps the target (`import.target`), and builds its importer, for every test, run, sheet and export of it, with `definition.importer(target: target)`. In code, `Location.arcie_importer(:account, target: account)` builds it.

The target is found within `target_scope`, so a link can't import into a record the scope leaves out (another account's list), and a missing, unsigned, tampered, expired or other class's target is a 404. Scope it to what the user may import into, for instance `-> { Current.account.lists }`. `after_import` is given `target:` when it takes `target:` or `**options`.

The target check guards opening an import for a target, and an import is found again only while its target is in the `target_scope` (a missing target is a 404, and a run of an import whose target was deleted fails with a message). It doesn't separate the imports themselves: those are kept apart per account or owner only when `Arcie::Rails.current_owner` is set, so set it in a multi-tenant app (see below).

An importer with a target is left out of the upload page's choice and of the exports, which can't build it without a target.

## Access control

The engine controllers inherit from `Arcie::Rails.parent_controller`, set it to a controller that only lets administrators in:

```ruby
# config/initializers/arcie.rb
Arcie::Rails.parent_controller = "Admin::BaseController"
```

Or protect the mount with a routing constraint.

## Users

Imports remember the user who created them. Arcie takes the user from `Current.user`, like mensa does, and stores it in `arcie_imports.user_id`. The migration gives that column the type of `users.id` (uuid or bigint). Change how the user is found, or turn tracking off:

```ruby
Arcie::Rails.current_user = -> { current_admin } # evaluated in the controller
Arcie::Rails.user_class = "Admin"                # or nil, to not track users
```

The user's name comes from `name`, `first_name` and `last_name`, or `email`.

## Accounts

In an app with accounts, imports belong to the current one: Arcie creates them for what `current_owner` returns (stored as the polymorphic `owner`), and shows and finds only its imports. The importers' scopes take the account too:

```ruby
Arcie::Rails.current_owner = -> { Current.account }

class Contact < ApplicationRecord
  arcie_importable scope: -> { Current.account.contacts }, allow: [:code, :first_name, :last_name]
end
```

Imports and exports run in jobs, `Arcie::ImportJob` and `Arcie::ExportJob`, so an importer's scope (as `Current.account.contacts` above) is evaluated in the job too. They inherit from `Arcie::Rails.parent_job`, `ActiveJob::Base` by default: set it to the app's own job class when that brings what the scopes and models need into the job, as `Current` attributes saved when the job was enqueued: without it `Current.account` is nil in the job, for exports as well as imports.

```ruby
Arcie::Rails.parent_job = "ApplicationJob"
```

## Mensa

Mensa draws the editor's sheet and the table of recent imports (`Arcie::ImportsTable`), with sorting, filtering, search, views and exports.

The arcie layout adds Mensa's stylesheets and scripts to its head. By default that's your Tailwind build and Mensa's importmap entry, change it when your app names them differently:

```ruby
Arcie::Rails.mensa_head = -> { stylesheet_link_tag("application") + javascript_importmap_tags("mensa") }
```

Make sure your Tailwind build includes Mensa's classes, see Mensa's `rails g mensa:install`. The sheet takes its colours from the Tailwind theme (`primary-*`, gray), as Mensa's tables do.

Mensa serves the table's rows, filters and exports where your app mounted it, so `Arcie::Rails.parent_controller` doesn't cover them. The table answers `readable?` from `Arcie::Rails.tables_readable` (default: anyone), for your app to ask before Mensa serves it:

```ruby
Arcie::Rails.tables_readable = -> { Current.user&.admin? }
```

## The editor

An import's page shows its CSV as Mensa's sheet. The sheet fetches its rows as JSON lines (`/imports/:id.json`, `application/x-ndjson`, written as they're read, so the server never holds the file) and shows them as they arrive: the first 100 rows are in view within a fraction of a second, then the rest follow ("Loading rows… 120,000 of 400,000"), and it draws only the rows in view, so a file of 400,000 rows can be edited at once and has loaded in a few seconds.

- Arrows, Home and End move; Enter, F2 or typing edits a cell (Enter saves and goes down, Tab right, Escape cancels); Delete clears the selection; Cmd/Ctrl+C, X and V copy and paste tab-separated text, from and to Excel, Numbers or Google Sheets, adding rows and columns as needed; Cmd/Ctrl+Z undoes, Shift+Cmd/Ctrl+Z redoes. Typing in the empty row below the last adds a row. The menu of a row or column (right click, Shift+F10) deletes and inserts them, and renames, moves and deletes columns, see Mensa's README ("Sheets") for all of it.
- A column's menu has "Filter...": check the values to show, with a search over them. "Rows with errors" above the sheet shows only the rows that failed; "Clear filters" shows every row again. Filters are a view, they aren't saved.
- Columns that aren't imported are struck through, also while they're renamed.
- After a test import or import, the first column, Result, is frozen and read-only: "Inserted", "Updated" or what was wrong with the row. Failed rows are tinted red, and their cells that have an error are marked, with the message on hover.
- **Save** sends only what changed (rows edited, removed and added where they were inserted, columns renamed, added and removed), **Save & test** saves and tests the import. Saving clears the results, because row numbers may have changed. A failed save keeps the changes in the sheet, with what was wrong. "Unsaved changes" shows while there are any; leaving the page, or submitting another form on it, asks first.
- If the file changed since the page was opened (another tab saved it), saving answers 409 "This import changed since you opened it, reload it", and nothing is saved. While the import runs it answers 409 "This import is still running". Both are checked again with the import locked as the save is written, so two saves at once, or a run started meanwhile, don't overwrite each other. Reload the page to continue from the file as it is.
- The sheet can be edited, and saved, while the rows are still loading: a save sends the changes made so far, and the rows that haven't arrived yet are left as they are. Filters and the "Rows with errors" filter wait for the last row. Before the first rows are in, or when none could be loaded, saving sends nothing and says so. When loading breaks off partway, the sheet says the rows couldn't be loaded under the rows that came: those can still be edited and saved (the rows that didn't arrive are left as they are), while filters stay off; reload the page to get them all.
- What was typed in a cell, or changed, while a save was on its way isn't in it: once saved, the page asks to reload, and staying keeps those changes on the page to copy, with saving off until it reloads.

## How imports run

Test imports and imports run in the background with Active Job (`Arcie::ImportJob`, on `Arcie::Rails.queue`), so configure a queue adapter. A file of at most `Arcie::Rails.inline_test_rows` rows (1,000 by default) is tested right away instead, when it's uploaded with `test=1`, saved with Save & test, or tested from its page, so its results show at once. `Arcie::Rails.after_run` is called with the import when a run in the background is done, as to notify its user. The import page shows the progress while one runs. An import runs once at a time, and can't be edited meanwhile.

"Edit current data" (on the upload page) and "Edit as import" (on `/exports/new`) make the import at once, with no file yet: an `Arcie::ExportJob` writes it in the background while the import's page shows the export's progress, and the sheet opens when it's done. Meanwhile the import's status is `exporting`, and it can only be deleted; if the export fails it's `export_failed`, with the error, and can only be deleted. Hosts that query `Arcie::Rails.imports` see both statuses (and an import without a file while they last). `Arcie::Rails.on_progress` and `after_run` are only called for test imports and imports, not for the export of an import's data.

A running test import or import can be stopped from its page. Its job notices at the next batch of rows and rolls back, so nothing is imported, and the import is a draft again. When a running import makes no progress for `Arcie::Rails.stalled_after` seconds (300 by default), as when its worker was stopped or no worker picks up the job, the page says so, so it can be stopped and run again. A stopped job that runs anyway later, as when the queue retries it, does nothing.

With turbo-rails (Mensa's table needs it too), the page follows the import with Turbo Streams: the job broadcasts the progress at most twice a second, and refreshes the page when it's done. That needs Action Cable, with an adapter that reaches the job's process from the web process (Redis, Solid Cable or PostgreSQL; `async` only works when jobs run in the web process). Either way, the page checks every 2 seconds whether the import is done (`<arcie-progress>`), and shows it again once it is. Set `Arcie::Rails.turbo_streams = false` to leave Turbo Streams out.

The real import runs in a transaction: rows that fail validation are skipped and reported, any other error (a header mismatch, a database constraint) rolls back the whole import. Editing and saving the table clears the previous results, because row numbers may have changed; use **Save & test** to get fresh results right away.

An import's file is its `file` attachment, converted to UTF-8 (from Windows-1252 when it isn't) and without a byte order mark as it's uploaded, a line at a time. A run downloads it to a temp file before it starts, and reads it from there, rather than from storage while the rows are imported. The CSV is read one row at a time, and each row's result (the record's id, or its validation errors) is written to `arcie_row_results` in batches of 1,000, so memory use doesn't grow with the file. Results and progress are written through a second connection pool (`Arcie::ResultsRecord`), so they are committed while the import's transaction is open. Each running import uses two database connections (one on SQLite, see [Databases](#databases)).

## Databases

Arcie Rails works with PostgreSQL, MySQL, MariaDB and SQLite, as [Arcie](https://github.com/tdegrunt/arcie#databases) and [Mensa](https://github.com/entdec/mensa#databases) do; its tests run on PostgreSQL 18, MySQL 8.4, MariaDB 11.4 and SQLite (`rake test:all`, see [Development](#development)). Add your database's gem (`pg`, `trilogy` or `mysql2`, `sqlite3`) to your app, Arcie Rails doesn't bring one.

The migrations give the tables the app's primary key type (`config.generators`' `primary_key_type`, bigint by default) and `user_id` the type of `users.id`. Mensa's fuzzy search needs PostgreSQL (`pg_trgm`), elsewhere it searches as its basic search does.

|  | PostgreSQL | MySQL, MariaDB | SQLite |
|---|---|---|---|
| Uploading, editing, test imports and imports, exports | yes | yes | yes |
| Progress of a running import on its page | as it goes | as it goes | once it's done |
| Stopping a running import | at its next batch of rows | at its next batch of rows | no: it says the import is still running; a stalled one can be stopped |
| Connections of a running import | two | two | one |

SQLite has one writer at a time, and an import writes its rows in one transaction, so while it runs every other write waits for it. The results of its rows can't be written through a connection of their own meanwhile (`Arcie::ResultsRecord` shares the app's connection there): they're kept in a temp file and written once the import's transaction is over, so its page shows the progress when the run is done, and a request to stop it can't write until then (it answers that the import is still running). Mind SQLite's `timeout` in `database.yml`: other requests that write wait that long for a running import before they fail.

## Files

An import's page downloads the file (`/imports/:id.csv`) and, after a run, its results (`/imports/:id.csv?results=1`): the file with a Result column, "Inserted", "Updated" or what was wrong with the row. Both are Active Storage attachments (`file` and `results`), downloaded from storage; the results are written when a run is done, reading the file and the rows' results a batch at a time.

A file of at most `Arcie::Rails.editable_rows` rows (500,000 by default) can be edited in the table. The sheet is read and written a row at a time on the server, and saving sends only what changed (the columns, and the rows edited, removed and added), so a large file takes little memory there (`rake bench:editor`: the first 100 rows are written after 0.05 s and all 400,000 after 2 s, 3.5 s with each row's result, taking about 35 MB more than the process had; saving a few changes takes no more). The browser holds the whole file as the sheet's rows and draws only the rows in view, so a file this large makes the tab heavy (measure it with your data before raising the limit). A larger one shows its outcome and files only: its failed rows are corrected in a new import of them (Retry failed rows), which is small enough to edit. An importer's sample, a header with its columns, is `/imports/new.csv?resource=<key>`, and its upload page lists its earlier imports.

## In the host app's pages

The pages can be the host app's own, as an import started from a model's index page in a dialog:

- `Arcie::Rails.layout = "application"` renders them in the app's layout. A request for a Turbo frame gets Turbo's frame layout, so a link with `data-turbo-frame` opens a page in that frame.
- The app's own views, in `app/views/arcie/imports/` (`new`, `show`, `_progress`), take the place of the engine's. The engine's routes are its own in them (`imports_path`), the app's are `main_app`'s.
- `render "arcie/imports/editor", import: @import, height: "55vh"` is the editor: a form of its own with the sheet, **Save**, **Save & test** and "Unsaved changes". The view has no controls to add (the 0.1 ones, `data-arcie-add-row` and the like, are gone). After saving, the page shows the import again in its Turbo frame, or the window.
- The form is sent by a script the app imports once, in its `application.js`: `import "arcie"`. With importmap-rails the engine pins it; with a bundler (esbuild), resolve `arcie` to `app/javascript/arcie/application.js` in the gem (`bundle show arcie-rails`). Without it the form isn't sent. Mensa's own import map entry must be on the page too (`javascript_importmap_tags("mensa")`).
- Don't let the layout preload the module from a `Link` header: Rails' `javascript_include_tag` sends `modulepreload` for a module script, and Firefox then ignores the page's import map, so `import "arcie"` and the sheet fail to load. Pass `preload_links_header: false` where the layout includes it: `javascript_include_tag "application", type: "module", preload_links_header: false` (the engine's own layout does this for `arcie/application`), or set `config.action_view.preload_links_header = false`.
- The sheet's colours come from the app's Tailwind build. The editor's stylesheet is `arcie/editor.css`: `stylesheet_link_tag "arcie/editor"`, or with tailwindcss-rails `@import "../builds/tailwind/arcie";` in the app's stylesheet. It strikes through the columns that aren't imported and gives the toolbar (`arcie-toolbar`, `arcie-button` and `primary`, `arcie-dirty`) plain styles, of one class each: the app's own styles for those classes, loaded after it, take their place.
- `render "arcie/imports/running", import: @import` shows the import again once its run is done.
- `@import.editable?` tells whether the import is small enough for the editor (`Arcie::Rails.editable_rows`), `@import.results.attached?` whether there are results to download.
- An importer's `label` can be a lambda, as to translate it: `label: -> { I18n.t("imports.members") }`.

## Upgrading from 0.1

0.2 replaces the editor (Tabulator) with Mensa's sheet. See the CHANGELOG. In short:

- Mensa 0.14.1 is required; the plain table without Mensa is gone (`Arcie::Rails.mensa` is no more). 0.2 needed PostgreSQL, 0.3 works with MySQL, MariaDB and SQLite too, see [Databases](#databases).
- The editor partial renders its own form and buttons. Remove the app's own controls for it (`data-arcie-add-row`, `-add-column`, `-only-errors`, `-save`, `-save-test`, `-dirty`, `data-arcie-scope`), and its `--arcie-*` colour overrides for the table: the sheet takes the Tailwind theme's.
- `import "arcie"` is still needed, and a layout that loads `arcie/application` as a module itself needs `preload_links_header: false`.
- Saving takes Mensa's changes document (`import[sheet]`) and a `checksum`, not the JSON of 0.1. Code posting to `PATCH /imports/:id` itself needs to change; `GET /imports/:id.json` answers JSON lines: `{"total": N}`, then lines of `{"rows": [[id, ...]], "errors": {...}}` (`errors` left out when a line has none).

## Development

Each checkout gets its own devcontainer (app, postgres:18, mysql:8.4, mariadb:11.4, redis and selenium) through `bin/de`, see [de](https://github.com/tdegrunt/de#readme):

```sh
bin/de up                      # start this checkout's environment
bin/de code                    # or open it in VS Code inside the devcontainer
bin/de exec bundle exec rake test   # run a command in it from the host
```

Then, in the container (or with `bin/de exec` in front):

```sh
bundle exec rake test          # on PostgreSQL, the demo app's database
bundle exec rake test:all      # on PostgreSQL, MySQL, MariaDB and SQLite, and say which fail
bundle exec rake test:mysql    # on one of them: test:postgresql, test:mysql, test:mariadb, test:sqlite
bundle exec rake dummy         # http://app.<environment>.orb.local:4000/arcie, builds Tailwind first
bundle exec rake dummy:tailwind:watch  # rebuild Tailwind when views change
bundle exec rake dummy:reset   # drop the development database, it is recreated and seeded on the next start
bundle exec rake bench         # import 400,000 bin locations (test/fixtures/files/bin_locations_400k.csv.gz), with time and memory
bundle exec rake bench:editor  # open them in the editor and save a few changes, with time and memory
```

The tests run on the database of `DATABASE_URL`, PostgreSQL (`test/dummy/config/database.yml`) without it. `rake test:<database>` sets it from the environment's `POSTGRESQL_URL`, `MYSQL_URL` and `MARIADB_URL` (see `.devcontainer/docker-compose.yml`), to `sqlite3:tmp/arcie_test.sqlite3` for SQLite: a file, not memory, as the results connection must see the same database. The test database is made, its schema (`test/dummy/db/schema.rb`) loaded and the engines' migrations run when the tests start, see `test/dummy/config/environment.rb`. Its tables have uuid ids on PostgreSQL, as Mensa's have there, and bigint ids elsewhere. The browser tests (`test/system`) run on each database too. The demo app (`rake dummy`) runs on PostgreSQL.

From the host, `.devcontainer/dummy.sh` (re)starts the demo app in the container in the background, logging to `test/dummy/log/server.log`.

`overmind start` runs both from the `Procfile`, the server with `ARCIE_EDITABLE_ROWS=500000` so the editor takes the 400,000 bin locations.

The demo app's current user is its first user, like mensa's demo app. `test/dummy/samples` has CSV files to try.
