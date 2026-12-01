import { closeBrackets, closeBracketsKeymap } from "@codemirror/autocomplete";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { markdown, markdownLanguage } from "@codemirror/lang-markdown";
import {
  bracketMatching,
  defaultHighlightStyle,
  foldGutter,
  indentOnInput,
  LanguageDescription,
  syntaxHighlighting,
} from "@codemirror/language";
import { languages } from "@codemirror/language-data";
import {
  closeSearchPanel,
  highlightSelectionMatches,
  openSearchPanel,
  search,
  searchKeymap,
} from "@codemirror/search";
import { Compartment, EditorState, Prec } from "@codemirror/state";
import { oneDark } from "@codemirror/theme-one-dark";
import {
  dropCursor,
  drawSelection,
  EditorView,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import {
  clickLinkHandler,
  prosemarkBaseThemeSetup,
  prosemarkBasicSetup,
  prosemarkMarkdownSyntaxExtensions,
} from "@prosemark/core";
import { getCM, Vim, vim } from "@replit/codemirror-vim";

interface EditorConfig {
  path: string;
  isEditable: boolean;
  fontSize: number;
  wrapLines: boolean;
  vimMode: boolean;
  proseMode: boolean;
  isDark: boolean;
}

interface CursorMemo {
  anchor: number;
  head: number;
  scrollTop: number;
}

declare global {
  interface Window {
    webkit?: {
      messageHandlers?: {
        editor?: { postMessage(msg: unknown): void };
      };
    };
    __xenon?: unknown;
  }
}

const vimComp = new Compartment();
const chromeComp = new Compartment();
const proseComp = new Compartment();
const langComp = new Compartment();
const wrapComp = new Compartment();
const editComp = new Compartment();
const themeComp = new Compartment();

const cursorMemos = new Map<string, CursorMemo>();

let currentDocID = "";
let currentGeneration = 0;
let currentConfig: EditorConfig = {
  path: "",
  isEditable: true,
  fontSize: 14,
  wrapLines: true,
  vimMode: false,
  proseMode: false,
  isDark: false,
};
let langSeq = 0;
let pendingChangeRaf: number | null = null;
let view: EditorView;

function post(msg: unknown): void {
  window.webkit?.messageHandlers?.editor?.postMessage(msg);
}

function memoKey(docID: string, generation: number): string {
  return `${docID}\0${generation}`;
}

function isMarkdownPath(path: string): boolean {
  const lower = path.toLowerCase();
  return lower.endsWith(".md") || lower.endsWith(".markdown") || lower.endsWith(".mdx");
}

function saveCurrentMemo(): void {
  if (!currentDocID || !view) return;
  const sel = view.state.selection.main;
  cursorMemos.set(memoKey(currentDocID, currentGeneration), {
    anchor: sel.anchor,
    head: sel.head,
    scrollTop: view.scrollDOM.scrollTop,
  });
}

function flushPendingChange(): void {
  if (pendingChangeRaf !== null) {
    cancelAnimationFrame(pendingChangeRaf);
    pendingChangeRaf = null;
    post({
      type: "change",
      docID: currentDocID,
      generation: currentGeneration,
      text: view.state.doc.toString(),
    });
  }
}

function applyRootStyle(cfg: EditorConfig): void {
  document.documentElement.dataset.theme = cfg.isDark ? "dark" : "light";
  document.documentElement.style.setProperty("--editor-font-size", `${cfg.fontSize}px`);
}

function buildMarkdownExtension(prose: boolean) {
  return markdown({
    base: markdownLanguage,
    codeLanguages: languages,
    extensions: prose ? [GFM, ...prosemarkMarkdownSyntaxExtensions] : [GFM],
  });
}

function buildExtensions(cfg: EditorConfig) {
  return [
    vimComp.of(cfg.vimMode ? vim({ status: true }) : []),
    chromeComp.of(
      cfg.proseMode
        ? []
        : [lineNumbers(), highlightActiveLineGutter(), foldGutter(), highlightActiveLine()]
    ),
    proseComp.of(
      cfg.proseMode
        ? [
            prosemarkBasicSetup({ history: false }),
            prosemarkBaseThemeSetup(),
            EditorView.editorAttributes.of({ class: "cm-prose" }),
          ]
        : []
    ),
    langComp.of(isMarkdownPath(cfg.path) ? buildMarkdownExtension(cfg.proseMode) : []),
    wrapComp.of(cfg.wrapLines ? EditorView.lineWrapping : []),
    editComp.of([
      EditorState.readOnly.of(!cfg.isEditable),
      EditorView.editable.of(cfg.isEditable),
    ]),
    themeComp.of(cfg.isDark ? oneDark : []),
    history(),
    drawSelection(),
    dropCursor(),
    indentOnInput(),
    bracketMatching(),
    closeBrackets(),
    search(),
    highlightSelectionMatches(),
    syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
    clickLinkHandler.of((url: string) => {
      post({ type: "openURL", url });
    }),
    Prec.high(
      keymap.of([
        {
          key: "Mod-s",
          run: () => {
            triggerSave();
            return true;
          },
        },
      ])
    ),
    keymap.of([...closeBracketsKeymap, ...defaultKeymap, ...searchKeymap, ...historyKeymap, indentWithTab]),
    EditorView.updateListener.of((update) => {
      if (!update.docChanged) return;
      const docID = currentDocID;
      const generation = currentGeneration;
      if (update.state.doc.length <= 200_000) {
        if (pendingChangeRaf !== null) {
          cancelAnimationFrame(pendingChangeRaf);
          pendingChangeRaf = null;
        }
        post({ type: "change", docID, generation, text: update.state.doc.toString() });
      } else if (pendingChangeRaf === null) {
        pendingChangeRaf = requestAnimationFrame(() => {
          pendingChangeRaf = null;
          post({
            type: "change",
            docID: currentDocID,
            generation: currentGeneration,
            text: view.state.doc.toString(),
          });
        });
      }
    }),
  ];
}

function loadCodeLanguageIfNeeded(path: string): void {
  if (isMarkdownPath(path)) return;
  const seq = ++langSeq;
  const desc = LanguageDescription.matchFilename(languages, path);
  if (!desc) return;
  desc
    .load()
    .then((support) => {
      if (seq !== langSeq) return;
      view.dispatch({ effects: langComp.reconfigure(support) });
    })
    .catch(() => {});
}

function triggerSave(): void {
  if (!currentConfig.isEditable) return;
  flushPendingChange();
  post({
    type: "save",
    docID: currentDocID,
    generation: currentGeneration,
    text: view.state.doc.toString(),
  });
}

function triggerClose(force: boolean): void {
  flushPendingChange();
  post({ type: "close", docID: currentDocID, force });
}

function triggerSaveAndClose(): void {
  if (!currentConfig.isEditable) {
    triggerClose(false);
    return;
  }
  flushPendingChange();
  post({
    type: "saveAndClose",
    docID: currentDocID,
    generation: currentGeneration,
    text: view.state.doc.toString(),
  });
}

Vim.defineEx("write", "w", () => {
  triggerSave();
});
Vim.defineEx("quit", "q", (_cm: unknown, params: { bang?: boolean }) => {
  triggerClose(Boolean(params?.bang));
});
Vim.defineEx("wq", "wq", () => {
  triggerSaveAndClose();
});

view = new EditorView({
  state: EditorState.create({ doc: "", extensions: buildExtensions(currentConfig) }),
  parent: document.getElementById("editor")!,
});

window.__xenon = {
  open(docID: string, generation: number, text: string, config: EditorConfig) {
    flushPendingChange();
    saveCurrentMemo();
    currentDocID = docID;
    currentGeneration = generation;
    currentConfig = config;
    langSeq++;
    applyRootStyle(config);

    const memo = cursorMemos.get(memoKey(docID, generation));
    const clamp = (n: number) => Math.max(0, Math.min(text.length, n));
    const state = EditorState.create({
      doc: text,
      selection: memo ? { anchor: clamp(memo.anchor), head: clamp(memo.head) } : undefined,
      extensions: buildExtensions(config),
    });
    view.setState(state);
    loadCodeLanguageIfNeeded(config.path);
    if (memo) {
      requestAnimationFrame(() => {
        view.scrollDOM.scrollTop = memo.scrollTop;
      });
    } else {
      view.scrollDOM.scrollTop = 0;
    }
  },

  configure(config: EditorConfig) {
    const prev = currentConfig;
    currentConfig = config;
    applyRootStyle(config);

    const effects = [];
    if (prev.vimMode !== config.vimMode) {
      effects.push(vimComp.reconfigure(config.vimMode ? vim({ status: true }) : []));
    }
    if (prev.proseMode !== config.proseMode) {
      effects.push(
        chromeComp.reconfigure(
          config.proseMode
            ? []
            : [lineNumbers(), highlightActiveLineGutter(), foldGutter(), highlightActiveLine()]
        ),
        proseComp.reconfigure(
          config.proseMode
            ? [
                prosemarkBasicSetup({ history: false }),
                prosemarkBaseThemeSetup(),
                EditorView.editorAttributes.of({ class: "cm-prose" }),
              ]
            : []
        )
      );
      if (isMarkdownPath(config.path)) {
        effects.push(langComp.reconfigure(buildMarkdownExtension(config.proseMode)));
      }
    }
    if (prev.path !== config.path) {
      langSeq++;
      if (isMarkdownPath(config.path)) {
        effects.push(langComp.reconfigure(buildMarkdownExtension(config.proseMode)));
      } else {
        effects.push(langComp.reconfigure([]));
        loadCodeLanguageIfNeeded(config.path);
      }
    }
    if (prev.wrapLines !== config.wrapLines) {
      effects.push(wrapComp.reconfigure(config.wrapLines ? EditorView.lineWrapping : []));
    }
    if (prev.isEditable !== config.isEditable) {
      effects.push(
        editComp.reconfigure([
          EditorState.readOnly.of(!config.isEditable),
          EditorView.editable.of(config.isEditable),
        ])
      );
    }
    if (prev.isDark !== config.isDark) {
      effects.push(themeComp.reconfigure(config.isDark ? oneDark : []));
    }
    if (effects.length > 0) {
      view.dispatch({ effects });
    }
  },

  find() {
    openSearchPanel(view);
  },

  escape() {
    const active = document.activeElement as HTMLElement | null;
    if (active && (active.closest(".cm-vim-panel") || active.closest(".cm-search"))) {
      active.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
      closeSearchPanel(view);
      view.focus();
      return;
    }
    if (currentConfig.vimMode) {
      const cm = getCM(view);
      if (cm) {
        Vim.handleKey(cm, "<Esc>", "user");
        return;
      }
    }
    closeSearchPanel(view);
  },

  vimKey(key: string) {
    if (key === "\t") {
      if (currentConfig.vimMode) {
        const cm = getCM(view);
        if (cm?.state?.vim?.insertMode) {
          view.dispatch(view.state.replaceSelection("\t"));
          return;
        }
      } else {
        view.dispatch(view.state.replaceSelection("\t"));
        return;
      }
    }
    if (currentConfig.vimMode) {
      const cm = getCM(view);
      if (cm) {
        view.focus();
        Vim.handleKey(cm, key, "user");
      }
    }
  },
};

post({ type: "ready" });
