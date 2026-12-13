// The import editor's behaviour and the <arcie-progress> element. Host apps import it once ("arcie"); the engine's
// own pages load it themselves (layouts/arcie/application).

// Shows another page of the import: in the Turbo frame the element is in (a dialog), or the window
function navigate(element, location) {
  var frame = element.closest("turbo-frame");
  if (frame) {
    frame.removeAttribute("src");
    frame.src = location;
  } else {
    window.location = location;
  }
}

function getJSON(url) {
  return fetch(url, {headers: {"Accept": "application/json"}}).then(function (response) { return response.json(); });
}

// Mirrors CSV::HeaderConverters[:symbol], which the importer uses for headers. Ruby's \s and strip are
// ASCII whitespace only, JS's \s and trim are Unicode's: a non-breaking space is dropped, as in Ruby.
function headerSymbol(title) {
  return String(title).toLowerCase().replace(/[^ \t\r\n\f\v\w]+/g, "")
    .replace(/^[ \t\r\n\f\v]+|[ \t\r\n\f\v]+$/g, "").replace(/[ \t\r\n\f\v]+/g, "_");
}

// The editor (app/views/arcie/imports/_editor): Mensa's sheet in a form[data-arcie-editor], listened
// to on the document so an editor in a Turbo-frame dialog works as well as one in the page.
function editorOf(element) {
  return element && element.closest && element.closest("form[data-arcie-editor]");
}

function importerOf(form) {
  if (!form.arcieImporter) form.arcieImporter = JSON.parse(form.dataset.importer || "{}");
  return form.arcieImporter;
}

// The importer's column a header is for, as importer.column_for gives it
function columnName(importer, label) {
  var symbol = headerSymbol(label);
  return (importer.header_map || {})[symbol] || symbol;
}

// Strikes through the file's columns that aren't imported, the others' hint is their column
function markColumns(form, sheet, columns) {
  var importer = importerOf(form);
  columns.forEach(function (column) {
    if (!column.extra) return;
    var name = columnName(importer, column.label);
    var imported = (importer.columns || []).indexOf(name) !== -1;
    sheet.setColumn(column.key, {hint: imported ? name : "Not imported", className: imported ? null : "arcie-col-ignored"});
  });
}

function markEditorColumns(element) {
  var form = editorOf(element);
  var sheet = element.closest && element.closest("mensa-sheet");
  if (form && sheet && typeof sheet.columns === "function") markColumns(form, sheet, sheet.columns());
}

function saveButtons(form) {
  return Array.prototype.slice.call(form.querySelectorAll("button[type=submit]"));
}

function setUnsaved(form, unsaved) {
  form.toggleAttribute("data-arcie-unsaved", unsaved);
  var mark = form.querySelector("[data-arcie-dirty]");
  // A stale editor says so instead
  if (mark) mark.hidden = !unsaved || form.hasAttribute("data-arcie-stale");
}

// Saved, but changes were made meanwhile: they're on the page to copy, the file isn't what the page
// shows anymore, so it isn't saved again (the server would refuse it) until it's reloaded
function setStale(form, buttons, labels) {
  form.setAttribute("data-arcie-stale", "");
  var note = form.querySelector("[data-arcie-stale]");
  if (note) note.hidden = false;
  setUnsaved(form, true);
  setTimeout(function () {
    buttons.forEach(function (button, index) {
      button.disabled = true;
      button.textContent = labels[index];
    });
    document.body.style.cursor = "";
  });
}

// The buttons as they were, after the layout's submit handler (which runs right after submitting)
function restoreButtons(buttons, labels) {
  setTimeout(function () {
    buttons.forEach(function (button, index) {
      button.disabled = false;
      button.textContent = labels[index];
    });
    document.body.style.cursor = "";
  });
}

