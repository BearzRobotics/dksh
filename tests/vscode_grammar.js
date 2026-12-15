// SPDX-License-Identifier: GPL-2.0-or-later
// Tokenizer for tests/vscode_grammar.py: reads a JSON list of source lines on
// standard input, tokenizes them with the extension's TextMate grammar the way
// VS Code does (vscode-textmate and vscode-oniguruma) and writes, per line, a
// list of [text, scopes] pairs. Exit 3 when those modules are not installed.
"use strict";
const fs = require("fs");
const path = require("path");
const root = path.resolve(__dirname, "..");
const dirs = [process.env.VSCODE_TEXTMATE_DIR, path.join(root, "editors/vscode/node_modules")].filter(Boolean);
function load(name) {
  for (const d of dirs) {
    try { return require(require.resolve(name, { paths: [d] })); } catch (_) { /* next */ }
  }
  try { return require(name); } catch (_) { return null; }
}
const vt = load("vscode-textmate");
const on = load("vscode-oniguruma");
if (!vt || !on) { console.error("vscode-textmate or vscode-oniguruma not installed"); process.exit(3); }
const wasmPath = require.resolve("vscode-oniguruma/release/onig.wasm", { paths: dirs.concat([root]) });
const wasm = fs.readFileSync(wasmPath).buffer;
const lib = on.loadWASM(wasm).then(() => ({
  createOnigScanner: (s) => new on.OnigScanner(s),
  createOnigString: (s) => new on.OnigString(s),
}));
const grammarFile = path.join(root, "editors/vscode/syntaxes/dksh.tmLanguage.json");
const reg = new vt.Registry({ onigLib: lib, loadGrammar: async () => JSON.parse(fs.readFileSync(grammarFile, "utf8")) });
let input = "";
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", async () => {
  const g = await reg.loadGrammar("source.dksh");
  let st = vt.INITIAL;
  const out = JSON.parse(input).map((line) => {
    const r = g.tokenizeLine(line, st);
    st = r.ruleStack;
    return r.tokens.filter((t) => t.endIndex > t.startIndex)
      .map((t) => [line.slice(t.startIndex, t.endIndex), t.scopes.slice(1).join(" ")]);
  });
  console.log(JSON.stringify({ lines: out, depth: st.depth }));
});
