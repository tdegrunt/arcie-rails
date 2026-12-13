# Changelog

## 0.1.0

First release: a mountable Rails engine to upload, edit, test-import, import and export CSV files with [Arcie](https://github.com/tdegrunt/arcie).

- Models declare what can be imported with `arcie_importable`: the columns allowed or denied, other systems' headers and value converters, uniqueness, an `after_import` callback, and more than one importer per model.
- An import is uploaded, edited in [Mensa's](https://github.com/entdec/mensa) sheet (spreadsheet keys, paste from Excel, undo, filters, rows with errors), test-imported, and imported in a job, with its progress on its page; its failed rows can be retried, and its results downloaded.
- Exports run in a job too, listed at `/exports`, and can be downloaded, or edited as an import.
- An importer can import into one record, its target (`target_scope:`), opened by a signed GlobalID and found only within the importer's target scope.
- Imports and exports are scoped by `current_owner` and access control the app sets, and can be shown in the app's own pages.
- PostgreSQL, MySQL, MariaDB and SQLite, see README's "Databases".
