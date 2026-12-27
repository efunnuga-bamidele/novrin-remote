// An error that a person can read. `kind` is for the program, `message` for the window.
"use strict";
const WORDS = {
  unreachable: "This computer does not answer. It may be asleep, off, or in another network.",
  slow: "This computer took too long to answer.",
  strange: "Something answered, but not as Novrin Remote does.",
  certificate: "This is not the computer you paired with, so nothing was sent to it.",
  proof: "This computer could not prove that it knows the code. It was not added.",
  link: "This is not a pairing link of Novrin Remote.",
  address: "This is not an address of a computer.",
  code: "The code has 10 or 16 letters and digits, as shown on the other computer.",
  name: "The name must have 1 to 60 characters.",
  mac: "This is not a network card address like aa:bb:cc:dd:ee:ff.",
  off: "First turn on “Let my devices see this computer”.",
  unauthorized: "The other computer does not know this device any more. Pair again.",
  wrong_code: "That code is not right.",
  code_expired: "That code is not valid any more. Make a new one on the other computer.",
  too_many_tries: "Too many wrong tries. Make a new code on the other computer.",
  not_home_network: "The other computer accepts only devices from the home network or the VPN.",
  busy: "Another device is connected to this computer.",
  no_screen_permission: "The other computer is not allowed to show its screen yet. Answer the question on its screen.",
  no_input_permission: "This computer is not allowed to move the mouse and type for your devices yet.",
  refused: "This computer is on, but does not let this device in. Look there whether “Let my devices see this computer” is on.",
  no_way: "This device finds no way to that computer. Is it in the home network, or is the VPN on?",
  gone: "The connection broke and did not come back within a minute.",
  no_token: "This device has no key for that computer any more. Pair again.",
  waker: "This one only wakes other computers. It has no screen to show.",
  no_card: "This computer never told its network card address, so nobody can wake it. Connect to it once while it is on.",
  no_sender: "Nobody could send the wake signal: this device is in no home network, and none of your other computers there could be reached.",
  too_long: "This text is too long for the clipboard of the other computer.",
  meeting: "The meeting point does not answer. Is this computer on the internet?",
  absent: "This computer is not at the meeting point now. It may be asleep or off, or “Connect from anywhere” is off there.",
  crowded: "Too many devices call that computer at the same time. Try again in a moment.",
  locked_out: "The meeting point does not take this computer. Does its address need a key behind it, like name#key?",
  no_meeting: "First enter the address of your meeting point.",
  relay: "This is not the address of a meeting point. It looks like wss://name or name.",
  short_code: "With this code the address is needed too. The code alone is enough only when it has 16 characters.",
  no_address: "This device knows no way to that computer any more: “Connect from anywhere” was turned off there. Pair again at home.",
  forgotten: "This computer is not in the list any more.",
  stopped: "Stopped.",
  internal: "Something went wrong.",
};
class Trouble extends Error {
  constructor(kind, message, options) {
    super(message ?? WORDS[kind] ?? WORDS.internal, options);
    this.kind = kind;
  }
}
module.exports = { Trouble, WORDS };
