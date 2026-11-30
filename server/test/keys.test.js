import { test } from "node:test";
import assert from "node:assert/strict";
import { keysymForChar, parseKeyCombo } from "../src/keys.js";

test("printable Latin-1 characters map to their code point", () => {
  assert.equal(keysymForChar("a"), 0x61);
  assert.equal(keysymForChar("A"), 0x41);
  assert.equal(keysymForChar("é"), 0xe9);
});

test("newline and tab map to Enter and Tab", () => {
  assert.equal(keysymForChar("\n"), 0xff0d);
  assert.equal(keysymForChar("\t"), 0xff09);
});

test("other characters use the Unicode keysym range", () => {
  assert.equal(keysymForChar("€"), 0x01000000 + 0x20ac);
});

test("combos parse in press order and ignore case", () => {
  assert.deepEqual(parseKeyCombo("Ctrl+Alt+Delete"), [0xffe3, 0xffe9, 0xffff]);
  assert.deepEqual(parseKeyCombo("win+R"), [0xffeb, 0x72]);
  assert.deepEqual(parseKeyCombo("F12"), [0xffc9]);
});

test("unknown keys are rejected", () => {
  assert.throws(() => parseKeyCombo("ctrl+banana"), /Unknown key "banana"/);
  assert.throws(() => parseKeyCombo("+"), /No keys/);
});
