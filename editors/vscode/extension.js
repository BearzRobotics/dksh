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

// ---- the debugger: `dksh --dap`, the Debug Adapter Protocol, started for each session

class DkshAdapterFactory {
  createDebugAdapterDescriptor() {
    return new vscode.DebugAdapterExecutable(dkshPath(), ["--dap"]);
  }
}

// A launch with nothing filled in (F5 with no launch.json) runs the file in the editor.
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
    }
    if (!config.program) {
      vscode.window.showErrorMessage('dksh: the launch configuration needs "program", the script to run, such as "${file}".');
      return undefined;
    }
    if (config.request === "attach") {
      vscode.window.showErrorMessage("dksh debugs a script it starts: use a launch configuration, not attach.");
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
