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

// The templates: a new unsaved file that starts from one of the snippets (the
// same ones that `script`, `cli` and the other prefixes give in an open file).
const TEMPLATES = [
  { label: "Script", detail: "the #! line and a comment", file: "dksh.json", name: "Script", language: "dksh" },
  { label: "Command-line program", detail: "options, --help and arguments (cli.parse)", file: "dksh.json", name: "Command-line program", language: "dksh" },
  { label: "Text filter", detail: "a line handler over standard input or files", file: "dksh.json", name: "Text filter", language: "dksh" },
  { label: "Data tool", detail: "read a JSON list and print fields", file: "dksh.json", name: "Data tool", language: "dksh" },
  { label: "Full-screen app", detail: "a list, keys and a status line (ui.run)", file: "dksh.json", name: "Full-screen app", language: "dksh" },
  { label: "Class", detail: "fields, a constructor and a method", file: "dksh.json", name: "Class", language: "dksh" },
  { label: "Struct", detail: "typed fields, a method and a copy", file: "dksh.json", name: "Struct", language: "dksh" },
  { label: "Command with flags", detail: "a function with --flags, types and --help", file: "dksh.json", name: "Command with flags", language: "dksh" },
  { label: "Binary file header", detail: "read a fixed layout into a struct", file: "dksh.json", name: "Binary file header", language: "dksh" },
  { label: "C library", detail: "call a C function with ffi", file: "dksh.json", name: "C library", language: "dksh" },
  { label: "Module", detail: "a file that others import", file: "dksh.json", name: "Module", language: "dksh" },
  { label: "Output description", detail: "tell dksh how to get records from a program", file: "json.json", name: "dksh output description", language: "json" },
];

async function newFile() {
  const fs = require("fs");
  const path = require("path");
  const pick = await vscode.window.showQuickPick(TEMPLATES, { placeHolder: "New dksh file from a template" });
  if (!pick) return;
  const file = path.join(__dirname, "snippets", pick.file);
  const snippet = JSON.parse(fs.readFileSync(file, "utf8"))[pick.name];
  const doc = await vscode.workspace.openTextDocument({ language: pick.language, content: "" });
  const editor = await vscode.window.showTextDocument(doc);
  await editor.insertSnippet(new vscode.SnippetString(snippet.body.join("\n")));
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

// ---- the debugger: `dksh --dap`, the Debug Adapter Protocol, started for each session

class DkshAdapterFactory {
  createDebugAdapterDescriptor() {
    return new vscode.DebugAdapterExecutable(dkshPath(), ["--dap"]);
  }
}

// A launch with nothing filled in (F5 with no launch.json) runs the file in the editor,
// in the file's folder.
class DkshConfigProvider {
  resolveDebugConfiguration(folder, config) {
    if (!config.type && !config.request && !config.name) {
      const editor = vscode.window.activeTextEditor;
      if (!editor || editor.document.languageId !== "dksh") {
        vscode.window.showInformationMessage("dksh: open a dksh file to debug it.");
        return undefined;
      }
      config.type = "dksh";
      config.request = "launch";
      config.name = "Debug the current dksh file";
      config.program = "${file}";
      // The file's folder, as "dksh: Run This File" and "dksh: Debug This File" use. An
      // explicit "cwd" in launch.json never gets here and so wins.
      config.cwd = require("path").dirname(editor.document.uri.fsPath);
    }
    // A session for a child process (`$( )`, a pipeline step, `&`): dksh asked for it with startDebugging.
    if (config.request === "attach" && config.childPipe && config.token) return config;
    if (!config.program) {
      vscode.window.showErrorMessage('dksh: the launch configuration needs "program", the script to run, such as "${file}".');
      return undefined;
    }
    if (config.request === "attach") {
      vscode.window.showErrorMessage("dksh debugs a script it starts: use a launch configuration, not attach. (Sessions for child processes are opened by dksh itself.)");
      return undefined;
    }
    return config;
  }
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
    vscode.debug.registerDebugAdapterDescriptorFactory("dksh", new DkshAdapterFactory()),
    vscode.debug.registerDebugConfigurationProvider("dksh", new DkshConfigProvider()),
    vscode.commands.registerCommand("dksh.debugFile", async () => {
      const file = await activeFile();
      if (!file) return;
      const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(file));
      await vscode.debug.startDebugging(folder, {
        type: "dksh",
        request: "launch",
        name: "Debug " + require("path").basename(file),
        program: file,
        args: setting("run.arguments") || [],
        cwd: require("path").dirname(file),
      });
    }),
    vscode.commands.registerCommand("dksh.newFile", newFile),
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
