// SPDX-License-Identifier: GPL-2.0-or-later
// Starts `dksh --lsp` for dksh files and adds commands to run a script. Only the
// common extension API is used, so this works in VS Code, VSCodium, Cursor,
// Eclipse Theia and other editors that load VS Code extensions.
"use strict";
const vscode = require("vscode");
const { LanguageClient, TransportKind } = require("vscode-languageclient/node");

let client;
let output;

function setting(name) {
  return vscode.workspace.getConfiguration("dksh").get(name);
}

function dkshPath() {
  return setting("path") || "dksh";
}

async function startServer() {
  if (!setting("server.enabled")) return;
  const command = dkshPath();
  const serverOptions = { command, args: ["--lsp"], transport: TransportKind.stdio };
  const clientOptions = {
    documentSelector: [{ language: "dksh" }],
    outputChannel: output,
    traceOutputChannel: output,
  };
  client = new LanguageClient("dksh", "dksh", serverOptions, clientOptions);
  try {
    await client.start();
  } catch (e) {
    client = undefined;
    vscode.window.showErrorMessage(
      `dksh: cannot start "${command} --lsp" (${e.message || e}). Install dksh or set "dksh.path".`);
  }
}

async function stopServer() {
  const c = client;
  client = undefined;
  if (c) {
    try { await c.stop(); } catch (_) { /* it was not running */ }
  }
}

function shellQuote(s) {
  return /^[A-Za-z0-9_\/.:=+@%,-]+$/.test(s) ? s : "'" + s.replace(/'/g, "'\\''") + "'";
}

async function activeFile() {
  const editor = vscode.window.activeTextEditor;
  if (!editor || editor.document.languageId !== "dksh") {
    vscode.window.showInformationMessage("dksh: open a dksh file first.");
    return undefined;
  }
  if (editor.document.isUntitled) {
    vscode.window.showInformationMessage("dksh: save the file first.");
    return undefined;
  }
  if (setting("run.saveFirst") && editor.document.isDirty) await editor.document.save();
  return editor.document.uri.fsPath;
}

let terminal;
function runTerminal(cwd) {
  if (!terminal || terminal.exitStatus !== undefined) {
    terminal = vscode.window.createTerminal({ name: "dksh", cwd });
  }
  terminal.show(true);
  return terminal;
}

function activate(context) {
  output = vscode.window.createOutputChannel("dksh");
  context.subscriptions.push(
    output,
    vscode.commands.registerCommand("dksh.runFile", async () => {
      const file = await activeFile();
      if (!file) return;
      const args = (setting("run.arguments") || []).map(shellQuote).join(" ");
      const dir = require("path").dirname(file);
      runTerminal(dir).sendText(`${shellQuote(dkshPath())} ${shellQuote(file)} ${args}`.trimEnd());
    }),
    vscode.commands.registerCommand("dksh.checkFile", async () => {
      const file = await activeFile();
      if (!file) return;
      const dir = require("path").dirname(file);
      runTerminal(dir).sendText(`${shellQuote(dkshPath())} -n ${shellQuote(file)}`);
    }),
    vscode.commands.registerCommand("dksh.openShell", () => {
      const t = vscode.window.createTerminal({ name: "dksh", shellPath: dkshPath() });
      t.show();
    }),
    vscode.commands.registerCommand("dksh.restartServer", async () => {
      await stopServer();
      await startServer();
    }),
    vscode.workspace.onDidChangeConfiguration(async (e) => {
      if (e.affectsConfiguration("dksh.path") || e.affectsConfiguration("dksh.server")) {
        await stopServer();
        await startServer();
      }
    }),
  );
  return startServer();
}

function deactivate() {
  return stopServer();
}

module.exports = { activate, deactivate };
