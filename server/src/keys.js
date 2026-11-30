// X11 keysyms, which is what VNC uses for keyboard input.
const NAMED_KEYS = {
  ctrl: 0xffe3,
  control: 0xffe3,
  shift: 0xffe1,
  alt: 0xffe9,
  win: 0xffeb,
  super: 0xffeb,
  meta: 0xffeb,
  enter: 0xff0d,
  return: 0xff0d,
  tab: 0xff09,
  esc: 0xff1b,
  escape: 0xff1b,
  backspace: 0xff08,
  delete: 0xffff,
  del: 0xffff,
  insert: 0xff63,
  home: 0xff50,
  end: 0xff57,
  pageup: 0xff55,
  pagedown: 0xff56,
  left: 0xff51,
  up: 0xff52,
  right: 0xff53,
  down: 0xff54,
  space: 0x0020,
  printscreen: 0xff61,
  menu: 0xff67,
  capslock: 0xffe5,
};

for (let n = 1; n <= 12; n++) {
  NAMED_KEYS[`f${n}`] = 0xffbe + (n - 1);
}

/**
 * Returns the keysym for one typed character.
 */
export function keysymForChar(char) {
  if (char === "\n") return NAMED_KEYS.enter;
  if (char === "\t") return NAMED_KEYS.tab;

  const codePoint = char.codePointAt(0);
  // Latin-1 characters map directly; everything else uses the Unicode keysym range.
  if (codePoint >= 0x20 && codePoint <= 0xff) return codePoint;
  return 0x01000000 + codePoint;
}

/**
 * Turns "ctrl+alt+delete" or "Win+R" into a list of keysyms, in press order.
 */
export function parseKeyCombo(combo) {
  const parts = combo
    .split("+")
    .map((part) => part.trim())
    .filter((part) => part.length > 0);

  if (parts.length === 0) {
    throw new Error(`No keys in "${combo}".`);
  }

  return parts.map((part) => {
    const named = NAMED_KEYS[part.toLowerCase()];
    if (named !== undefined) return named;
    if ([...part].length === 1) return keysymForChar(part.toLowerCase());
    throw new Error(`Unknown key "${part}" in "${combo}".`);
  });
}
