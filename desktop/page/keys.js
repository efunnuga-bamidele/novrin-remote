// Keys for the other computer. They travel by their place on the keyboard (event.code): the other computer's own layout makes the letter.
export const HELD = [["ControlLeft", "Ctrl"], ["AltLeft", "Alt"], ["ShiftLeft", "Shift"], ["MetaLeft", "Win"]];
export const SPECIAL = [
  ["Escape", "Esc"], ["Tab", "Tab"], ["Enter", "Enter"], ["Backspace", "Backspace"], ["Delete", "Del"], ["Insert", "Insert"], ["PrintScreen", "Print"],
  ["ArrowLeft", "←", "Left"], ["ArrowUp", "↑", "Up"], ["ArrowDown", "↓", "Down"], ["ArrowRight", "→", "Right"],
  ["Home", "Home"], ["End", "End"], ["PageUp", "Page up"], ["PageDown", "Page down"],
  ...Array.from({ length: 12 }, (_, i) => [`F${i + 1}`, `F${i + 1}`]),
];
const isHeld = (code) => /^(Control|Alt|Shift|Meta)(Left|Right)$/.test(code);

/** Ctrl+Alt+Shift, all three. The right Alt does not count: on many keyboards it is AltGr, which Windows reports as Ctrl+Alt. */
export const leavesPicture = (down) => (down.has("ControlLeft") || down.has("ControlRight")) && down.has("AltLeft") && (down.has("ShiftLeft") || down.has("ShiftRight"));

/** `key(code, down)` and `text(text)` send; `leave()` gives the keyboard back; `changed()` is called when a button for a held key changes. */
export function createKeys({ key, text, leave, changed = () => {} }) {
  const down = new Set(), waiting = new Set(), carried = [];
  const pressWaiting = () => { for (const code of waiting) if (!down.has(code)) { key(code, true); carried.push(code); } };
  const letGo = () => {
    for (const code of carried.splice(0).reverse()) if (!down.has(code)) key(code, false);
    if (waiting.size) { waiting.clear(); changed(); }
  };
  const forget = () => { down.clear(); carried.length = 0; if (waiting.size) { waiting.clear(); changed(); } };
  return {
    waiting,
    down({ code, key: written = "", repeat = false }) {
      if (!code || code === "Unidentified") { if ([...written].length === 1) text(written); return; } // from an on-screen keyboard: there is no place, only a letter
      if (!repeat) {
        down.add(code);
        if (leavesPicture(down)) { forget(); leave(); return; }
        if (!isHeld(code) && !carried.length) pressWaiting();
      } else if (!down.has(code)) return; // it was pressed before the picture had the keyboard
      key(code, true);
    },
    up({ code }) {
      if (!down.delete(code)) return;
      key(code, false);
      if (!isHeld(code)) letGo();
    },
    /** A button for Ctrl, Alt, Shift or Win: it holds for the next key. */
    hold(code) { if (!waiting.delete(code)) waiting.add(code); changed(); },
    /** A button for one or more keys at once. */
    tap(...codes) {
      if (!carried.length) pressWaiting();
      for (const code of codes) key(code, true);
      for (const code of codes.reverse()) key(code, false);
      letGo();
    },
    /** The picture lost the keyboard: whoever calls this also sends releaseAll. */
    forget,
  };
}
