# Changelog

## 0.3.0

An import can go into one record, its target. Arcie Rails works with MySQL, MariaDB and SQLite again, next to PostgreSQL.

### Added

- MySQL, MariaDB and SQLite, as Arcie and Mensa support them; the tests run on PostgreSQL 18, MySQL 8.4, MariaDB 11.4 and SQLite (`rake test:all`, or `rake test:postgresql`, `test:mysql`, `test:mariadb`, `test:sqlite` for one, with the databases in the devcontainer), the browser tests too. A row that stopped an import with a database error is recorded without a conflict target on MySQL and MariaDB, which have none, and a row's errors are read as JSON from MariaDB's text column. On SQLite, which has one writer at a time, an import's results share the app's connection and are written once its transaction is over: its page shows the progress when the run is done, and a running import can't be stopped (stopping it says it is still running, rather than failing). See README's "Databases".

- Importers with a target: `arcie_importable :account, target_scope: -> { Account.all }, scope: ->(account) { account.locations }`. `target_scope` is where the targets are found, and the importer's `scope` is given the target. An import has a `target` (`arcie_imports.target_type` and `target_id`, polymorphic and optional: hosts run `rake arcie:install:migrations` and migrate), `Arcie::Rails::Definition#importer(target:)` and `Model.arcie_importer(name, target:)` build the importer in its scope, and `after_import` is given `target:` when it takes `target:` or `**options`.
- An import is opened for a target at `new_import_path(resource: "location-account", target: record.to_sgid(for: "arcie").to_s)`: a signed GlobalID, found within the importer's `target_scope`. A target that is missing, unsigned, tampered with, expired, of another class or outside the scope is a 404. An import with a target is found (shown, changed, run) only while its target is in the importer's `target_scope`, else 404, and one whose target was deleted fails with "The record this import goes into no longer exists" rather than raising. The page shows that importer's columns only, and the earlier imports into that target.

### Fixed

- The results connection of a running import no longer updates an import it can't see, as one in a transaction still open: MySQL and MariaDB waited for that transaction's lock, PostgreSQL updated nothing.
- A host's own error in `target_scope` (a `NoMethodError`) is no longer taken for a missing target: only a class that isn't there is a 404.

### Changed

- The upload and export pages leave out importers with a target, which can't be built without one, and an export of one is refused. `Arcie::Rails.importable(key)` still finds them.

## 0.2.0

The editor is Mensa's sheet, in place of Tabulator.

### Added

- Exports in the background: an export is a record (`Arcie::Export`) whose CSV a job (`Arcie::ExportJob`) writes while the page shows its progress. They are listed at `/exports`, started at `/exports/new`, and each can be downloaded, edited as an import or deleted. Hosts run `rake arcie:install:migrations` and migrate. Imports and exports run in jobs, so an importer's scope (e.g. `Current.account.…`) is evaluated in `ExportJob` too: hosts need `parent_job` to restore `Current` there.

### Changed

- "Edit current data" and "Edit as import" make the import at once, and a job (`Arcie::ExportJob`) writes its file while its page shows the progress, so a large table no longer holds up the request. The import is `exporting` meanwhile, or `export_failed` with its error, and has no file; `on_progress` and `after_run` are only called for test imports and imports. Hosts that replace the engine's `show` or `_progress` views now see imports in `exporting` and `export_failed`, and can use `exporting?` and `export_failed?`.
- `GET /exports/:resource` is gone: an export is made at `/exports/new` (`POST /exports`) and downloaded as `/exports/:id.csv`.
- The editor is [Mensa's](https://github.com/entdec/mensa) sheet in a form of the engine's: spreadsheet keys, paste from Excel, undo, column filters, and a "Rows with errors" filter. The sheet fetches its rows as JSON lines (`GET /imports/:id.json`, `application/x-ndjson`: the total, then the first 100 rows, then 1,000 to a line, each with its rows' errors) and shows them as they arrive, so it can be edited, and saved, while the rest load; filters wait for the last row and saves only its changes (`PATCH /imports/:id` with `import[sheet]`, Mensa's changes document, and the file's `checksum`).
- A file that changed since the page was opened is not saved over: the answer is 409 ("This import changed since you opened it, reload it"; "This import is still running" while it runs), checked again with the import locked as the save is written, so two saves at once don't overwrite each other. Rows added are written where they were inserted.
- After a run, the Result column is frozen and read-only, and failed rows are tinted red. Columns that aren't imported are struck through.
- Changes made while saving (also a cell still being typed in when the save is done), a failed save, saving before the rows have loaded, and leaving the page or submitting another form with unsaved changes are handled by the page's script (`import "arcie"`).
- The rows are asked for as the page's columns are (`GET /imports/:id.json?result=1` with the Result column, `result=0` without), so a run started or finished since the page was shown doesn't shift them.
- `arcie/editor.css` (`stylesheet_link_tag "arcie/editor"`, or `@import "../builds/tailwind/arcie";` with tailwindcss-rails) strikes through the columns that aren't imported and gives the editor's toolbar plain styles, which the app's own styles for its classes replace.
- `rake bench:editor` measures the sheet's JSON lines (time to the first rows and to the last) and a changes document.

### Removed

- Tabulator and its vendored files, `<arcie-editor>`, and the `--arcie-*` colour properties and data attributes the host's controls used for it.
- SQLite support, and the plain table without Mensa (`Arcie::Rails.mensa`).

### Upgrading from 0.1

- Mensa 0.14.1 and PostgreSQL are required.
- A host app's pages render `render "arcie/imports/editor", import: @import, height: "55vh"`, which brings its own form, Save, Save & test and "Unsaved changes". Remove the app's own editor controls (`data-arcie-add-row`, `-add-column`, `-only-errors`, `-save`, `-save-test`, `-dirty`, `data-arcie-scope`) and its `--arcie-*` colour overrides: the sheet takes the Tailwind theme's colours, so make sure the Tailwind build includes Mensa's classes.
- `import "arcie"` is still needed in the app's JavaScript.
- A layout that loads `arcie/application` as a module itself needs `preload_links_header: false` on that `javascript_include_tag`: with the `modulepreload` Link header Firefox ignores the import map.
- Code that posted the 0.1 editor's JSON to `PATCH /imports/:id` sends Mensa's changes document now.

## 0.1.0

First release.