// Sends the form (the sheet's changes, the checksum and the submitter's test) and shows the import
// again, or says what went wrong and keeps the edits. The sheet stays editable meanwhile: what's
// changed after the submit isn't in the save, so leaving then asks first.
function save(form, submitter) {
  var buttons = saveButtons(form);
  // As they are now: the layout's submit handler may add "…" to the submitter meanwhile
  var labels = buttons.map(function (button) { return button.textContent; });
  // The sheet wrote its input when the submit was captured
  var sheet = form.querySelector("mensa-sheet");
  var input = form.querySelector("mensa-sheet input[type=hidden]");
  var sent = input && input.value;
  // Empty while the rows load, or when they didn't: there's nothing to save, the page stays as it is
  if (input && sent === "") {
    window.alert(sheet && sheet.getAttribute("aria-busy") === "true"
      ? "The rows are still loading: save once they're shown."
      : "The rows couldn't be loaded: reload the page to edit the import.");
    restoreButtons(buttons, labels);
    return;
  }
  buttons.forEach(function (button) { button.disabled = true; });
  var data = new FormData(form);
  if (submitter && submitter.name) data.append(submitter.name, submitter.value);
  var token = document.querySelector("meta[name=csrf-token]");
  form.arcieSaving = true;
  form.arcieChangedWhileSaving = false;

  // Back to editing, the edits marked unsaved
  var keepEditing = function () {
    form.arcieSaving = false;
    setUnsaved(form, true);
    restoreButtons(buttons, labels);
  };

  fetch(form.action, {
    method: "POST",
    headers: Object.assign({"Accept": "application/json"}, token ? {"X-CSRF-Token": token.content} : {}),
    body: data
  }).then(function (response) {
    return response.json().catch(function () { return {}; }).then(function (body) { return {ok: response.ok, body: body}; });
  }).then(function (result) {
    if (!result.ok || !result.body.location) throw new Error((result.body.errors || ["Could not save"]).join(", "));
    // What's typed in a cell not yet left, or changed just now, is in the input once the sheet is flushed
    if (sheet && typeof sheet.flush === "function") sheet.flush();
    var changed = form.arcieChangedWhileSaving || (input && input.value !== sent);
    if (changed && !window.confirm("Changes you made while saving weren't saved: make them again after the page reloads. Reload now?")) {
      form.arcieSaving = false;
      return setStale(form, buttons, labels);
    }
    form.arcieSaving = false;
    setUnsaved(form, false);
    document.body.style.cursor = "";
    navigate(form, result.body.location);
  }).catch(function (error) {
    window.alert(error.message);
    keepEditing();
  });
}

if (!window.arcieEditorListeners) {
  window.arcieEditorListeners = true;

  // The sheet's input changes after every edit
  document.addEventListener("change", function (event) {
    var form = editorOf(event.target);
    if (!form || !event.target.closest("mensa-sheet")) return;
    if (form.arcieSaving) form.arcieChangedWhileSaving = true;
    setUnsaved(form, true);
  });

  // Another form sent from the page, or from the Turbo frame an editor is in (which fires no
  // beforeunload), while the editor has unsaved changes asks first
  document.addEventListener("submit", function (event) {
    var form = event.target;
    if (!form.matches || form.matches("form[data-arcie-editor]")) return;
    var unsaved = (form.closest("turbo-frame") || document).querySelectorAll("form[data-arcie-editor][data-arcie-unsaved]");
    if (!unsaved.length) return;
    if (window.confirm("You have unsaved changes, they will not be used. Continue?")) {
      unsaved.forEach(function (editor) { setUnsaved(editor, false); });
    } else {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }, true);

  window.addEventListener("beforeunload", function (event) {
    if (document.querySelector("form[data-arcie-editor][data-arcie-unsaved]")) event.preventDefault();
  });

  // Bubbling: the sheet wrote its input when the submit was captured
  document.addEventListener("submit", function (event) {
    var form = event.target;
    if (!form.matches || !form.matches("form[data-arcie-editor]") || event.defaultPrevented) return;
    event.preventDefault();
    if (form.hasAttribute("data-arcie-stale")) return;
    save(form, event.submitter);
  });

  document.addEventListener("mensa:sheet-columns", function (event) {
    var form = editorOf(event.target);
    var sheet = event.target.closest("mensa-sheet");
    if (form && sheet) markColumns(form, sheet, event.detail.columns);
  });
  // A sheet that told its columns before this script listened
  document.addEventListener("mensa:sheet-loaded", function (event) { markEditorColumns(event.target); });
  document.querySelectorAll("form[data-arcie-editor] mensa-sheet").forEach(markEditorColumns);
}

// While a test import or import runs: checks every 2 seconds whether it's done, then shows the import
// again, in its Turbo frame or the window. Progress itself comes with Turbo Streams, when they're used.
class ArcieProgress extends HTMLElement {
  connectedCallback() {
    this.timer = setInterval(() => {
      getJSON(this.dataset.url).then((progress) => {
        if (progress.running || !this.timer) return;
        clearInterval(this.timer);
        this.timer = null;
        navigate(this, this.dataset.location);
      });
    }, 2000);
  }

  disconnectedCallback() {
    clearInterval(this.timer);
    this.timer = null;
  }
}

if (!window.customElements.get("arcie-progress")) window.customElements.define("arcie-progress", ArcieProgress);
