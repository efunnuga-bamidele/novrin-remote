// KeyboardEvent.code -> [Linux key code, Windows scan code (0xE0.. = extended)], by place on the keyboard.
// Left out on purpose: Power, Sleep and WakeUp. Sleep is an action of its own, and nobody should turn a computer off by a slip.
"use strict";
const KEYS = new Map();
/** Up to F12 both systems count alike. */
const row = (from, codes) => codes.split(" ").forEach((code, i) => KEYS.set(code, [from + i, from + i]));
const letters = (from, text) => row(from, [...text].map((one) => `Key${one}`).join(" "));
row(1, "Escape Digit1 Digit2 Digit3 Digit4 Digit5 Digit6 Digit7 Digit8 Digit9 Digit0 Minus Equal Backspace Tab");
letters(16, "QWERTYUIOP"); row(26, "BracketLeft BracketRight Enter ControlLeft");
letters(30, "ASDFGHJKL"); row(39, "Semicolon Quote Backquote ShiftLeft Backslash");
letters(44, "ZXCVBNM"); row(51, "Comma Period Slash ShiftRight NumpadMultiply AltLeft Space CapsLock F1 F2 F3 F4 F5 F6 F7 F8 F9 F10");
row(70, "ScrollLock Numpad7 Numpad8 Numpad9 NumpadSubtract Numpad4 Numpad5 Numpad6 NumpadAdd Numpad1 Numpad2 Numpad3 Numpad0 NumpadDecimal"); row(86, "IntlBackslash F11 F12");
for (let i = 0; i < 12; i++) KEYS.set(`F${13 + i}`, [183 + i, i < 11 ? 0x64 + i : 0x76]);
for (const [code, linux, windows] of [
  ["NumLock", 69, 0xe045], ["Pause", 119, 0x45], ["PrintScreen", 99, 0xe037], ["NumpadEnter", 96, 0xe01c], ["NumpadDivide", 98, 0xe035], ["NumpadEqual", 117, 0x59], ["NumpadComma", 121, 0x7e],
  ["ControlRight", 97, 0xe01d], ["AltRight", 100, 0xe038], ["MetaLeft", 125, 0xe05b], ["MetaRight", 126, 0xe05c], ["ContextMenu", 127, 0xe05d],
  ["Home", 102, 0xe047], ["ArrowUp", 103, 0xe048], ["PageUp", 104, 0xe049], ["ArrowLeft", 105, 0xe04b], ["ArrowRight", 106, 0xe04d], ["End", 107, 0xe04f], ["ArrowDown", 108, 0xe050], ["PageDown", 109, 0xe051], ["Insert", 110, 0xe052], ["Delete", 111, 0xe053],
  ["IntlRo", 89, 0x73], ["IntlYen", 124, 0x7d], ["Lang1", 122, 0x72], ["Lang2", 123, 0x71], ["Lang3", 90, 0x78], ["Lang4", 91, 0x77], ["Convert", 92, 0x79], ["NonConvert", 94, 0x7b], ["KanaMode", 93, 0x70],
  ["AudioVolumeMute", 113, 0xe020], ["AudioVolumeDown", 114, 0xe02e], ["AudioVolumeUp", 115, 0xe030], ["MediaTrackNext", 163, 0xe019], ["MediaPlayPause", 164, 0xe022], ["MediaTrackPrevious", 165, 0xe010], ["MediaStop", 166, 0xe024], ["MediaSelect", 226, 0xe06d],
  ["BrowserBack", 158, 0xe06a], ["BrowserForward", 159, 0xe069], ["BrowserRefresh", 173, 0xe067], ["BrowserStop", 128, 0xe068], ["BrowserSearch", 217, 0xe065], ["BrowserFavorites", 156, 0xe066], ["BrowserHome", 172, 0xe032], ["LaunchMail", 155, 0xe06c], ["LaunchApp1", 144, 0xe06b], ["LaunchApp2", 140, 0xe021],
]) KEYS.set(code, [linux, windows]);
/** The number for this system, or undefined. */
const keyCode = (platform, code) => KEYS.get(code)?.[platform === "win32" ? 1 : 0];
module.exports = { KEYS, keyCode };
