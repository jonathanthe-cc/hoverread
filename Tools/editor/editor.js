// CodeMirror 6 for the Practice window. Swift talks to it through window.HR and listens on
// webkit.messageHandlers.editor for {type: "run"} (⌘↩) and {type: "change", doc}.
import { EditorView, basicSetup } from "codemirror";
import { EditorState, Compartment } from "@codemirror/state";
import { keymap, Decoration } from "@codemirror/view";
import { StateEffect, StateField } from "@codemirror/state";
import { indentUnit, syntaxHighlighting } from "@codemirror/language";
import { indentWithTab } from "@codemirror/commands";
import { classHighlighter } from "@lezer/highlight";
import { python } from "@codemirror/lang-python";
import { go } from "@codemirror/lang-go";

const post = (m) => window.webkit?.messageHandlers?.editor?.postMessage(m);
const language = new Compartment(), editable = new Compartment();

const setMarks = StateEffect.define();
const marks = StateField.define({
  create: () => Decoration.none,
  update(set, tr) {
    set = set.map(tr.changes);
    for (const e of tr.effects) if (e.is(setMarks)) {
      const doc = tr.state.doc;
      set = Decoration.set(e.value.filter((n) => n >= 1 && n <= doc.lines)
        .map((n) => Decoration.line({ class: "cm-errorLine" }).range(doc.line(n).from)));
    }
    return set;
  },
  provide: (f) => EditorView.decorations.from(f),
});

function langFor(name) {
  return name === "go" ? [go(), indentUnit.of("\t")] : [python(), indentUnit.of("    ")];
}

const view = new EditorView({
  parent: document.getElementById("editor"),
  state: EditorState.create({
    doc: "",
    extensions: [
      keymap.of([
        { key: "Mod-Enter", run: () => { post({ type: "run" }); return true; } },
        indentWithTab,
      ]),
      basicSetup,
      syntaxHighlighting(classHighlighter),
      language.of(langFor("python")),
      editable.of(EditorView.editable.of(true)),
      marks,
      EditorView.updateListener.of((u) => {
        if (u.docChanged) post({ type: "change", doc: u.state.doc.toString() });
      }),
    ],
  }),
});

window.HR = {
  setDoc(text, lang) {
    view.dispatch({
      changes: { from: 0, to: view.state.doc.length, insert: text },
      effects: [language.reconfigure(langFor(lang)), setMarks.of([])],
    });
  },
  getDoc: () => view.state.doc.toString(),
  setEditable(on) { view.dispatch({ effects: editable.reconfigure(EditorView.editable.of(on)) }); },
  markLines(lines) { view.dispatch({ effects: setMarks.of(lines) }); },
  goToLine(n) {
    if (n < 1 || n > view.state.doc.lines) return;
    const line = view.state.doc.line(n);
    view.dispatch({ selection: { anchor: line.from }, scrollIntoView: true });
    view.focus();
  },
  focus: () => view.focus(),
};
post({ type: "ready" });
