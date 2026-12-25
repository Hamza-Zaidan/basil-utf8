// SPDX-License-Identifier: MIT

const { WASI } = require("node:wasi");
const { readFileSync } = require("node:fs");

const wasi = new WASI({
  version: "preview1",
  args: ["tests.wasm"],
});

const moduleBytes = readFileSync(process.argv[2]);

const instance = new WebAssembly.Instance(
  new WebAssembly.Module(moduleBytes),
  wasi.getImportObject(),
);

process.exitCode = wasi.start(instance);
